#!/usr/bin/env python3
"""Verify an INZONE RPM: payload layout, declared library requirements, and absent build-id links.

The RPM disables automatic dependencies so the private Qt and Swift runtime does not pull in the
distribution's Qt. Every system library the payload links must therefore be declared by hand.
"""

from __future__ import annotations

import argparse
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

# Provided by glibc, libgcc and libstdc++, which every RPM distribution installs.
BASE_LIBRARIES = re.compile(r"^(libc|libm|libdl|libpthread|librt|libresolv|libgcc_s|libstdc\+\+|ld-linux-x86-64)\.so")
REQUIRED_FILES = (
    "usr/bin/inzone-gui", "usr/bin/inzone-profile", "usr/bin/inzone-service", "usr/bin/inzone-tools",
    "usr/lib/ladspa/inzone_dsp.so", "usr/lib/udev/rules.d/70-inzone-h9-ii.rules",
    "usr/lib/systemd/user/inzone-control.service", "usr/lib/systemd/user/inzone-filter-chain.service",
    "usr/libexec/inzone-linux/repair-system", "usr/share/dbus-1/services/dev.zeroday0619.service",
    "usr/share/applications/dev.zeroday0619.desktop",
)


def needed(path: Path) -> list[str]:
    result = subprocess.run(["readelf", "-d", str(path)], capture_output=True, text=True,
                            env={**os.environ, "LC_ALL": "C"})
    return re.findall(r"\(NEEDED\)\s+Shared library: \[([^\]]+)\]", result.stdout) if result.returncode == 0 else []


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("package", type=Path)
    package = parser.parse_args().package.resolve(strict=True)
    errors = []
    requires = set(subprocess.check_output(["rpm", "-qpR", str(package)], text=True).split("\n"))
    files = subprocess.check_output(["rpm", "-qpl", str(package)], text=True).splitlines()
    if any("/.build-id/" in name for name in files):
        errors.append("The package contains .build-id links that would conflict with distribution packages.")
    with tempfile.TemporaryDirectory(prefix="inzone-rpm-") as directory:
        root = Path(directory)
        payload = subprocess.Popen(["rpm2cpio", str(package)], stdout=subprocess.PIPE)
        subprocess.run(["cpio", "-idm", "--quiet"], stdin=payload.stdout, cwd=root, check=True)
        if payload.wait() != 0:
            raise SystemExit("rpm2cpio failed.")
        errors += [f"Missing payload file: /{name}" for name in REQUIRED_FILES if not (root / name).is_file()]
        bundled = {path.name for path in root.rglob("*.so*")}
        linked: dict[str, str] = {}
        for path in root.rglob("*"):
            if path.is_file() and not path.is_symlink() and path.read_bytes()[:4] == b"\x7fELF":
                for library in needed(path):
                    linked.setdefault(library, "/" + str(path.relative_to(root)))
    for library, user in sorted(linked.items()):
        if library in bundled or BASE_LIBRARIES.match(library):
            continue
        if f"{library}()(64bit)" not in requires:
            errors.append(f"{user} links {library}, which the package does not require.")
    for error in errors:
        print(error, file=sys.stderr)
    if errors:
        return 1
    print(f"Verified {package.name}: {len(files)} files, {len(linked)} linked libraries declared or bundled.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
