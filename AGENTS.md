# Project Execution Policy

## Codex requests on GitHub

Only `zeroday0619` (GitHub user ID `54426648`) may request Codex work in
issues, pull requests, and reviews, including follow-up requests. Verify
the author of the specific triggering message using GitHub's event or
comment metadata. The maintainer may request work on a contributor's issue
or pull request.

If the triggering author is different or cannot be verified, stop before
running project commands, posting a response, or making changes. Keep
automatic reviews disabled. Use the ChatGPT Codex integration for issue
and review requests. Do not spend API credits on this integration.
Any workflow that invokes Codex must check the authenticated sender's
numeric ID before starting the Codex job and verify the requesting user
on a rerun.

## Execution environment

All project commands MUST run outside sandboxed environments, under the normal
desktop user session.

This requirement applies to:

- SwiftPM, Swift, compiler, linker, Make, and test commands;
- Git status, diff, lint, and validation commands;
- reverse-engineering and asset-extraction tools;
- project CLI and TUI executables;
- PipeWire, WirePlumber, D-Bus, systemd user-session, and audio diagnostics;
- USB HID discovery, headset queries, and hardware validation.

Sandbox access may be used only to edit repository files. Do not launch a
project command or executable from a sandbox. If an operation requires explicit
permission to use the normal environment, request that permission instead of
falling back to a sandbox.

Results produced by a sandbox do not count as project validation. Re-run any
such check in the normal user environment before reporting it as passed.

Run build and test workflows as the desktop user. Do not use `sudo make`.

## Firmware boundary

Firmware support is read-only. The project may query and display the installed
headset and transceiver firmware versions. It MUST NOT look up, download,
install, flash, or otherwise execute firmware updates or vendor updater code.

## Development guide

Linux control and DSP stack for the Sony INZONE H9 II (USB `054C:0FA8`),
reverse-engineered from Windows INZONE Hub. Swift 6.3 (language mode 6),
PipeWire/WirePlumber, an Embedded Swift LADSPA plugin, and a Qt Quick desktop.
Sony binaries and decoded audio assets never enter Git (`assets/`, `downloads/`,
`analysis/payload/`, `analysis/decompiled/`, `native/inzone_dsp.so` are local).

### Commands

```sh
make swift-build       # inzone-profile, inzone-tools, inzone-service (static Swift stdlib)
make native-build      # Embedded Swift LADSPA plugin -> native/inzone_dsp.so
make swift-test        # native plugin + `swift test`, no Sony assets; asset-dependent tests skip
make check             # fetch/extract Sony assets, build all, run all Swift tests (no install)
make                   # = make install (user files in ~/.local, sudo for udev + /usr/lib/ladspa)
make gui-build         # Qt GUI + D-Bus service via CMake/Ninja in build/gui
make gui-test          # ctest on build/gui; gui-wayland-test runs isolated KWin tests
make deb               # Debian package in build/debian
make rpm QT_PREFIX=~/Qt/6.11.2/gcc_64     # RPM in build/rpm/packages (same /usr tree as the .deb)
make bundle QT_PREFIX=~/Qt/6.11.2/gcc_64  # portable tarball in build/dist (APPIMAGETOOL=... adds an AppImage)
```

Select a toolchain with `SWIFT=/path/to/usr/bin/swift` (verified: Swift 6.3.3,
Qt 6.11.2). The Makefile unsets `CC/CXX/LD/CFLAGS/...` for Swift; do the same when
invoking `swift` directly.

Single test (DSP tests load `native/inzone_dsp.so` from the repository root, so
build it first):

```sh
make native-build
swift test --filter InzoneCoreTests.FIRDSPTests
```

Test environment: `INZONE_TEST_BINARY` (built `inzone-profile`; CLI and
installation tests skip without it, `make check` sets it), `INZONE_DSP_DATA_DIR`
(DSP asset root), `INZONE_TUI_PREVIEW_DIRECTORY=DIR swift test --filter
VisualPreviewTests` then `python3 tools/render_tui_snapshot.py DIR OUT` for TUI
snapshots. Headless GUI smoke test: `QT_QPA_PLATFORM=offscreen
QT_QUICK_BACKEND=software build/gui/bin/inzone-gui --smoke-test --screenshot
/tmp/inzone-gui.png`. After editing `gui/qml/shaders/acrylic.frag`, regenerate
`acrylic.frag.qsb` with `qsb --qt6 --qsbversion 64`.

### Architecture

Three build systems own disjoint code:

1. **SwiftPM** (`Package.swift`): CLI/TUI, setup tool, D-Bus service.
2. **`native/Makefile`**: compiles `Sources/InzoneDSP/*.swift` with Embedded Swift
   into the LADSPA plugin. `InzoneDSP` is not a SwiftPM target. x86_64 adds an
   AVX2 variant selected at runtime. Keep the LADSPA callback realtime-safe: no
   allocation, file I/O, or locking.
3. **CMake** (`CMakeLists.txt`): Qt GUI (`gui/qml`, `Sources/InzoneGUI`,
   `Sources/CInzoneGuiRuntime`) with the pinned, patched Qt Bridge for Swift;
   CPack Debian packaging (`cmake/`, `packaging/debian/`, `scripts/`).

All front ends share one control layer:

```
inzone-profile (CLI + SwiftTUI) ────────────────────────────────────────────┐
inzone-gui (QML -> GuiModel) -> session D-Bus (CInzoneDBus) -> ControlService ┼-> InzoneCore
inzone-profile-auto (process-watch daemon) ─────────────────────────────────┘
```

- **InzoneCore**: HID protocol (`Device.swift`), settings and profile stores,
  Sony presets/EQ, filter decryption (`FilterCrypto`), and `ProfileController`,
  which renders PipeWire filter-chain configs from `configs/` templates
  (`GraphRenderer`), restarts WirePlumber and `inzone-filter-chain.service`,
  verifies the graph via `pw-dump`/`pw-cli`, and parks playback streams on a null
  sink during switches (`PulseStreamParking`).
- **InzoneServiceCore**: validates D-Bus requests and runs them serially; opens
  and closes the HID device per request so the CLI/TUI keep access. Wire contract:
  `docs/dbus.md`.
- **InzoneTools/InzoneToolsCore** (`inzone-tools`): downloads and verifies the
  pinned INZONE Hub installer, extracts the MSI and CAB with built-in readers (`CompoundFile`, `Cabinet`,
  `Inflate`), and reads
  EQ tables and presets from `inzonehub.dll` metadata/IL (`ManagedAssembly`,
  `ManagedAssetReader`; no .NET, nothing executed), installs user files with staged atomic publishing, and installs portable bundles under `~/.local` without root (`BundleInstaller`; only the udev rule goes through `pkexec`).
- **InzoneDiagnostics**: live PipeWire/LADSPA validation; reviewed outputs land in
  `analysis/*-results.json`.

Audio: the transceiver has Game (PCM 1) and Chat (PCM 0) sinks. Layout-specific
virtual sinks (`inzone.sony-surround*`, `inzone.sony-downmix*`) run FIR → per-ear
model BA (surround only) → spatial ALC → optional EQ/ALC/DRC chain. Routing
templates: `fps`, `music`, `voice`, `balanced`, `surround`; custom profiles
(stable UUIDs, max 256) inherit one. User state: `~/.config/inzone-h9-ii/`; debug
log: `~/.local/state/inzone-linux/debug.log` (`--debug` or `INZONE_DEBUG=1`).

### Conventions

- TUI changes follow `DESIGN.md`: `TerminalTheme` colors only, fixed 3-row header
  and 2-row footer, 72×24 minimum, `TerminalEqualColumns` for equal groups;
  validate rendered previews.
- Windows `SoundProfile.json` interop preserves unknown fields and ordering;
  Linux-only options use `x-inzone-linux-*` extensions; export fails instead of
  dropping data.
- References: `docs/features.md`, `docs/reverse-engineering.md`,
  `docs/repository-files.md`, `docs/gui.md`, `docs/wayland.md`, `docs/ci.md`,
  `docs/debian.md`.
