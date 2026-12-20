if(NOT CMAKE_INSTALL_PREFIX STREQUAL "/usr")
    message(FATAL_ERROR "Debian packages require CMAKE_INSTALL_PREFIX=/usr. Use the debian preset or make deb.")
endif()
if(NOT CMAKE_BUILD_TYPE STREQUAL "Release")
    message(FATAL_ERROR "Debian packages require a Release build.")
endif()
find_package(Python3 REQUIRED COMPONENTS Interpreter)
find_program(INZONE_DPKG dpkg REQUIRED)
find_program(INZONE_DPKG_SHLIBDEPS dpkg-shlibdeps REQUIRED)
find_program(INZONE_PATCHELF patchelf REQUIRED)
execute_process(COMMAND "${INZONE_DPKG}" --print-architecture
    OUTPUT_VARIABLE INZONE_DEBIAN_ARCHITECTURE OUTPUT_STRIP_TRAILING_WHITESPACE
    COMMAND_ERROR_IS_FATAL ANY)
set(INZONE_DEBIAN_RELEASE "1" CACHE STRING "Debian package revision")
set(INZONE_PACKAGE_DIRECTORY "${CMAKE_BINARY_DIR}/packages" CACHE PATH "Debian package output directory")

install(PROGRAMS "${INZONE_DSP_BINARY}" DESTINATION lib/ladspa)
install(FILES configs/udev/70-inzone-h9-ii.rules DESTINATION lib/udev/rules.d)
install(PROGRAMS packaging/debian/repair-system DESTINATION libexec/inzone-linux)
install(FILES packaging/debian/dev.zeroday0619.inzone.policy DESTINATION share/polkit-1/actions)
foreach(unit IN ITEMS inzone-profile-auto.service inzone-filter-chain.service)
    file(READ "${CMAKE_SOURCE_DIR}/configs/systemd/${unit}" unit_contents)
    string(REPLACE "%h/.local/bin/inzone-profile" "/usr/bin/inzone-profile" unit_contents "${unit_contents}")
    file(WRITE "${CMAKE_BINARY_DIR}/${unit}" "${unit_contents}")
    install(FILES "${CMAKE_BINARY_DIR}/${unit}" DESTINATION lib/systemd/user)
endforeach()

install(FILES packaging/debian/copyright DESTINATION share/doc/inzone-linux)
install(FILES packaging/debian/lintian-overrides DESTINATION share/lintian/overrides RENAME inzone-linux)
install(FILES LICENSE DESTINATION share/doc/inzone-linux RENAME LICENSE.inzone-linux)
install(FILES docs/debian.md DESTINATION share/doc/inzone-linux)
install(FILES packaging/debian/dev.zeroday0619.InzoneControl.metainfo.xml DESTINATION share/metainfo)
install(DIRECTORY packaging/debian/man/ DESTINATION share/man/man1 FILES_MATCHING PATTERN "*.1")
install(DIRECTORY "${qtbridge_SOURCE_DIR}/LICENSES/" DESTINATION share/doc/inzone-linux/licenses/qtbridge)
install(FILES "${qtbridge_SOURCE_DIR}/LICENSE.txt" DESTINATION share/doc/inzone-linux/licenses/qtbridge)

set(INZONE_SWIFT_RUNTIME_DIRECTORY "${INZONE_SWIFT_DIRECTORY}/../lib/swift/linux")
set(INZONE_RUNTIME_INSTALL_SCRIPT "${CMAKE_BINARY_DIR}/InstallDebianRuntime.cmake")
configure_file("${CMAKE_SOURCE_DIR}/cmake/InstallDebianRuntime.cmake.in" "${INZONE_RUNTIME_INSTALL_SCRIPT}" @ONLY)
install(SCRIPT "${INZONE_RUNTIME_INSTALL_SCRIPT}")

set(CPACK_GENERATOR DEB)
set(CPACK_PACKAGE_NAME inzone-linux)
set(CPACK_PACKAGE_VERSION "${PROJECT_VERSION}")
set(CPACK_PACKAGE_CONTACT "Euiseo Cha <escha@zeroday0619.dev>")
set(CPACK_PACKAGE_HOMEPAGE_URL "https://github.com/zeroday0619/inzone-linux")
set(CPACK_PACKAGE_DESCRIPTION_SUMMARY "INZONE headset control with a native Qt desktop")
set(CPACK_PACKAGE_DESCRIPTION "Swift CLI, Qt Quick desktop, session D-Bus service, and LADSPA DSP\nfor Sony INZONE headsets. Proprietary Sony assets are acquired\nseparately by the desktop user.")
set(CPACK_PACKAGE_DIRECTORY "${INZONE_PACKAGE_DIRECTORY}")
set(CPACK_PACKAGING_INSTALL_PREFIX /usr)
set(CPACK_SET_DESTDIR ON)
set(CPACK_DEBIAN_FILE_NAME DEB-DEFAULT)
set(CPACK_DEBIAN_PACKAGE_RELEASE "${INZONE_DEBIAN_RELEASE}")
set(CPACK_DEBIAN_PACKAGE_ARCHITECTURE "${INZONE_DEBIAN_ARCHITECTURE}")
set(CPACK_DEBIAN_PACKAGE_SECTION sound)
set(CPACK_DEBIAN_PACKAGE_PRIORITY optional)
set(CPACK_DEBIAN_PACKAGE_SHLIBDEPS ON)
set(CPACK_DEBIAN_PACKAGE_DEPENDS "pipewire-bin, pipewire-pulse, wireplumber (>= 0.5), pulseaudio-utils, dbus-user-session, udev")
set(CPACK_DEBIAN_PACKAGE_RECOMMENDS "pkexec")
if(NOT INZONE_BUNDLED_QT_PREFIX)
    string(APPEND CPACK_DEBIAN_PACKAGE_DEPENDS ", qml6-module-qtquick, qml6-module-qtquick-window, qml6-module-qtquick-layouts, qml6-module-qtquick-controls, qml6-module-qtquick-templates, qml6-module-qtqml-workerscript, qt6-wayland")
endif()
set(CPACK_DEBIAN_PACKAGE_CONTROL_EXTRA "${CMAKE_SOURCE_DIR}/packaging/debian/postinst;${CMAKE_SOURCE_DIR}/packaging/debian/postrm")
set(CPACK_DEBIAN_PACKAGE_CONTROL_STRICT_PERMISSION TRUE)
set(CPACK_DEBIAN_COMPRESSION_TYPE xz)

# The same staging tree also makes an RPM: cpack -G RPM. Fedora and openSUSE use the same /usr
# paths for user units, udev rules, D-Bus services and libexec. The bundled Qt and Swift runtime
# stays private, so automatic dependencies are off: they would require the system Qt instead.
set(INZONE_RPM_RELEASE "1" CACHE STRING "RPM package release")
set(CPACK_RPM_FILE_NAME RPM-DEFAULT)
set(CPACK_RPM_PACKAGE_RELEASE "${INZONE_RPM_RELEASE}")
# Same components as packaging/debian/copyright; see /usr/share/doc/inzone-linux for the details.
set(CPACK_RPM_PACKAGE_LICENSE "MIT AND LGPL-2.1-or-later AND LGPL-3.0-only AND GPL-3.0-only AND Apache-2.0 WITH Swift-exception")
set(CPACK_RPM_PACKAGE_GROUP "Applications/Multimedia")
set(CPACK_RPM_PACKAGE_URL "${CPACK_PACKAGE_HOMEPAGE_URL}")
set(CPACK_RPM_PACKAGE_AUTOREQPROV OFF)
# System libraries linked by the payload outside the private runtime, as sonames so they resolve on
# every RPM distribution. scripts/ci/verify-rpm.py fails when this list misses one.
set(INZONE_RPM_LIBRARIES
    libbrotlidec.so.1 libcurl.so.4 libdbus-1.so.3 libdrm.so.2 libEGL.so.1 libfontconfig.so.1
    libfreetype.so.6 libgbm.so.1 libglib-2.0.so.0 libGL.so.1 libgssapi_krb5.so.2 libgthread-2.0.so.0
    libsystemd.so.0 libwayland-client.so.0 libwayland-cursor.so.0 libwayland-egl.so.1 libX11.so.6
    libX11-xcb.so.1 libxcb-cursor.so.0 libxcb-glx.so.0 libxcb-icccm.so.4 libxcb-image.so.0
    libxcb-keysyms.so.1 libxcb-randr.so.0 libxcb-render.so.0 libxcb-render-util.so.0
    libxcb-shape.so.0 libxcb-shm.so.0 libxcb.so.1 libxcb-sync.so.1 libxcb-util.so.1
    libxcb-xfixes.so.0 libxcb-xkb.so.1 libxkbcommon.so.0 libxkbcommon-x11.so.0 libz.so.1
    libzstd.so.1)
list(TRANSFORM INZONE_RPM_LIBRARIES APPEND "()(64bit)")
list(JOIN INZONE_RPM_LIBRARIES ", " INZONE_RPM_LIBRARY_REQUIRES)
# Commands rather than package names: Fedora ships pw-dump in pipewire-utils, openSUSE in pipewire-tools.
set(CPACK_RPM_PACKAGE_REQUIRES "/usr/bin/pw-dump, /usr/bin/pw-cli, /usr/bin/pw-cat, /usr/bin/pactl, /usr/bin/pkexec, \
wireplumber >= 0.5, pipewire-pulseaudio, ${INZONE_RPM_LIBRARY_REQUIRES}")
set(CPACK_RPM_POST_INSTALL_SCRIPT_FILE "${CMAKE_SOURCE_DIR}/packaging/rpm/post.sh")
set(CPACK_RPM_POST_UNINSTALL_SCRIPT_FILE "${CMAKE_SOURCE_DIR}/packaging/rpm/postun.sh")
# Build-id links of the bundled Qt libraries would conflict with the distribution's Qt packages,
# and the host's rpm post-processing must not strip or rewrite the verified runtime.
set(CPACK_RPM_SPEC_MORE_DEFINE "%define _build_id_links none\n%define debug_package %{nil}\n%define __os_install_post %{nil}")
set(CPACK_RPM_EXCLUDE_FROM_AUTO_FILELIST_ADDITION
    /usr/lib/ladspa /usr/lib/udev /usr/lib/udev/rules.d /usr/lib/systemd /usr/lib/systemd/user
    /usr/libexec /usr/share/applications /usr/share/dbus-1 /usr/share/dbus-1/services
    /usr/share/icons /usr/share/icons/hicolor /usr/share/icons/hicolor/scalable
    /usr/share/icons/hicolor/scalable/apps /usr/share/lintian /usr/share/lintian/overrides
    /usr/share/man /usr/share/man/man1 /usr/share/metainfo /usr/share/polkit-1 /usr/share/polkit-1/actions)
include(CPack)
