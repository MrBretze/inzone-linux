#!/usr/bin/env python3
"""Build a portable INZONE bundle (AppDir, tarball, optional AppImage) from a built CMake tree.

The bundle uses the Debian package's usr/ layout with a private Qt and Swift runtime, so
`inzone-gui` runs without system Qt. `inzone-tools install-bundle` later copies the usr/
directory under ~/.local/lib/inzone-linux/<version>/. Sony assets are never included.
"""

from __future__ import annotations

import argparse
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


def project_version() -> str:
    match = re.search(r"project\(InzoneLinux VERSION ([0-9.]+)", (ROOT / "CMakeLists.txt").read_text())
    if not match:
        raise ValueError("The project version was not found in CMakeLists.txt.")
    version = match[1]
    try:
        commit = subprocess.check_output(
            ["git", "-C", str(ROOT), "rev-parse", "--short=9", "HEAD"], text=True, stderr=subprocess.DEVNULL
        ).strip()
        dirty = subprocess.run(["git", "-C", str(ROOT), "diff", "--quiet", "HEAD"]).returncode != 0
        version += f"+g{commit}" + (".dirty" if dirty else "")
    except (OSError, subprocess.CalledProcessError):
        pass
    return version


def run(*arguments: str | Path, environment: dict[str, str] | None = None) -> None:
    print("+", " ".join(str(argument) for argument in arguments), flush=True)
    subprocess.run([str(argument) for argument in arguments], check=True, env=environment)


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
        for name in ("inzone-tools", "inzone-profile"):
            subprocess.run([str(appdir / "usr/bin" / name), "--help"], check=True, env=environment,
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def build(arguments: argparse.Namespace) -> list[Path]:
    version = arguments.version or project_version()
    if not VERSION_PATTERN.match(version) or version == "current":
        raise ValueError(f"Invalid bundle version: {version}")
    architecture = platform.machine()
    name = f"inzone-linux-{version}-{architecture}"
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

    manifest = usr / "share/inzone-linux/bundle.json"
    manifest.write_text(json.dumps({"format": 1, "name": "inzone-linux", "version": version}, indent=2) + "\n")
    run(sys.executable, ROOT / "scripts/package-runtime.py", "--staging-root", appdir,
        "--swift-runtime", arguments.swift_runtime, "--qt-prefix", arguments.qt_prefix)

    (appdir / "AppRun").write_text(APP_RUN)
    (appdir / "AppRun").chmod(0o755)
    shutil.copyfile(usr / "share/applications/dev.zeroday0619.desktop", appdir / "dev.zeroday0619.desktop")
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
        run(arguments.appimagetool, "--no-appstream", appdir, image, environment=environment)
        artifacts.append(image)
    return artifacts


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--build-directory", required=True, type=Path, help="Built CMake GUI tree")
    parser.add_argument("--qt-prefix", required=True, type=Path, help="Qt installation the GUI was built with")
    parser.add_argument("--swift-runtime", required=True, type=Path, help="Toolchain usr/lib/swift/linux directory")
    parser.add_argument("--output", type=Path, default=ROOT / "build/dist")
    parser.add_argument("--version", help="Bundle version; defaults to the project version and commit")
    parser.add_argument("--cmake", default="cmake")
    parser.add_argument("--appimagetool", help="appimagetool executable; omit to build only the tarball")
    parser.add_argument("--skip-smoke-test", action="store_true")
    arguments = parser.parse_args()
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
