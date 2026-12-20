.DEFAULT_GOAL := all

SWIFT ?= swift
SWIFTC ?= $(if $(findstring /,$(SWIFT)),$(dir $(SWIFT))swiftc,swiftc)
SWIFT_FLAGS ?=
SWIFT_CONFIGURATION ?= release
SWIFT_BINARY ?= $(CURDIR)/.build/$(SWIFT_CONFIGURATION)/inzone-profile
SWIFT_TOOLS_BINARY ?= $(CURDIR)/.build/$(SWIFT_CONFIGURATION)/inzone-tools
INSTALL_HOME ?= $(HOME)
FETCH_FLAGS ?=
CMAKE ?= cmake
GUI_BUILD_DIRECTORY ?= $(CURDIR)/build/gui
GUI_CMAKE_FLAGS ?=
DEB_BUILD_DIRECTORY ?= $(CURDIR)/build/debian
DEB_CMAKE_FLAGS ?=
BUNDLE_BUILD_DIRECTORY ?= $(GUI_BUILD_DIRECTORY)
BUNDLE_OUTPUT ?= $(CURDIR)/build/dist
QT_PREFIX ?=
SWIFT_RUNTIME ?= $(if $(findstring /,$(SWIFTC)),$(abspath $(dir $(SWIFTC))../lib/swift/linux),)
APPIMAGETOOL ?=
RPM_BUILD_DIRECTORY ?= $(CURDIR)/build/rpm
PYTHON ?= python3

# Swift must use its own Clang and linker instead of inherited C build overrides.
SWIFT_ENV = env -u CC -u CXX -u LD -u AR -u CFLAGS -u CXXFLAGS -u LDFLAGS
GUI_ENV = $(SWIFT_ENV) PATH="$(if $(findstring /,$(SWIFTC)),$(dir $(SWIFTC)):)$(PATH)"

.PHONY: all sync fetch assets native-build swift-build swift-test build install check test help check-user gui-configure gui-build gui-test gui-wayland-test gui-install deb rpm bundle

all: install

check-user:
	@if [ "$$(id -u)" -eq 0 ]; then \
		printf '%s\n' 'Run make as the desktop user; only the install step uses sudo.' >&2; \
		exit 1; \
	fi

sync: check-user
	$(SWIFT_ENV) "$(SWIFT)" package resolve $(SWIFT_FLAGS)

fetch: swift-build
	"$(SWIFT_TOOLS_BINARY)" fetch --repository "$(CURDIR)" $(FETCH_FLAGS) --download-only

assets: swift-build
	"$(SWIFT_TOOLS_BINARY)" fetch --repository "$(CURDIR)" $(FETCH_FLAGS)

native-build: check-user
	$(MAKE) -C native SWIFTC="$(SWIFTC)"

swift-build: check-user
	$(SWIFT_ENV) "$(SWIFT)" build -c "$(SWIFT_CONFIGURATION)" --static-swift-stdlib $(SWIFT_FLAGS)
	@test -x "$(SWIFT_BINARY)" || { printf '%s\n' 'The built executable was not found; set SWIFT_BINARY for custom output paths.' >&2; exit 1; }
	@test -x "$(SWIFT_TOOLS_BINARY)" || { printf '%s\n' 'The built tools executable was not found; set SWIFT_TOOLS_BINARY for custom output paths.' >&2; exit 1; }

swift-test: native-build
	$(SWIFT_ENV) "$(SWIFT)" test $(SWIFT_FLAGS)

build: assets native-build swift-build

install: build
	@test -d "$(INSTALL_HOME)" || { printf '%s\n' 'INSTALL_HOME must be an existing desktop user home directory.' >&2; exit 1; }
	"$(SWIFT_TOOLS_BINARY)" install-all --home "$(INSTALL_HOME)" --repository "$(CURDIR)" --binary "$(SWIFT_BINARY)"

check: build
	INZONE_TEST_BINARY="$(SWIFT_BINARY)" $(SWIFT_ENV) "$(SWIFT)" test $(SWIFT_FLAGS)

test: check

gui-configure: check-user
	$(GUI_ENV) "$(CMAKE)" -S "$(CURDIR)" -B "$(GUI_BUILD_DIRECTORY)" -G Ninja \
		-DCMAKE_BUILD_TYPE=Release -DCMAKE_Swift_COMPILER="$(SWIFTC)" \
		-DCMAKE_INSTALL_PREFIX="$(INSTALL_HOME)/.local" $(GUI_CMAKE_FLAGS)

gui-build: gui-configure
	$(GUI_ENV) "$(CMAKE)" --build "$(GUI_BUILD_DIRECTORY)"

gui-test: gui-build
	ctest --test-dir "$(GUI_BUILD_DIRECTORY)" --output-on-failure

gui-wayland-test:
	$(MAKE) gui-build GUI_CMAKE_FLAGS="$(GUI_CMAKE_FLAGS) -DINZONE_WAYLAND_TESTS=ON"
	ctest --test-dir "$(GUI_BUILD_DIRECTORY)" --output-on-failure -L wayland

gui-install: gui-build
	"$(CMAKE)" --install "$(GUI_BUILD_DIRECTORY)"
	systemctl --user daemon-reload

deb: check-user
	$(GUI_ENV) "$(CMAKE)" -S "$(CURDIR)" -B "$(DEB_BUILD_DIRECTORY)" -G Ninja \
		-DCMAKE_BUILD_TYPE=Release -DCMAKE_Swift_COMPILER="$(SWIFTC)" \
		-DCMAKE_INSTALL_PREFIX=/usr -DINZONE_DEBIAN_PACKAGE=ON $(DEB_CMAKE_FLAGS)
	$(GUI_ENV) "$(CMAKE)" --build "$(DEB_BUILD_DIRECTORY)"
	cd "$(DEB_BUILD_DIRECTORY)" && cpack -G DEB

# RPM: the Debian package's /usr tree with a private Qt SDK, packaged by CPack's RPM generator.
rpm: check-user
	@test -n "$(QT_PREFIX)" || { printf '%s\n' 'Set QT_PREFIX to the Qt SDK bundled in the RPM, for example ~/Qt/6.11.2/gcc_64.' >&2; exit 1; }
	$(GUI_ENV) "$(CMAKE)" -S "$(CURDIR)" -B "$(RPM_BUILD_DIRECTORY)" -G Ninja \
		-DCMAKE_BUILD_TYPE=Release -DCMAKE_Swift_COMPILER="$(SWIFTC)" -DCMAKE_PREFIX_PATH="$(QT_PREFIX)" \
		-DCMAKE_INSTALL_PREFIX=/usr -DINZONE_DEBIAN_PACKAGE=ON -DINZONE_BUNDLED_QT_PREFIX="$(QT_PREFIX)" \
		-DBUILD_TESTING=OFF $(RPM_CMAKE_FLAGS)
	$(GUI_ENV) "$(CMAKE)" --build "$(RPM_BUILD_DIRECTORY)"
	cd "$(RPM_BUILD_DIRECTORY)" && cpack -G RPM

# Portable bundle: tarball, plus an AppImage when APPIMAGETOOL is set. Needs a dedicated Qt SDK.
# APPIMAGE_UPDATE_INFORMATION embeds update information and writes a .zsync file (needs zsyncmake).
bundle: check-user
	@test -n "$(QT_PREFIX)" || { printf '%s\n' 'Set QT_PREFIX to the Qt SDK the GUI is built with, for example ~/Qt/6.11.2/gcc_64.' >&2; exit 1; }
	@test -n "$(SWIFT_RUNTIME)" || { printf '%s\n' 'Set SWIFT to a toolchain path, or SWIFT_RUNTIME to its usr/lib/swift/linux directory.' >&2; exit 1; }
	$(GUI_ENV) "$(CMAKE)" -S "$(CURDIR)" -B "$(BUNDLE_BUILD_DIRECTORY)" -G Ninja \
		-DCMAKE_BUILD_TYPE=Release -DCMAKE_Swift_COMPILER="$(SWIFTC)" \
		-DCMAKE_PREFIX_PATH="$(QT_PREFIX)" $(GUI_CMAKE_FLAGS)
	$(GUI_ENV) "$(CMAKE)" --build "$(BUNDLE_BUILD_DIRECTORY)"
	"$(PYTHON)" "$(CURDIR)/scripts/build-bundle.py" --build-directory "$(BUNDLE_BUILD_DIRECTORY)" \
		--qt-prefix "$(QT_PREFIX)" --swift-runtime "$(SWIFT_RUNTIME)" --output "$(BUNDLE_OUTPUT)" \
		--cmake "$(CMAKE)" $(if $(APPIMAGETOOL),--appimagetool "$(APPIMAGETOOL)") \
		$(if $(APPIMAGE_UPDATE_INFORMATION),--update-information "$(APPIMAGE_UPDATE_INFORMATION)")

help:
	@printf '%s\n' \
		'make / make install  Download assets, build Swift, and install the CLI, DSP, and configs.' \
		'make sync            Resolve the Swift package dependencies.' \
		'make fetch           Download and verify the pinned installer only.' \
		'make assets          Download and extract the required runtime assets.' \
		'make native-build    Build the LADSPA DSP plugin with Embedded Swift.' \
		'make swift-build     Build inzone-profile and inzone-tools with a statically linked Swift runtime.' \
		'make swift-test      Run Swift unit tests without preparing vendor assets.' \
		'make build           Prepare assets and build the Swift executables and DSP plugin.' \
		'make check / test    Prepare assets, build, and run Swift tests without installing.' \
		'make gui-build       Build the Qt Quick desktop and Swift D-Bus service.' \
		'make gui-test        Build and smoke-test the desktop interface.' \
		'make gui-wayland-test Run native Wayland tests with an isolated KWin compositor.' \
		'make gui-install     Install the desktop and D-Bus service under INSTALL_HOME/.local.' \
		'make deb             Build the complete Debian package for the build distribution.' \
		'make rpm             Build an RPM with the Qt SDK from QT_PREFIX bundled.' \
		'make bundle          Build a portable tarball (and AppImage with APPIMAGETOOL) with QT_PREFIX.' \
		'' \
		'Variables: INSTALL_HOME=$$HOME, FETCH_FLAGS=' \
		'Swift: SWIFT=swift, SWIFT_FLAGS=, SWIFT_CONFIGURATION=release, SWIFT_BINARY=.build/release/inzone-profile' \
		'Tools: SWIFT_TOOLS_BINARY=.build/release/inzone-tools' \
		'DSP: SWIFTC=swiftc, SWIFT_DSP_FLAGS=-O -whole-module-optimization' \
		'Offline assets: make assets FETCH_FLAGS=--offline (requires prepared Swift packages and extraction tools)' \
		'Runtime: native Swift executable at $$INSTALL_HOME/.local/bin/inzone-profile.' \
		'Configs: profile templates, WirePlumber rules, systemd user units, and udev rules.' \
		'Reinstall: back up existing files, refresh templates, and preserve user state and legacy installed files.' \
		'Run make without sudo; install writes user files first and requests administrator privileges only for fixed system paths.'
