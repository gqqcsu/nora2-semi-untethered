#!/usr/bin/env python3
"""Check the canonical kaiHEN SD layout before running Stage C."""

import argparse
import sys
from pathlib import Path


REQUIRED = (
    ("bootstrap", "kaihen/bin/bootstrap.bin"),
    ("ro", "kaihen/bin/ro/main"),
    ("hen", "kaihen/bin/hen/main"),
    ("game", "kaihen/bin/game/main"),
)

OPTIONAL = (
    ("hbmenu", "hbmenu.nro"),
    ("programs", "switch/ounceshell/ounceshell.nro"),
    ("lib", "kaihen/lib/libounce.so.1"),
    ("sysjson", "kaihen/system.json"),
)


def check_item(root: Path, name: str, relative: str) -> tuple[bool, str]:
    path = root / relative
    if not path.is_file():
        return False, f"MISSING {name}: {path}"
    if path.stat().st_size == 0:
        return False, f"EMPTY {name}: {path}"
    return True, f"OK {name}: {path} ({path.stat().st_size} bytes)"


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("root", type=Path, help="microSD root or extracted sdcard tree")
    parser.add_argument("--strict", action="store_true", help="also require optional files")
    args = parser.parse_args()

    root = args.root.expanduser().resolve()
    if not root.is_dir():
        print(f"NOT A DIRECTORY: {root}", file=sys.stderr)
        return 2

    failed = False
    for name, relative in REQUIRED:
        ok, message = check_item(root, name, relative)
        print(message)
        failed = failed or not ok

    for name, relative in OPTIONAL:
        ok, message = check_item(root, name, relative)
        print(message if ok else "OPTIONAL " + message)
        failed = failed or (args.strict and not ok)

    if failed:
        print("SD_MANIFEST FAIL")
        return 1
    print("SD_MANIFEST PASS")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
