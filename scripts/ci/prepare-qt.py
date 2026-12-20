#!/usr/bin/env python3
"""Download, verify and extract the pinned Qt SDK only, without a Debian sysroot.

The portable bundle and the RPM build natively on the CI host but bundle the same verified Qt
release as the Debian packages; this reuses the Debian preparation's pinned archive list.
"""

from __future__ import annotations

import argparse
import importlib.util
from pathlib import Path

REPOSITORY = Path(__file__).resolve().parents[2]


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path, help="Preparation directory; the SDK lands in DIRECTORY/qt/sdk")
    base = parser.parse_args().directory.resolve()
    if base in (Path("/"), Path.home()):
        raise SystemExit("Use a dedicated preparation directory.")
    specification = importlib.util.spec_from_file_location("prepare_debian", REPOSITORY / "scripts/prepare-debian.py")
    module = importlib.util.module_from_spec(specification)
    specification.loader.exec_module(module)
    module.prepare_qt(base, REPOSITORY)
    print(f"Qt SDK: {base}/qt/sdk")


if __name__ == "__main__":
    main()
