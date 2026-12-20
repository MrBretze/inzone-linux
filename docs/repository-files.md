# Repository files and asset lifecycle

This reference covers source files, generated assets, build targets, and
installation behavior. Package installation is documented in
[Debian packaging](debian.md); automated package builds are documented in
[package CI](ci.md).

## Tracked and local files

Sony installers, binaries, and decoded audio assets remain outside Git. Asset
preparation verifies the pinned installer from Sony's servers and extracts the
required filters and EQ tables locally without executing Windows binaries.
The repository contains application source, the LADSPA interface, desktop and
audio configuration, tests, and reviewed analysis summaries.

| Category | Tracked files | Local files excluded from Git |
| --- | --- | --- |
| Build and packaging | `Makefile`, `CMakeLists.txt`, `CMakePresets.json`, `Package.swift`, `Package.resolved`, `.github/workflows/`, `cmake/`, `packaging/`, `scripts/`, `native/Makefile`, `native/exports.map` | `.build/`, `.swiftpm/`, `build/`, `.deb` packages, object files, temporary files, and download caches |
| Application source | `Sources/`, including CLI, TUI, GUI, D-Bus, HID, parsers, `InzoneDSP`, and `CLADSPA` | Built executables and `native/inzone_dsp.so` |
| Configuration | `configs/` audio templates, `configs/systemd/`, `configs/dbus/`, `configs/udev/70-inzone-h9-ii.rules`, and `gui/` QML, desktop entry, and icon | `~/.config/inzone-h9-ii/` and active WirePlumber session state |
| Asset and installation tools | `Sources/InzoneTools/`, `Sources/InzoneToolsCore/` | `tools/ilspycmd`, `tools/.store/`, `.dotnet/`, and `.nuget/` |
| Analysis | `docs/`, `evidence/installer.json`, and `analysis/README.md` | `downloads/`, `analysis/payload/`, `analysis/decompiled/`, `analysis/reverse-engineering-inventory.json`, disassembly, and raw dumps |
| Audio assets | No Sony audio assets | `assets/`, including EQ tables, HRTF data, and correction filters |
| Validation | `Tests/` and selected reviewed `analysis/*-results.json` and device-write summaries | Unreviewed generated JSON, raw audio (`*.wav`, `*.f32`), and USB HID traces |
| Backups | None | `backups/` and `~/.local/state/inzone-linux/backups/` |

`analysis/reverse-engineering-inventory.json` records the
`implemented-non-account-features` scope, selected managed source types, and
feature payload sizes and SHA-256 hashes. Firmware-related entries are marked
`catalog-only-do-not-execute`. Updater payloads are excluded from the retained
feature payload set and are not installed or executed.

The pinned `inzonevirtualizer.dll` remains non-executable input for local
personalization decoding. Windows PE files are not accepted as Linux
application executables.

## Build targets

Run project builds as the desktop user. These arrows show prerequisite
relationships in the top-level [Makefile](../Makefile):

```mermaid
flowchart LR
    S[make swift-build] --> A[make assets]
    S --> F[make fetch]
    S --> B[make build]
    A --> B
    N[make native-build] --> B
    B --> I[make install]
    B --> C[make check / make test]
```

`make install` builds and installs the stack. Run `make check` separately to
execute tests before installation.

| Command | Behavior |
| --- | --- |
| `make` or `make install` | Prepare assets, build the stack, and install user files; request `sudo` for the system udev and LADSPA files |
| `make sync` | Resolve Swift dependencies using `Package.swift` and `Package.resolved` |
| `make fetch` | Download `INZONEHub_Setup_1.0.21.0.exe` and verify its size and SHA-256 |
| `make assets` | Prepare filters and EQ tables, the retained payload set, and the analysis inventory |
| `make native-build` | Compile `Sources/InzoneDSP/` as the Embedded Swift LADSPA plugin `native/inzone_dsp.so` |
| `make swift-build` | Build the CLI, setup utility, and service with a statically linked Swift runtime |
| `make swift-test` | Build the DSP plugin and run Swift tests without preparing Sony assets; asset-dependent tests may skip |
| `make check` or `make test` | Prepare assets, build, and run Swift tests without installing |
| `make gui-build`, `make gui-test`, `make gui-install` | Build, test, or install the Qt desktop and D-Bus service; see [GUI documentation](gui.md) |
| `make gui-wayland-test` | Run the isolated native Wayland suite; see [Wayland validation](wayland.md) |
| `make deb` | Build a Debian package with its Swift runtime; see [Debian packaging](debian.md) |
| `make help` | Print targets and configuration variables |

The [Debian packages workflow](ci.md) is configured to build and verify `trixie`
and `forky` amd64 packages. Sony asset preparation remains a separate user step.

## Asset preparation

Extraction needs no external tools. Built-in readers take `Data1.cab` out of
the MSI compound file (`CompoundFile`), unpack its MSZIP folders (`Cabinet`,
`Inflate`), and statically extract HRTF filters and model correction filters.
The extractor then reads the ten-band EQ tables and
preset gains from the `inzonehub.dll` metadata and IL with a built-in ECMA-335
reader (`ManagedAssembly`). No .NET runtime or decompiler is needed, and no
managed code is executed. The prepared assets and retained payloads are staged before publication.
Directory exchanges publish the completed data only after every transformation
succeeds. Known updater payload names are removed from the retained set.

`--ilspycmd` is optional and only writes decompiled sources to
`analysis/decompiled/` for reverse-engineering review. It must be a regular ELF64 executable for the host
architecture with an executable `PT_LOAD` segment. The extractor rejects PE
files and runs the validated open inode through
`/proc/<parent-pid>/fd/<descriptor>`. Replacing the source pathname after
validation does not change the executable selected for that operation.

## Installation behavior

`inzone-tools install-all` writes user files before requesting administrator
privileges for fixed system paths. User files go under `~/.local/bin`,
`~/.local/share`, and `~/.config`. System writes target `/etc/udev/rules.d` and
`/usr/lib/ladspa`. Do not run the build with `sudo make`.

The installer copies the root helper executable, DSP plugin, and udev rule into
sealed `memfd` snapshots. It verifies the source hashes and passes the snapshots
to the privileged helper instead of reopening source paths after authentication.

For each asset-bank update, the installer builds and validates the standard and
downmix banks in a private staging directory, including eight WAV files,
`fir-bank.bin`, and the manifest. It exchanges that directory with the installed
bank and retains the previous bank for existing readers. A later publication
failure restores the previous bank.

Reinstallation preserves `profile-settings.json`, `sound-profiles.json`, and
`auto-profiles.json`. It regenerates the active WirePlumber profile and the
selected filter-chain fragment under `~/.config/inzone-h9-ii/filter-chain.conf.d/`.
Existing managed files are backed up under
`~/.local/state/inzone-linux/backups/` before replacement.

### Portable bundle installation (experimental)

Build a bundle with `make bundle SWIFT=/path/to/usr/bin/swift
QT_PREFIX=~/Qt/6.11.2/gcc_64`. It builds the GUI tree (`BUNDLE_BUILD_DIRECTORY`,
default `build/gui`), then `scripts/build-bundle.py` installs it into an AppDir
`usr/` prefix, writes `bundle.json` with a version unique to the build, and runs
`scripts/package-runtime.py` to copy the private Qt and Swift runtime with
`$ORIGIN` search paths. It removes the D-Bus and systemd files that name the build
prefix, adds `AppRun`, the desktop entry and icon, starts the GUI offscreen with a
clean environment as a self-containment check, and writes
`build/dist/inzone-linux-<release>-<arch>.tar.gz`, for example
`inzone-linux-0.1.0-x86_64.tar.gz`. With `APPIMAGETOOL` set it also
writes an AppImage whose desktop entry carries `X-AppImage-Version`.
`APPIMAGE_UPDATE_INFORMATION` embeds AppImage update information and writes the
matching `.AppImage.zsync` file, which needs `zsyncmake`; release builds use
`gh-releases-zsync|OWNER|REPO|latest|inzone-linux-*-x86_64.AppImage.zsync`. The bundle contains no Sony files; `patchelf` must be on
`PATH`. Binaries built on Ubuntu 24.04 require glibc 2.38 or newer at run time.

The version is `<project>+g<commit>[.dirty].b<UTC time>`, for example
`0.1.0+gf1d8e3695.b20261220192843`; `SOURCE_DATE_EPOCH` sets the time for
reproducible builds, and `--version` overrides the whole value. The GUI offers an
update whenever the bundle and installed versions differ, so two builds of the
same tree must not share a version. File names carry only the release part before `+`.

Fresh desktops miss two things the Debian package gets from its dependencies.
Ubuntu does not install `libopengl0`, so `CMakeLists.txt` sets
`OpenGL_GL_PREFERENCE=LEGACY` and the GUI links `libGL.so.1`, which Qt already
needs; the bundle build fails if an executable still links `libOpenGL.so.0` or
`libGLX.so.0`. Ubuntu also lacks `pactl`, so the bundle copies the build host's
`pactl` with `libpulse`, `libpulsecommon`, `libapparmor` and `libasyncns` into
`lib/inzone-linux/tools`, with their copyright notices. `SystemCommandRunner`
appends that directory to `PATH`, so a system `pactl` always wins. The build host
needs `pulseaudio-utils`, and `file` when building an AppImage.

A portable bundle is a relocatable install prefix with
`share/inzone-linux/bundle.json` (`{"format": 1, "name": "inzone-linux",
"version": ...}`). `inzone-tools install-bundle`, run from the bundle, installs
it for the desktop user without root, which also works on systems whose `/usr`
is read-only:

- copies the bundle to `~/.local/lib/inzone-linux/<version>/` through a staging
  directory and points the `current` link at it, keeping only the current and
  previous versions;
- links `inzone-gui`, `inzone-profile` and `inzone-tools` from `~/.local/bin`;
- writes the D-Bus activation file, `inzone-control.service`, the desktop entry
  and the icon with absolute `current/bin` paths;
- adds `50-inzone-ladspa.conf` drop-ins for `pipewire.service` and
  `wireplumber.service` that put `~/.local/lib/ladspa` first in `LADSPA_PATH`, so
  hardware-node filter graphs find the unversioned `inzone_dsp` plugin that
  package setup writes there;
- reloads systemd and D-Bus. `--restart-audio` restarts PipeWire when a drop-in
  changed.

With `--no-desktop-entry` it writes no desktop entry or icon, and removes the
ones whose `Exec` points into `~/.local/lib/inzone-linux/`, leaving entries
written by other installers alone.

AppImage managers such as Gear Lever copy the AppImage, write their own menu
entry and replace the file when the release's `.zsync` changes. They start it
with `DESKTOPINTEGRATION` set. The GUI then treats the AppImage as the
application: it installs the bundle with `--no-desktop-entry`, so the menu holds
one entry, and continues to headset setup instead of opening the installed copy.
When the manager has replaced the AppImage with a build whose `.b<UTC time>` stamp
is newer than the installed one, the GUI installs it on start without asking; an
older build still asks.

Files that differ are backed up under
`~/.local/state/inzone-linux/backups/bundle-<stamp>/`; a failed write restores
them. Units written by `setup` from an installed bundle use the stable
`current/bin/inzone-profile` path so updates do not break them.

`inzone-tools check-update` reads `share/inzone-linux/release.json` next to its
executable (`{"format": 1, "repository": "OWNER/REPOSITORY", "version": ...}`,
written by CMake when `INZONE_RELEASE_REPOSITORY` is set) and asks
`https://api.github.com/repos/OWNER/REPOSITORY/releases/latest` for the latest
release. It prints JSON with `status` (`unavailable`, `disabled`, `current`,
`skipped` or `available`), the current version and the release version, page,
date and cleaned notes. Without `--force` it makes no request when automatic
checks are off and reports a skipped version as `skipped`; `--skip VERSION` and
`--automatic on|off` only save those choices in
`~/.config/inzone-h9-ii/updates.json`. It never downloads or installs anything.

`inzone-tools install-udev-rule` is the only step that needs administrator
rights. It runs a fixed `/bin/sh` script through `pkexec`, passing the
compiled-in rule on standard input with its SHA-256; the script verifies the
digest, moves the rule into `/etc/udev/rules.d/` atomically and triggers
`hidraw` devices. `--check` reports whether an identical rule is already in
`/etc/udev/rules.d`, `/usr/lib/udev/rules.d` or `/lib/udev/rules.d`.

`InzonePaths` resolves the home directory to its canonical path. On Fedora
Atomic variants `/home` links to `/var/home`, and the symlink-refusing directory
walks below the home would otherwise reject it.

### Audio service lifecycle

`inzone-filter-chain.service` reads its base configuration and active fragment
from `~/.config/inzone-h9-ii/`. User setup enables it through
`~/.config/systemd/user/default.target.wants/`.

On each start, `inzone-profile --run-filter-chain` reads the Intel hybrid
`cpu_core` and `cpu_atom` PMU lists. If both are present and disjoint, the
launcher passes the online performance CPUs allowed by the service to
PipeWire as `thread.affinity`. Only the INZONE audio data loop uses that mask.
The main thread, real-time helper and desktop audio services retain their
normal CPU placement. Other vendors, non-hybrid Intel CPUs, missing topology
and empty intersections use the default PipeWire arguments.

Profile changes restart this service and WirePlumber while PipeWire and
pipewire-pulse remain running. The controller parks playback streams from INZONE
outputs on a temporary null sink, restores their selected or explicit original
routes, and removes the temporary sink.

When upgrading the former daemon DSP configuration, the source installer backs
up `~/.config/pipewire/pipewire.conf.d/51-inzone-h9-ii-dsp.conf` and replaces it
with `{}`. It restarts desktop audio once to unload the old daemon filter
modules. Debian package installation and `inzone-tools setup` do not restart
audio; see [package setup](debian.md) for activation steps.

Atomic replacement provides runtime visibility and rollback after reported
errors. It does not provide a journaled transaction across user files, system
files, and audio services that survives every power failure.

## Build configuration examples

Offline asset preparation requires local Swift dependencies and extraction
tools. It looks in `downloads/` for the 1.0.21.0 installer first and uses the
cached 1.0.19.0 installer if the newer file is absent.

```sh
make assets FETCH_FLAGS=--offline
```

Use `--installer` to select either release by path. The extractor identifies
the file by size and SHA-256 and verifies its MSI and payload against the
matching release in the [installer manifest](../evidence/installer.json).

```sh
make assets FETCH_FLAGS='--installer /path/to/INZONEHub_Setup_1.0.19.0.exe'
```

Select a Swift toolchain:

```sh
make SWIFT=/opt/swift/usr/bin/swift SWIFTC=/opt/swift/usr/bin/swiftc
```

## Review files before committing

Check ignored files and the staged file list before publishing changes:

```sh
git status --short --ignored
git ls-files --stage
```

Keep proprietary installers, DLLs, encrypted filters, decoded assets, raw
captures, and build output out of Git. If a local file was staged accidentally,
untrack it while retaining the local copy:

```sh
git rm --cached <filename>
```
