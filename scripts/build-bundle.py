#!/usr/bin/env python3
"""Build a portable INZONE bundle (AppDir, tarball, optional AppImage) from a built CMake tree.

The bundle uses the Debian package's usr/ layout with a private Qt and Swift runtime, so
`inzone-gui` runs without system Qt. `inzone-tools install-bundle` later copies the usr/
directory under ~/.local/lib/inzone-linux/<version>/. Sony assets are never included.
"""

from __future__ import annotations

import argparse
from datetime import datetime, timezone
import json
import os
from pathlib import Path
import platform
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile


ROOT = Path(__file__).resolve().parent.parent
EXECUTABLES = ("inzone-gui", "inzone-profile", "inzone-service", "inzone-tools")
REQUIRED = (
    "share/inzone-linux/gui/Main.qml",
    "share/inzone-linux/setup/native/inzone_dsp.so",
    "share/inzone-linux/setup/configs/filter-chain.conf",
    "share/applications/dev.zeroday0619.desktop",
    "share/icons/hicolor/scalable/apps/dev.zeroday0619.svg",
)
# The installed bundle writes these itself with paths under ~/.local; the CMake copies name the build prefix.
PREFIX_SPECIFIC = ("share/dbus-1", "share/systemd", "lib/systemd")
VERSION_PATTERN = re.compile(r"^[0-9A-Za-z][0-9A-Za-z._+-]{0,63}$")
APP_RUN = """#!/bin/sh
# Starts the bundled desktop application; it offers to install itself for the current user.
here=$(dirname "$(readlink -f "$0")")
exec "$here/usr/bin/inzone-gui" "$@"
"""


def build_stamp() -> str:
    """UTC build time, from SOURCE_DATE_EPOCH when set so reproducible builds keep their version."""
    epoch = os.environ.get("SOURCE_DATE_EPOCH")
    moment = datetime.fromtimestamp(int(epoch), timezone.utc) if epoch else datetime.now(timezone.utc)
    return moment.strftime("%Y%m%d%H%M%S")


def project_version(stamp: str | None = None) -> str:
    """Returns <project>+g<commit>[.dirty].b<UTC time>, unique per build.

    The GUI offers an update whenever the bundle and installed versions differ, so two builds of
    the same commit, or of the same uncommitted tree, must not share a version.
    """
    match = re.search(r"project\(InzoneLinux VERSION ([0-9.]+)", (ROOT / "CMakeLists.txt").read_text())
    if not match:
        raise ValueError("The project version was not found in CMakeLists.txt.")
    metadata = []
    try:
        commit = subprocess.check_output(
            ["git", "-C", str(ROOT), "rev-parse", "--short=9", "HEAD"], text=True, stderr=subprocess.DEVNULL
        ).strip()
        dirty = subprocess.run(["git", "-C", str(ROOT), "diff", "--quiet", "HEAD"]).returncode != 0
        metadata += [f"g{commit}"] + (["dirty"] if dirty else [])
    except (OSError, subprocess.CalledProcessError):
        pass
    metadata.append("b" + (stamp or build_stamp()))
    return match[1] + "+" + ".".join(metadata)


def run(*arguments: str | Path, environment: dict[str, str] | None = None, cwd: Path | None = None) -> None:
    print("+", " ".join(str(argument) for argument in arguments), flush=True)
    subprocess.run([str(argument) for argument in arguments], check=True, env=environment, cwd=cwd)


def smoke_test(appdir: Path) -> None:
    """Starts the GUI offscreen with a clean environment to prove Qt and Swift are self-contained."""
    with tempfile.TemporaryDirectory(prefix="inzone-bundle-smoke-") as home:
        environment = {
            "HOME": home, "PATH": "/usr/bin:/bin", "LANG": "C.UTF-8", "XDG_RUNTIME_DIR": home,
            "QT_QPA_PLATFORM": "offscreen", "QT_QUICK_BACKEND": "software",
        }
        screenshot = Path(home) / "window.png"
        run(appdir / "AppRun", "--smoke-test", "--screenshot", screenshot, environment=environment)
        if not screenshot.is_file() or screenshot.stat().st_size == 0:
            raise ValueError("The bundled GUI started but did not render a window.")
        subprocess.run([str(appdir / "usr/lib/inzone-linux/tools/pactl"), "--version"], check=True,
                       env=environment, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        for name in ("inzone-tools", "inzone-profile"):
            subprocess.run([str(appdir / "usr/bin" / name), "--help"], check=True, env=environment,
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


# GLVND libraries that desktop distributions do not always install (Ubuntu lacks libopengl0 by
# default). The executables call no GL function, so linking them directly only breaks start-up.
OPTIONAL_HOST_LIBRARIES = {"libOpenGL.so.0", "libGLX.so.0"}


def check_host_libraries(usr: Path) -> None:
    """Rejects executables that link host libraries a fresh desktop may not provide."""
    for name in EXECUTABLES:
        dynamic = subprocess.run(["readelf", "-d", str(usr / "bin" / name)], check=True,
                                 capture_output=True, text=True, env={**os.environ, "LC_ALL": "C"}).stdout
        needed = set(re.findall(r"\(NEEDED\)\s+Shared library: \[([^\]]+)\]", dynamic))
        unexpected = sorted(needed & OPTIONAL_HOST_LIBRARIES)
        if unexpected:
            raise ValueError(f"bin/{name} links {', '.join(unexpected)}, which fresh desktops may lack; "
                             "configure with OpenGL_GL_PREFERENCE=LEGACY, as CMakeLists.txt does.")


# pactl is the only audio tool the services need that a desktop may lack: Ubuntu installs PipeWire
# and libpulse0, but not pulseaudio-utils. The services append this directory to PATH, so a system
# pactl always wins. libpulsecommon carries the PulseAudio version in its name, so libpulse is bundled too.
# Ubuntu builds libpulsecommon with AppArmor and libasyncns, which other desktops may not install.
PACTL_LIBRARIES = re.compile(r"^(libpulse\.so\.0|libpulsecommon-[0-9.]+\.so|libapparmor\.so\.1|libasyncns\.so\.0)$")
PACTL_NOTICES = ("pulseaudio-utils", "libpulse0", "libapparmor1", "libasyncns0")


def stage_pactl(usr: Path) -> None:
    """Copies the build host's pactl with its PulseAudio client libraries into lib/inzone-linux/tools."""
    pactl = shutil.which("pactl")
    if pactl is None:
        raise ValueError("pactl is missing on the build host; install pulseaudio-utils.")
    tools = usr / "lib/inzone-linux/tools"
    libraries = tools / "lib"
    libraries.mkdir(parents=True)
    linked = subprocess.run(["ldd", pactl], check=True, capture_output=True, text=True).stdout
    copied = []
    for line in linked.splitlines():
        match = re.match(r"\s*(\S+) => (/\S+)", line)
        if match and PACTL_LIBRARIES.match(match.group(1)):
            shutil.copyfile(match.group(2), libraries / match.group(1))
            copied.append(libraries / match.group(1))
    names = sorted(path.name for path in copied)
    if not any(name.startswith("libpulsecommon-") for name in names) or "libpulse.so.0" not in names:
        raise ValueError("pactl does not link libpulse.so.0 and a libpulsecommon library.")
    shutil.copyfile(pactl, tools / "pactl")
    (tools / "pactl").chmod(0o755)
    run("patchelf", "--set-rpath", "$ORIGIN/lib", tools / "pactl")
    for library in copied:
        library.chmod(0o644)
        run("patchelf", "--set-rpath", "$ORIGIN", library)
    notices = usr / "share/doc/inzone-linux/licenses/pactl"
    notices.mkdir(parents=True, exist_ok=True)
    for package in PACTL_NOTICES:
        source = Path("/usr/share/doc") / package / "copyright"
        if not source.is_file():
            raise ValueError(f"The {package} copyright notice is missing: {source}.")
        shutil.copyfile(source, notices / f"{package}.copyright")


def build(arguments: argparse.Namespace) -> list[Path]:
    version = arguments.version or project_version()
    if not VERSION_PATTERN.match(version) or version == "current":
        raise ValueError(f"Invalid bundle version: {version}")
    architecture = platform.machine()
    # File names carry only the release; the unique build version lives in bundle.json.
    release = version.split("+", 1)[0]
    name = f"inzone-linux-{release}-{architecture}"
    output = arguments.output.resolve()
    output.mkdir(parents=True, exist_ok=True)
    appdir = output / name
    if appdir.exists():
        shutil.rmtree(appdir)
    usr = appdir / "usr"

    run(arguments.cmake, "--install", arguments.build_directory, "--prefix", usr)
    for relative in PREFIX_SPECIFIC:
        shutil.rmtree(usr / relative, ignore_errors=True)
    missing = [f"bin/{name}" for name in EXECUTABLES if not os.access(usr / "bin" / name, os.X_OK)]
    missing += [relative for relative in REQUIRED if not (usr / relative).is_file()]
    if missing:
        raise ValueError("The CMake installation is incomplete: " + ", ".join(missing))
    check_host_libraries(usr)

    manifest = usr / "share/inzone-linux/bundle.json"
    manifest.write_text(json.dumps({"format": 1, "name": "inzone-linux", "version": version}, indent=2) + "\n")
    run(sys.executable, ROOT / "scripts/package-runtime.py", "--staging-root", appdir,
        "--swift-runtime", arguments.swift_runtime, "--qt-prefix", arguments.qt_prefix)
    stage_pactl(usr)

    (appdir / "AppRun").write_text(APP_RUN)
    (appdir / "AppRun").chmod(0o755)
    # AppImage managers such as Gear Lever show X-AppImage-Version; the full build version stays in bundle.json.
    desktop = (usr / "share/applications/dev.zeroday0619.desktop").read_text()
    if "X-AppImage-Version=" not in desktop:
        desktop = desktop.replace("[Desktop Entry]\n", f"[Desktop Entry]\nX-AppImage-Version={release}\n", 1)
    (appdir / "dev.zeroday0619.desktop").write_text(desktop)
    shutil.copyfile(usr / "share/icons/hicolor/scalable/apps/dev.zeroday0619.svg", appdir / "dev.zeroday0619.svg")
    (appdir / ".DirIcon").symlink_to("dev.zeroday0619.svg")
    (appdir / "inzone-gui").symlink_to("usr/bin/inzone-gui")

    if not arguments.skip_smoke_test:
        smoke_test(appdir)

    artifacts = []
    archive = output / f"{name}.tar.gz"
    with tarfile.open(archive, "w:gz") as stream:
        stream.add(appdir, arcname=name)
    artifacts.append(archive)
    if arguments.appimagetool:
        image = output / f"{name}.AppImage"
        environment = dict(os.environ, ARCH=architecture, APPIMAGE_EXTRACT_AND_RUN="1")
        update = ["--updateinformation", arguments.update_information] if arguments.update_information else []
        # appimagetool writes the .zsync file into its working directory.
        run(arguments.appimagetool, "--no-appstream", *update, appdir, image, environment=environment, cwd=output)
        artifacts.append(image)
        if arguments.update_information:
            zsync = output / f"{image.name}.zsync"
            if not zsync.is_file():
                raise RuntimeError(f"appimagetool did not write {zsync.name}")
            artifacts.append(zsync)
    return artifacts


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--build-directory", required=True, type=Path, help="Built CMake GUI tree")
    parser.add_argument("--qt-prefix", required=True, type=Path, help="Qt installation the GUI was built with")
    parser.add_argument("--swift-runtime", required=True, type=Path, help="Toolchain usr/lib/swift/linux directory")
    parser.add_argument("--output", type=Path, default=ROOT / "build/dist")
    parser.add_argument("--version", help="Bundle version; defaults to <project>+g<commit>[.dirty].b<UTC build time>")
    parser.add_argument("--cmake", default="cmake")
    parser.add_argument("--appimagetool", help="appimagetool executable; omit to build only the tarball")
    parser.add_argument("--update-information",
                        help="AppImage update information, e.g. gh-releases-zsync|OWNER|REPO|latest|"
                             "inzone-linux-*-x86_64.AppImage.zsync; also writes the .zsync file")
    parser.add_argument("--skip-smoke-test", action="store_true")
    arguments = parser.parse_args()
    # appimagetool needs file(1); fail before the long build instead of after it.
    if arguments.appimagetool and not shutil.which("file"):
        parser.error("appimagetool requires the file command; install it or build the AppImage on another host.")
    if arguments.update_information:
        if not arguments.appimagetool:
            parser.error("--update-information needs --appimagetool.")
        if not shutil.which("zsyncmake"):
            parser.error("--update-information needs zsyncmake (package zsync) to write the .zsync file.")
    try:
        artifacts = build(arguments)
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        print(f"Bundle build failed: {error}", file=sys.stderr)
        return 1
    for artifact in artifacts:
        print(f"Built {artifact} ({artifact.stat().st_size / 1_000_000:.0f} MB)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
