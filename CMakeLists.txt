cmake_minimum_required(VERSION 3.29)
project(InzoneLinux VERSION 0.1.1 LANGUAGES C CXX Swift)

include(GNUInstallDirs)
include(FetchContent)
option(INZONE_DEBIAN_PACKAGE "Build a complete Debian binary package" OFF)
set(INZONE_BUNDLED_QT_PREFIX "" CACHE PATH "Optional Qt SDK bundled in the Debian package")
if(INZONE_BUNDLED_QT_PREFIX)
    list(PREPEND CMAKE_PREFIX_PATH "${INZONE_BUNDLED_QT_PREFIX}")
endif()
find_package(PkgConfig REQUIRED)
# Qt6::Gui links OpenGL::GL. With GLVND, FindOpenGL makes that libOpenGL.so.0 plus libGLX.so.0, and
# Ubuntu does not install libopengl0 by default, so the GUI would not start there. The GUI calls no GL
# function; the legacy libGL.so.1 is already required by Qt itself and present on every desktop.
set(OpenGL_GL_PREFERENCE LEGACY)
find_package(Qt6 6.10 REQUIRED COMPONENTS Core Gui GuiPrivate Qml Quick WaylandClient)
if(INZONE_BUNDLED_QT_PREFIX)
    file(REAL_PATH "${INZONE_BUNDLED_QT_PREFIX}" INZONE_REAL_QT_PREFIX)
    file(REAL_PATH "${Qt6Core_DIR}" INZONE_QT_CORE_DIRECTORY)
    cmake_path(IS_PREFIX INZONE_REAL_QT_PREFIX "${INZONE_QT_CORE_DIRECTORY}" NORMALIZE INZONE_QT_MATCHES_BUNDLE)
    if(NOT INZONE_QT_MATCHES_BUNDLE)
        message(FATAL_ERROR "The build and bundled Qt SDK must match. Configure a clean build directory with the requested Qt prefix.")
    endif()
endif()
find_package(Qt6QWaylandIntegrationPlugin QUIET
    PATHS "${Qt6Gui_DIR}" "${Qt6WaylandClient_DIR}"
)
if(NOT TARGET Qt6::QWaylandIntegrationPlugin)
    message(FATAL_ERROR "The Qt Wayland platform plugin is required to build the desktop interface.")
endif()
pkg_check_modules(SYSTEMD REQUIRED IMPORTED_TARGET libsystemd)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_EXPORT_COMPILE_COMMANDS ON)

# QtBridge's macro project discovers Swift through PATH independently of this build.
get_filename_component(INZONE_SWIFT_DIRECTORY "${CMAKE_Swift_COMPILER}" DIRECTORY)
set(ENV{PATH} "${INZONE_SWIFT_DIRECTORY}:$ENV{PATH}")
find_program(INZONE_SWIFT_EXECUTABLE swift HINTS "${INZONE_SWIFT_DIRECTORY}" REQUIRED NO_DEFAULT_PATH)

FetchContent_Declare(QtBridge
    GIT_REPOSITORY https://github.com/qt/qtbridge-swift.git
    GIT_TAG 407714006dd21107b70db6547ce75e43df0c8a75
)
FetchContent_MakeAvailable(QtBridge)

if(Qt6Core_VERSION VERSION_GREATER_EQUAL 6.12)
    # Qt 6.12 separates signal and slot indices in its private meta-object builder.
    find_package(Git REQUIRED)
    get_target_property(bridge_cpp_directory QtBridgeCpp SOURCE_DIR)
    set(bridge_builder "${bridge_cpp_directory}/swiftmetaobjectbuilder.cpp")
    set(bridge_patch "${CMAKE_CURRENT_SOURCE_DIR}/cmake/patches/qtbridge-qt612-method-indices.patch")
    set(patched_directory "${CMAKE_CURRENT_BINARY_DIR}/qtbridge-qt612")
    set(patched_builder "${patched_directory}/swiftmetaobjectbuilder.cpp")
    file(MAKE_DIRECTORY "${patched_directory}")
    add_custom_command(OUTPUT "${patched_builder}"
        COMMAND "${CMAKE_COMMAND}" -E copy "${bridge_builder}" "${patched_builder}"
        COMMAND "${CMAKE_COMMAND}" -E env "GIT_CEILING_DIRECTORIES=${CMAKE_CURRENT_BINARY_DIR}"
            "${GIT_EXECUTABLE}" apply --no-index "${bridge_patch}"
        WORKING_DIRECTORY "${patched_directory}"
        DEPENDS "${bridge_builder}" "${bridge_patch}"
        VERBATIM)
    add_custom_target(inzone-qtbridge-qt612 DEPENDS "${patched_builder}")
    add_dependencies(QtBridgeCpp inzone-qtbridge-qt612)
    set_source_files_properties("${bridge_builder}" TARGET_DIRECTORY QtBridgeCpp PROPERTIES HEADER_FILE_ONLY TRUE)
    target_sources(QtBridgeCpp PRIVATE "${patched_builder}")
endif()

add_library(InzoneDBus STATIC Sources/CInzoneDBus/InzoneDBus.c)
target_include_directories(InzoneDBus PUBLIC Sources/CInzoneDBus/include)
target_link_libraries(InzoneDBus PUBLIC PkgConfig::SYSTEMD)

pkg_check_modules(WAYLAND_CLIENT REQUIRED IMPORTED_TARGET wayland-client)
find_program(INZONE_WAYLAND_SCANNER wayland-scanner REQUIRED)
add_library(InzoneGuiRuntime STATIC
    Sources/CInzoneGuiRuntime/InzoneGuiRuntime.cpp
    Sources/CInzoneGuiRuntime/WindowBlur.cpp)
set_target_properties(InzoneGuiRuntime PROPERTIES AUTOMOC ON)
foreach(protocol IN ITEMS ext-background-effect-v1 kde-blur)
    set(definition "${CMAKE_CURRENT_SOURCE_DIR}/Sources/CInzoneGuiRuntime/protocols/${protocol}.xml")
    set(header "${CMAKE_CURRENT_BINARY_DIR}/${protocol}-client.h")
    set(source "${CMAKE_CURRENT_BINARY_DIR}/${protocol}-protocol.c")
    add_custom_command(OUTPUT "${header}" "${source}"
        COMMAND "${INZONE_WAYLAND_SCANNER}" client-header "${definition}" "${header}"
        COMMAND "${INZONE_WAYLAND_SCANNER}" private-code "${definition}" "${source}"
        DEPENDS "${definition}" VERBATIM)
    target_sources(InzoneGuiRuntime PRIVATE "${header}" "${source}")
endforeach()
target_include_directories(InzoneGuiRuntime PRIVATE "${CMAKE_CURRENT_BINARY_DIR}")
target_include_directories(InzoneGuiRuntime PUBLIC Sources/CInzoneGuiRuntime/include)
target_compile_definitions(InzoneGuiRuntime PRIVATE INZONE_APPLICATION_VERSION="${PROJECT_VERSION}")
target_link_libraries(InzoneGuiRuntime PRIVATE Qt6::GuiPrivate Qt6::Quick PkgConfig::WAYLAND_CLIENT)
qt_add_resources(InzoneGuiRuntime inzone_icons
    PREFIX "/inzone"
    BASE "${CMAKE_CURRENT_SOURCE_DIR}/gui"
    FILES "${CMAKE_CURRENT_SOURCE_DIR}/gui/dev.zeroday0619.svg"
)

add_executable(inzone-gui Sources/InzoneGUI/App.swift Sources/InzoneGUI/GuiModel.swift Sources/InzoneGUI/DesktopSetup.swift
    Sources/InzoneGUI/DesktopSystemRepair.swift Sources/InzoneGUI/DesktopBundle.swift Sources/InzoneGUI/DesktopUpdates.swift
    Sources/InzoneToolsCore/SetupDirectories.swift)
target_link_libraries(inzone-gui PRIVATE QtBridge InzoneDBus InzoneGuiRuntime)
target_compile_options(inzone-gui PRIVATE "$<$<COMPILE_LANGUAGE:Swift>:-parse-as-library>")
set_target_properties(inzone-gui PROPERTIES
    Swift_LANGUAGE_VERSION 6
    Swift_MODULE_NAME InzoneGUI
    RUNTIME_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/bin"
)

# Keeping the resources outside the executable supports both build-tree and installed launches.
add_custom_target(inzone-gui-resources ALL
    COMMAND "${CMAKE_COMMAND}" -E copy_directory
        "${CMAKE_CURRENT_SOURCE_DIR}/gui/qml" "${CMAKE_BINARY_DIR}/bin"
)
add_dependencies(inzone-gui inzone-gui-resources)

set(INZONE_SWIFTPM_SCRATCH_PATH "${CMAKE_BINARY_DIR}/swiftpm" CACHE PATH "SwiftPM build directory for the desktop commands")
set(INZONE_SERVICE_BINARY "${INZONE_SWIFTPM_SCRATCH_PATH}/release/inzone-service")
set(INZONE_SWIFTPM_FLAGS "" CACHE STRING "Additional SwiftPM build arguments")
if(INZONE_DEBIAN_PACKAGE)
    list(APPEND INZONE_SWIFTPM_FLAGS -Xswiftc -use-ld=lld -Xlinker -z -Xlinker relro -Xlinker -z -Xlinker now)
    target_link_options(inzone-gui PRIVATE -use-ld=lld "SHELL:-Xlinker -z -Xlinker relro" "SHELL:-Xlinker -z -Xlinker now")
endif()
find_program(INZONE_MAKE make REQUIRED)
set(INZONE_NATIVE_MAKE_ARGUMENTS "" CACHE STRING "Additional native DSP make arguments")
set(INZONE_PROFILE_BINARY "${INZONE_SWIFTPM_SCRATCH_PATH}/release/inzone-profile")
set(INZONE_TOOLS_BINARY "${INZONE_SWIFTPM_SCRATCH_PATH}/release/inzone-tools")
file(GLOB_RECURSE INZONE_COMMAND_SOURCES CONFIGURE_DEPENDS "${CMAKE_CURRENT_SOURCE_DIR}/Sources/*.swift"
    "${CMAKE_CURRENT_SOURCE_DIR}/Sources/CInzoneDBus/*" "${CMAKE_CURRENT_SOURCE_DIR}/Sources/CLADSPA/*")
add_custom_command(OUTPUT "${INZONE_SERVICE_BINARY}" "${INZONE_PROFILE_BINARY}" "${INZONE_TOOLS_BINARY}"
    COMMAND "${CMAKE_COMMAND}" -E env
        --unset=CC --unset=CXX --unset=LD --unset=AR --unset=CFLAGS --unset=CXXFLAGS --unset=LDFLAGS
        "${INZONE_SWIFT_EXECUTABLE}" build --package-path "${CMAKE_CURRENT_SOURCE_DIR}"
        --scratch-path "${INZONE_SWIFTPM_SCRATCH_PATH}" --configuration release
        --static-swift-stdlib --disable-automatic-resolution ${INZONE_SWIFTPM_FLAGS}
    DEPENDS ${INZONE_COMMAND_SOURCES} Package.swift Package.resolved
    WORKING_DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}"
    COMMENT "Building the CLI, D-Bus service and desktop setup utility" VERBATIM)
add_custom_target(inzone-service ALL DEPENDS "${INZONE_SERVICE_BINARY}" "${INZONE_PROFILE_BINARY}" "${INZONE_TOOLS_BINARY}")

set(INZONE_DSP_BINARY "${CMAKE_BINARY_DIR}/native/inzone_dsp.so")
file(GLOB INZONE_DSP_SOURCES CONFIGURE_DEPENDS "${CMAKE_SOURCE_DIR}/Sources/InzoneDSP/*.swift")
add_custom_command(OUTPUT "${INZONE_DSP_BINARY}"
    COMMAND "${INZONE_MAKE}" -B -C "${CMAKE_SOURCE_DIR}/native"
        "OUTPUT=${INZONE_DSP_BINARY}" "DEBUG_OBJECT=${CMAKE_BINARY_DIR}/native/debug.o"
        "SWIFTC=${CMAKE_Swift_COMPILER}" "MODULE_CACHE=${CMAKE_BINARY_DIR}/native-module-cache" ${INZONE_NATIVE_MAKE_ARGUMENTS}
    DEPENDS ${INZONE_DSP_SOURCES} native/Makefile native/debug.c native/exports.map
        Sources/CLADSPA/include/header.h Sources/CLADSPA/module.modulemap
    COMMENT "Building the LADSPA plugin for desktop setup" VERBATIM)
add_custom_target(inzone-desktop-dsp DEPENDS "${INZONE_DSP_BINARY}")


set(setup_resources "${CMAKE_INSTALL_DATADIR}/inzone-linux/setup")
# Mirror the installed layout so the build-tree GUI can run the same setup command.
set(build_setup "${CMAKE_CURRENT_BINARY_DIR}/share/inzone-linux/setup")
add_custom_target(inzone-gui-setup
    COMMAND "${CMAKE_COMMAND}" -E make_directory "${CMAKE_BINARY_DIR}/bin" "${build_setup}/native" "${build_setup}/evidence"
    COMMAND "${CMAKE_COMMAND}" -E copy_if_different "${INZONE_PROFILE_BINARY}" "${INZONE_TOOLS_BINARY}" "${CMAKE_BINARY_DIR}/bin/"
    COMMAND "${CMAKE_COMMAND}" -E copy_if_different "${INZONE_DSP_BINARY}" "${build_setup}/native/"
    COMMAND "${CMAKE_COMMAND}" -E copy_if_different "${CMAKE_SOURCE_DIR}/evidence/installer.json" "${build_setup}/evidence/"
    COMMAND "${CMAKE_COMMAND}" -E copy_if_different "${CMAKE_SOURCE_DIR}/README.md" "${build_setup}/"
    COMMAND "${CMAKE_COMMAND}" -E copy_directory_if_different "${CMAKE_SOURCE_DIR}/configs" "${build_setup}/configs"
    COMMAND "${CMAKE_COMMAND}" -E copy_directory_if_different "${CMAKE_SOURCE_DIR}/docs" "${build_setup}/docs"
    VERBATIM)
add_dependencies(inzone-gui-setup inzone-service inzone-desktop-dsp)
add_dependencies(inzone-gui inzone-gui-setup)
install(PROGRAMS "${INZONE_PROFILE_BINARY}" "${INZONE_TOOLS_BINARY}" DESTINATION "${CMAKE_INSTALL_BINDIR}")
install(DIRECTORY configs/ DESTINATION "${setup_resources}/configs" PATTERN "*.in" EXCLUDE)
install(DIRECTORY docs/ DESTINATION "${setup_resources}/docs")
install(FILES README.md DESTINATION "${setup_resources}")
install(FILES evidence/installer.json DESTINATION "${setup_resources}/evidence")
if(NOT INZONE_DEBIAN_PACKAGE)
    install(PROGRAMS "${INZONE_DSP_BINARY}" DESTINATION "${setup_resources}/native")
endif()

set(INZONE_SERVICE_EXECUTABLE "${CMAKE_INSTALL_FULL_BINDIR}/inzone-service")
configure_file(configs/dbus/dev.zeroday0619.service.in
    "${CMAKE_CURRENT_BINARY_DIR}/dev.zeroday0619.service" @ONLY)
configure_file(configs/systemd/inzone-control.service.in
    "${CMAKE_CURRENT_BINARY_DIR}/inzone-control.service" @ONLY)

install(TARGETS inzone-gui RUNTIME DESTINATION "${CMAKE_INSTALL_BINDIR}")
install(PROGRAMS "${INZONE_SERVICE_BINARY}" DESTINATION "${CMAKE_INSTALL_BINDIR}")
install(DIRECTORY gui/qml/ DESTINATION "${CMAKE_INSTALL_DATADIR}/inzone-linux/gui")
install(FILES gui/dev.zeroday0619.desktop DESTINATION "${CMAKE_INSTALL_DATADIR}/applications")
install(FILES gui/dev.zeroday0619.svg DESTINATION "${CMAKE_INSTALL_DATADIR}/icons/hicolor/scalable/apps")

# Release builds name the GitHub repository whose releases the desktop application checks for
# updates (`inzone-tools check-update`); without it no update check is ever made.
set(INZONE_RELEASE_REPOSITORY "" CACHE STRING "GitHub OWNER/REPOSITORY checked for newer releases; empty disables update checks")
if(INZONE_RELEASE_REPOSITORY)
    if(NOT INZONE_RELEASE_REPOSITORY MATCHES "^[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9._-]+$")
        message(FATAL_ERROR "INZONE_RELEASE_REPOSITORY must look like OWNER/REPOSITORY.")
    endif()
    file(CONFIGURE OUTPUT "${CMAKE_CURRENT_BINARY_DIR}/share/inzone-linux/release.json" CONTENT
        "{\n  \"format\": 1,\n  \"repository\": \"${INZONE_RELEASE_REPOSITORY}\",\n  \"version\": \"${PROJECT_VERSION}\"\n}\n")
    install(FILES "${CMAKE_CURRENT_BINARY_DIR}/share/inzone-linux/release.json"
        DESTINATION "${CMAKE_INSTALL_DATADIR}/inzone-linux")
endif()
install(FILES "${CMAKE_CURRENT_BINARY_DIR}/dev.zeroday0619.service"
    DESTINATION "${CMAKE_INSTALL_DATADIR}/dbus-1/services")
if(INZONE_DEBIAN_PACKAGE)
    set(INZONE_SYSTEMD_USER_DIRECTORY "lib/systemd/user")
else()
    set(INZONE_SYSTEMD_USER_DIRECTORY "${CMAKE_INSTALL_DATADIR}/systemd/user")
endif()
install(FILES "${CMAKE_CURRENT_BINARY_DIR}/inzone-control.service"
    DESTINATION "${INZONE_SYSTEMD_USER_DIRECTORY}")

include(CTest)
option(INZONE_WAYLAND_TESTS "Run native Wayland tests with an isolated KWin compositor" OFF)
set(INZONE_SWAY_EXECUTABLE "" CACHE FILEPATH "Optional Sway executable for isolated Wayland tests")
set(INZONE_HYPRLAND_EXECUTABLE "" CACHE FILEPATH "Optional Hyprland executable for nested Wayland tests")
set(INZONE_GNOME_SHELL_EXECUTABLE "" CACHE FILEPATH "Optional GNOME Shell executable for headless Wayland tests")
set(INZONE_GNOME_TEST_PYTHON "" CACHE FILEPATH "Python interpreter with PyGObject for GNOME tests")
set(INZONE_GNOME_TEST_ENVIRONMENT "" CACHE STRING "Additional environment entries for GNOME test fixtures")
if(BUILD_TESTING)
    find_package(Python3 REQUIRED COMPONENTS Interpreter)
    find_program(INZONE_DBUS_RUN_SESSION dbus-run-session REQUIRED)
    find_package(Qt6 6.10 REQUIRED COMPONENTS QuickTest Test)
    add_executable(inzone-gui-tests Tests/InzoneGUITests/InputMethodSetup.cpp)
    set_target_properties(inzone-gui-tests PROPERTIES
        AUTOMOC ON
        RUNTIME_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/bin"
    )
    target_compile_definitions(inzone-gui-tests PRIVATE INZONE_APPLICATION_VERSION="${PROJECT_VERSION}")
    target_include_directories(inzone-gui-tests PRIVATE Sources/CInzoneGuiRuntime)
    target_link_libraries(inzone-gui-tests PRIVATE InzoneGuiRuntime Qt6::QuickTest Qt6::Test Qt6::Quick Qt6::Qml Qt6::Gui)

    # The integration fixture loads the same C client API used by the Swift GUI.
    add_library(InzoneDBusTestClient SHARED Sources/CInzoneDBus/InzoneDBus.c)
    target_include_directories(InzoneDBusTestClient PRIVATE Sources/CInzoneDBus/include)
    target_link_libraries(InzoneDBusTestClient PRIVATE PkgConfig::SYSTEMD)

    set(INZONE_TEST_HOME "${CMAKE_CURRENT_BINARY_DIR}/test-home")
    file(MAKE_DIRECTORY "${INZONE_TEST_HOME}")
    set(INZONE_QML_TEST_ENVIRONMENT
        "QT_QPA_PLATFORM=offscreen"
        "QT_QUICK_BACKEND=software"
        "HOME=${INZONE_TEST_HOME}"
        "XDG_CONFIG_HOME=${INZONE_TEST_HOME}/.config"
        "XDG_DATA_HOME=${INZONE_TEST_HOME}/.local/share"
        "INZONE_NO_UPDATE_CHECK=1"
    )
    add_test(NAME inzone-gui-smoke
        COMMAND "${INZONE_DBUS_RUN_SESSION}" -- "$<TARGET_FILE:inzone-gui>" --smoke-test)
    set_tests_properties(inzone-gui-smoke PROPERTIES
        ENVIRONMENT "${INZONE_QML_TEST_ENVIRONMENT}"
        TIMEOUT 15
    )

    add_test(NAME inzone-gui-path-launch
        COMMAND "${CMAKE_COMMAND}" -E env "PATH=$<TARGET_FILE_DIR:inzone-gui>:$ENV{PATH}"
            "${INZONE_DBUS_RUN_SESSION}" -- inzone-gui --smoke-test)
    set_tests_properties(inzone-gui-path-launch PROPERTIES
        ENVIRONMENT "${INZONE_QML_TEST_ENVIRONMENT}"
        WORKING_DIRECTORY "${INZONE_TEST_HOME}"
        TIMEOUT 15
    )

    add_test(NAME inzone-gui-interactions
        COMMAND "$<TARGET_FILE:inzone-gui-tests>" -input "${CMAKE_CURRENT_SOURCE_DIR}/Tests/InzoneGUITests")
    set_tests_properties(inzone-gui-interactions PROPERTIES
        ENVIRONMENT "${INZONE_QML_TEST_ENVIRONMENT}"
        TIMEOUT 60
    )

    foreach(INZONE_TEST_SCALE IN ITEMS 1.25 1.5 2)
        add_test(NAME inzone-gui-interactions-scale-${INZONE_TEST_SCALE}
            COMMAND "$<TARGET_FILE:inzone-gui-tests>" -input "${CMAKE_CURRENT_SOURCE_DIR}/Tests/InzoneGUITests")
        set_tests_properties(inzone-gui-interactions-scale-${INZONE_TEST_SCALE} PROPERTIES
            ENVIRONMENT "${INZONE_QML_TEST_ENVIRONMENT};QT_SCALE_FACTOR=${INZONE_TEST_SCALE}"
            TIMEOUT 60
        )
    endforeach()

    if(INZONE_WAYLAND_TESTS)
        find_program(INZONE_KWIN_WAYLAND kwin_wayland REQUIRED)
        find_program(INZONE_KSCREEN_DOCTOR kscreen-doctor REQUIRED)
        find_program(INZONE_QDBUS NAMES qdbus6 qdbus HINTS /usr/lib/qt6/bin REQUIRED)
        foreach(INZONE_WAYLAND_SCALE IN ITEMS 1 1.25 1.5 2)
            add_test(NAME inzone-native-wayland-scale-${INZONE_WAYLAND_SCALE}
                COMMAND "${Python3_EXECUTABLE}"
                    "${CMAKE_CURRENT_SOURCE_DIR}/Tests/InzoneWaylandTests/native_wayland.py"
                    --dbus-run-session "${INZONE_DBUS_RUN_SESSION}"
                    --compositor "${INZONE_KWIN_WAYLAND}"
                    --output-tool "${INZONE_KSCREEN_DOCTOR}"
                    --qdbus "${INZONE_QDBUS}"
                    --application "$<TARGET_FILE:inzone-gui>"
                    --qmltestrunner "$<TARGET_FILE:inzone-gui-tests>"
                    --qml-tests "${CMAKE_CURRENT_SOURCE_DIR}/Tests/InzoneGUITests"
                    --scale "${INZONE_WAYLAND_SCALE}"
                    --artifacts "${CMAKE_CURRENT_BINARY_DIR}/wayland-validation/scale-${INZONE_WAYLAND_SCALE}")
            set_tests_properties(inzone-native-wayland-scale-${INZONE_WAYLAND_SCALE} PROPERTIES
                TIMEOUT 90
                RUN_SERIAL TRUE
                LABELS "wayland"
            )
        endforeach()
    endif()

    foreach(INZONE_COMPOSITOR IN ITEMS sway hyprland)
        string(TOUPPER "${INZONE_COMPOSITOR}" INZONE_COMPOSITOR_UPPER)
        set(INZONE_COMPOSITOR_EXECUTABLE "${INZONE_${INZONE_COMPOSITOR_UPPER}_EXECUTABLE}")
        if(INZONE_COMPOSITOR_EXECUTABLE)
            if(NOT EXISTS "${INZONE_COMPOSITOR_EXECUTABLE}")
                message(FATAL_ERROR "The requested ${INZONE_COMPOSITOR} test executable does not exist.")
            endif()
            set(INZONE_PARENT_ARGUMENTS)
            if(INZONE_COMPOSITOR STREQUAL "hyprland")
                find_program(INZONE_KWIN_WAYLAND kwin_wayland REQUIRED)
                list(APPEND INZONE_PARENT_ARGUMENTS --parent-compositor "${INZONE_KWIN_WAYLAND}")
            endif()
            foreach(INZONE_COMPOSITOR_SCALE IN ITEMS 1 1.25 1.5 2)
                add_test(NAME inzone-${INZONE_COMPOSITOR}-scale-${INZONE_COMPOSITOR_SCALE}
                    COMMAND "${Python3_EXECUTABLE}"
                        "${CMAKE_CURRENT_SOURCE_DIR}/Tests/InzoneWaylandTests/compositor_session.py"
                        --kind "${INZONE_COMPOSITOR}"
                        --compositor "${INZONE_COMPOSITOR_EXECUTABLE}" ${INZONE_PARENT_ARGUMENTS}
                        --application "$<TARGET_FILE:inzone-gui>"
                        --qmltestrunner "$<TARGET_FILE:inzone-gui-tests>"
                        --qml-tests "${CMAKE_CURRENT_SOURCE_DIR}/Tests/InzoneGUITests"
                        --scale "${INZONE_COMPOSITOR_SCALE}"
                        --artifacts "${CMAKE_CURRENT_BINARY_DIR}/wayland-validation/${INZONE_COMPOSITOR}-${INZONE_COMPOSITOR_SCALE}")
                set_tests_properties(inzone-${INZONE_COMPOSITOR}-scale-${INZONE_COMPOSITOR_SCALE} PROPERTIES
                    TIMEOUT 120 RUN_SERIAL TRUE LABELS "wayland"
                )
            endforeach()
        endif()
    endforeach()

    if(INZONE_GNOME_SHELL_EXECUTABLE)
        if(NOT EXISTS "${INZONE_GNOME_SHELL_EXECUTABLE}")
            message(FATAL_ERROR "The requested GNOME Shell test executable does not exist.")
        endif()
        if(NOT INZONE_GNOME_TEST_PYTHON)
            set(INZONE_GNOME_TEST_PYTHON "${Python3_EXECUTABLE}")
        endif()
        foreach(INZONE_GNOME_SCALE IN ITEMS 1 1.25 1.5 2)
            add_test(NAME inzone-gnome-scale-${INZONE_GNOME_SCALE}
                COMMAND "${INZONE_GNOME_TEST_PYTHON}"
                    "${CMAKE_CURRENT_SOURCE_DIR}/Tests/InzoneWaylandTests/gnome_session.py"
                    --compositor "${INZONE_GNOME_SHELL_EXECUTABLE}"
                    --application "$<TARGET_FILE:inzone-gui>"
                    --qmltestrunner "$<TARGET_FILE:inzone-gui-tests>"
                    --qml-tests "${CMAKE_CURRENT_SOURCE_DIR}/Tests/InzoneGUITests"
                    --scale "${INZONE_GNOME_SCALE}"
                    --artifacts "${CMAKE_CURRENT_BINARY_DIR}/wayland-validation/gnome-${INZONE_GNOME_SCALE}")
            set_tests_properties(inzone-gnome-scale-${INZONE_GNOME_SCALE} PROPERTIES
                TIMEOUT 120 RUN_SERIAL TRUE LABELS "wayland"
                ENVIRONMENT "${INZONE_GNOME_TEST_ENVIRONMENT}"
            )
        endforeach()
    endif()

    add_test(NAME inzone-packaged-fetch
        COMMAND "${Python3_EXECUTABLE}" "${CMAKE_CURRENT_SOURCE_DIR}/Tests/InzoneGUITests/packaged_fetch.py"
            "${INZONE_TOOLS_BINARY}")
    find_program(INZONE_FAKEROOT fakeroot)
    if(INZONE_FAKEROOT)
        add_test(NAME inzone-system-file-repair
            COMMAND "${INZONE_FAKEROOT}" -- "${Python3_EXECUTABLE}"
                "${CMAKE_CURRENT_SOURCE_DIR}/Tests/InzoneGUITests/system_repair.py"
                "${CMAKE_CURRENT_SOURCE_DIR}/packaging/debian/repair-system")
    endif()
    add_test(NAME inzone-gui-installer-paths
        COMMAND "${INZONE_DBUS_RUN_SESSION}" -- "${Python3_EXECUTABLE}"
            "${CMAKE_CURRENT_SOURCE_DIR}/Tests/InzoneGUITests/installer_paths.py" "$<TARGET_FILE:inzone-gui>")
    add_test(NAME inzone-dbus-integration
        COMMAND "${INZONE_DBUS_RUN_SESSION}" -- "${Python3_EXECUTABLE}"
            "${CMAKE_CURRENT_SOURCE_DIR}/Tests/InzoneServiceTests/Fixtures/session_bus.py"
            "${INZONE_SERVICE_BINARY}" "$<TARGET_FILE:InzoneDBusTestClient>" "$<TARGET_FILE:inzone-gui>")
    set_tests_properties(inzone-dbus-integration PROPERTIES TIMEOUT 30)
    # The desktop application must not reach GitHub from tests.
    set_tests_properties(inzone-gui-installer-paths inzone-dbus-integration PROPERTIES ENVIRONMENT "INZONE_NO_UPDATE_CHECK=1")
endif()

if(INZONE_DEBIAN_PACKAGE)
    include(cmake/DebianPackaging.cmake)
endif()
