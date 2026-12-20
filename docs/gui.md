# Qt desktop interface

The INZONE desktop provides profile, equalizer, microphone, headset, and
application-rule controls. Swift application logic connects to Qt Quick through
[Qt Bridge for Swift](https://github.com/qt/qtbridge-swift).

## Install and launch

For a packaged installation, follow the [Debian package guide](debian.md). Packages
include a private Swift runtime and do not require an installed Swift toolchain.
Both the Debian 13 and forky packages built by [GitHub Actions](ci.md) also bundle
Qt 6.11.2 with application-specific QML and plugin paths. Native packages built
with the distribution's Qt declare the corresponding library and QML dependencies.

After installation, open **INZONE Control** from the application menu or run:

```sh
inzone-gui
```

The first GUI request activates the session D-Bus service. To inspect a service
failure:

```sh
systemctl --user status inzone-control.service
journalctl --user -u inzone-control.service
```

### Build and install from source

The desktop has been tested with Swift 6.3.3 and Qt 6.11.2 and 6.12.0.

| Requirement | Minimum or required component |
| --- | --- |
| Swift | 6.3 |
| Qt | 6.10, including Core and Gui private headers, Qt Quick Controls and Layouts, Qt Wayland Client, and its platform plugin |
| Build tools | CMake 3.29, Ninja, pkg-config, and host `wayland-scanner` (`libwayland-bin` on Debian/Ubuntu) |
| System libraries | libsystemd and Wayland client development headers |
| Tests, enabled by default | Qt Quick Test, Qt Test, the QtTest QML module, Python 3, and `dbus-run-session` |

`BUILD_TESTING` defaults to `ON`, so the test requirements also apply to the
standard build and installation commands. Debian provides the QtTest QML module
in `qml6-module-qttest`. To omit tests, pass
`GUI_CMAKE_FLAGS='-DBUILD_TESTING=OFF'`. Re-enable `BUILD_TESTING` before running
`gui-test`.

```sh
make gui-build SWIFT=/path/to/swift/toolchain/usr/bin/swift
make gui-test SWIFT=/path/to/swift/toolchain/usr/bin/swift
make gui-install SWIFT=/path/to/swift/toolchain/usr/bin/swift
```

The desktop uses CMake; the CLI, TUI, and service use Swift Package Manager.
CMake fetches Qt Bridge `0.2.0-beta` at commit
`407714006dd21107b70db6547ce75e43df0c8a75`. The pin keeps the build on a known
revision of the preview API. On Qt 6.12 and later, the build adapts the pinned
bridge to the separate signal and slot indices in Qt’s private meta-object builder.

| Build variable | Default and purpose |
| --- | --- |
| `GUI_BUILD_DIRECTORY` | `build/gui`; CMake build and test output directory |
| `GUI_CMAKE_FLAGS` | Additional CMake options, such as a Qt installation prefix |
| `INSTALL_HOME` | Current desktop user's home; installation prefix is `INSTALL_HOME/.local` |

The GUI installation provides the setup utility, the profile command and the DSP
plugin used by setup. Install the system audio stack and USB access rules as
described in the repository README. Source-built GUI executables dynamically link
Qt and the selected Swift toolchain's runtime; keep those libraries installed.
The service statically links the Swift runtime and dynamically links the system
sd-bus library.

| Installed path relative to `.local` | Purpose |
| --- | --- |
| `bin/inzone-gui` | Swift Qt desktop executable |
| `bin/inzone-service` | Swift D-Bus service |
| `bin/inzone-tools`, `bin/inzone-profile` | User setup and profile commands |
| `share/inzone-linux/setup/` | Configuration templates, installer hashes and DSP plugin |
| `share/inzone-linux/gui/` | QML screens and components |
| `share/applications/dev.zeroday0619.desktop` | Application menu entry |
| `share/icons/hicolor/scalable/apps/dev.zeroday0619.svg` | Application icon |
| `share/dbus-1/services/dev.zeroday0619.service` | D-Bus activation |
| `share/systemd/user/inzone-control.service` | User service lifecycle |

## Install from a portable bundle (experimental)

When `inzone-gui` runs from a portable bundle (a directory or AppImage with
`share/inzone-linux/bundle.json`) that is not yet installed for the user, it
opens **Install INZONE on this computer**. **Install** runs
`inzone-tools install-bundle --restart-audio`, which copies the bundle under
`~/.local/lib/inzone-linux/` and adds the menu entry, D-Bus activation and
PipeWire `LADSPA_PATH` drop-ins without administrator rights; desktop audio
restarts once. **Open installed INZONE** then starts the installed copy, with
headset setup open after a first installation, and closes the portable one.
A bundle with a different version than the installed one offers **Update**.
**Not now** leaves the offer in **Settings → Installation**.

From a bundle, **Repair system files…** in the setup dialog installs only the
headset udev rule, through `inzone-tools install-udev-rule` and `pkexec`.
`inzone-gui --open-setup` opens headset setup on start.

When an AppImage manager such as Gear Lever starts the AppImage, it sets
`DESKTOPINTEGRATION`. The AppImage then stays the application: installing adds
no menu entry of its own, **Set up headset** follows instead of **Open installed
INZONE**, and a newer AppImage that the manager downloaded updates the installed
copy on start without asking.

## Update notifications

Builds configured with `-DINZONE_RELEASE_REPOSITORY=OWNER/REPOSITORY` (the CI
packages, AppImage and tarball) install `share/inzone-linux/release.json`. When
it exists, the GUI runs `inzone-tools check-update` in the background on start,
which asks the GitHub API for the repository's latest release. A newer version
opens **INZONE X is available** once no other dialog is open. It shows the release
date and the release notes, with images and HTML removed so nothing remote loads,
and a hint for the kind of installation: update through the AppImage manager,
open the new AppImage or archive, or install the new package. **Download** (or
**View release** under an AppImage manager) opens the GitHub release page;
nothing is downloaded or installed automatically. **Skip this version** stops
offering that release until a newer one appears. **Later** asks again on the next
start.

**Settings → Updates** shows the result, reopens the notes with **What's new…**,
checks immediately with **Check now** (also for a skipped version), and turns the
start-up check off with **Check when INZONE starts**. The choices live in
`~/.config/inzone-h9-ii/updates.json`. Builds without `release.json` hide the
section and never contact GitHub; `INZONE_NO_UPDATE_CHECK=1`, `--smoke-test` and
`--screenshot` also skip the check.

## Initialize from an INZONE Hub installer

Open **Settings → Set up headset** and select **Set up** with the installer field empty.
The GUI runs `inzone-tools setup --auto`. It checks the setup cache and the
desktop Downloads folder for supported EXEs, including renamed files. If
several versions match, it uses the newest catalog entry available locally.
If none match, it downloads the pinned version from Sony. Setup checks the
file size and SHA-256 before extracting audio assets.

To select a particular installer, browse for the EXE, paste its absolute path
or drop it on the path field. Setup works before the audio service is available.

User setup reads the packaged templates and writes the new configuration with
your account's permissions. On Debian, opening the dialog also checks the system
DSP plugin and the headset USB access rule. If either needs repair, choose
**Repair system files…**. KDE Plasma and GNOME use the session's Polkit agent
to request administrator authentication. Cancelling leaves the repair available
to retry. [Polkit authentication agents](https://www.freedesktop.org/software/polkit/docs/latest/pkexec.1.html)

Extraction needs no additional tools: the MSI, cabinet, and managed metadata
are read directly, without 7-Zip, .NET, or running Windows code. When setup detects existing INZONE assets or managed
configuration, **Cancel** returns to the file selection and **Force update**
refreshes those files while preserving saved sound profiles. The installer
backs up replaced files under `~/.local/state/inzone-linux/backups/`. Apply a
sound profile when ready to activate the configuration.

## Edit settings

- Select a profile to preview its options. **Apply profile** activates it.
- Equalizer sliders edit a draft. **Apply equalizer** sends all ten gains in one
  request. Failed applies retain the draft, and background refreshes preserve it.
- **Sound → Sound processing → Game playback frames** sets the block size for
  Game profiles. The default is 64 frames. Selecting a value applies the
  profile immediately and can briefly interrupt audio. See [Game playback](low-latency/README.md).
- DSP switches and device controls apply their labeled setting when activated.
  The service validates values and verifies device writes through readback.
- Microphone controls distinguish software automatic gain, host input volume,
  and hardware microphone mute.
- Create, rename, or delete custom profiles. Deletion requires confirmation;
  controller restrictions on active and referenced profiles still apply.
- Application rules select profiles by process name and priority through the
  existing automatic profile service.
- Unavailable device fields stay disabled. Errors remain visible until dismissed
  or superseded by another operation. Firmware versions are read-only.

`Ctrl+1` through `Ctrl+6` select Sound, Microphone, Headset, App profiles, About,
and Settings, respectively. `Ctrl+,` also opens Settings. `Ctrl+R` refreshes status.
Status refreshes every five seconds when no D-Bus request is pending. Changes
made by the CLI or automatic profile watcher appear in the next refresh.

### View application information

Open **About** or press `Ctrl+5` to view the application version, developer name
and email address, and MIT license information. The version comes from the CMake
project version used to build the executable. About remains available when the
D-Bus service or headset is unavailable and while a settings request is pending.

The developer profile, project repository, issue tracker, and license buttons
open their addresses in the default browser when activated. Viewing About does
not change headset or audio settings. The developer email address is selectable
for copying.

Select **Dependencies and licenses** in About to open the dependency list. Each
entry identifies the component, version, license, and source address. Select
**License** to read the included license text and notices offline.
Source buttons open the component's website in the default browser.

The [MIT license](../LICENSE) applies to the project's original source code.
Dependencies retain their own license terms. The pinned `swift-terminal` 0.0.2
[source snapshot](../Vendor/swift-terminal/UPSTREAM.md) contains no license
declaration, so the list marks its license as unavailable.

### Presentation and accessibility

On native Wayland, the navigation rail and space around the control cards
show a tinted view of the desktop behind the window. Compositors can blur
that background through the Wayland background effect protocol or the older
KWin blur protocol. With compositor blur disabled or unavailable, the desktop
still shows through the tint. The fixed toolbar also softens
scrolling application content with blur and grain. Audio controls and dialogs
use solid surfaces. The equalizer fills each band from zero to the selected gain.
[Microsoft Acrylic](https://learn.microsoft.com/en-us/windows/apps/design/style/acrylic) · [Apple HIG materials](https://developer.apple.com/design/human-interface-guidelines/materials)

**Settings → Appearance** follows the system theme by default. Light, Dark and Reduce
transparency apply to the current window. Reduce transparency makes the whole
window opaque and turns off blur. The Qt Quick software renderer uses solid
surfaces. High contrast also selects solid surfaces and the system palette. Keyboard focus scrolls clear of the toolbar.

The portable Qt shader bundle ships with the QML. After editing the fragment
shader, regenerate it with Qt Shader Tools from the repository root.

```sh
qsb --qt6 --qsbversion 64 -o gui/qml/shaders/acrylic.frag.qsb gui/qml/shaders/acrylic.frag
```

## Control architecture

```text
Qt Quick/QML -> Swift GuiModel -> session D-Bus -> Swift ControlService -> InzoneCore
```

The GUI sends typed D-Bus calls through a C adapter for systemd's sd-bus API. It
does not run shell commands to change settings. The Swift service validates
requests and invokes the same profile controller, settings stores, and headset
readback as the CLI. See the [D-Bus API](dbus.md) for the wire contract.

D-Bus requests run on a serial Swift worker queue so profile changes do not block
the Qt event loop. A QML timer publishes completed results on the GUI thread
because Qt Bridge's Linux event loop does not run Swift's main dispatch queue.
Background reads do not block editing.

The service opens and closes the HID device for each request. Releasing the
exclusive device lock between requests preserves CLI and TUI access. Device and
audio errors are separate from saved profile data, so profiles remain available
when the headset is absent.

## Validate the build

```sh
ctest --test-dir build/gui --output-on-failure
QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software \
  build/gui/bin/inzone-gui --smoke-test --screenshot /tmp/inzone-gui.png
```

The screenshot captures the Qt Quick window. The smoke test checks that a visible
root window exists; hardware write success requires separate device checks.
D-Bus integration tests cover the transport and control paths.

In Wayland sessions, the desktop selects native Wayland and uses
`dev.zeroday0619` as its application identifier. See [Wayland support](wayland.md)
for platform overrides, diagnostics, compositor targets, scaling tests, and the
acceptance record.
