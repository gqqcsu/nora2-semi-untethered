#!/usr/bin/env python3
"""Check the canonical kaiHEN SD layout (supports kaiHEN 1.0.0) before running Stage C.

Usage:
  python3 tools/check_kaihen_sd.py <SD_ROOT_OR_EXTRACTED_DIR> [--strict] [--kaihen-version 1.0.0]
  python3 tools/check_kaihen_sd.py --stage-kaihen <EXTRACTED_KAIHEN_ZIP_DIR> <SD_TARGET_DIR>

Note on official kaiHEN 1.0.0 (kaihen_1_0_0.zip):
  bootstrap.bin ships at the ZIP ROOT only, while sdcard/ does not contain it.
  Loaders (Civ-Autoloader v1.7.8 / this port) read it from the SD card at
  /kaihen/bin/bootstrap.bin (canonical) or /kaihen/bootstrap.bin (legacy).
  --stage-kaihen copies sdcard/* into the target SD directory and places
  bootstrap.bin into kaihen/bin/bootstrap.bin for you.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import shutil
import sys
from pathlib import Path


REQUIRED = (
    ("ro", "kaihen/bin/ro/main"),
    ("hen", "kaihen/bin/hen/main"),
    ("game", "kaihen/bin/game/main"),
)

BOOTSTRAP_PATHS = (
    "kaihen/bin/bootstrap.bin",
    "kaihen/bootstrap.bin",
)

OPTIONAL = (
    ("hbmenu", "hbmenu.nro"),
    ("programs", "switch/ounceshell/ounceshell.nro"),
    ("lib", "kaihen/lib/libounce.so.1"),
    ("sysjson", "kaihen/system.json"),
    ("attach", "kaihen/bin/attach/subsdk"),
    ("creport", "kaihen/bin/creport/rtld"),
    ("hpak", "switch/hpak.nro"),
)

# Verified sizes and SHA-256 from official release kaihen_1_0_0.zip
# (zip SHA-256 2b4d5c658fa0eff3858076c1e8fc7012b65b37c5ca6e5a94824433876a552e43).
KAIHEN_100_FILES = {
    "bootstrap": (
        35016,
        "0b86a69235838b7b0372ab51e4e2260cac9d2147a777d76fd07141aae2c64911",
    ),
    "kaihen/bin/ro/main": (
        44297,
        "1088d22dfe619dd905a67a1d22fee093893f5015fe24eb7fee5707d2721946c4",
    ),
    "kaihen/bin/hen/main": (
        284448,
        "a9c203b54259523eed59c721f32f7fb3edcb35d3103917a56dc44b88e076f3b6",
    ),
    "kaihen/bin/game/main": (
        71915,
        "b988d45167ac52e1fa777fe71fcde1a21c92d29512f0540c1f7402a3462e161e",
    ),
    "kaihen/bin/attach/subsdk": (
        1247,
        "8df150fcb446d41dee8a56f036ae0854232a373dddc2297c68db44c6de6aab24",
    ),
    "kaihen/bin/creport/rtld": (
        31270,
        "0083a29ec0fb38a098ab63bcff5bf7908bf947746e7bcad3da916fb1eb91013d",
    ),
}


def sha256_of(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as fh:
        for chunk in iter(lambda: fh.read(0x100000), b""):
            h.update(chunk)
    return h.hexdigest()


def resolve_bootstrap(root: Path) -> Path | None:
    for rel in BOOTSTRAP_PATHS:
        p = root / rel
        if p.is_file():
            return p
    # Extracted official 1.0.0 zip root
    root_boot = root / "bootstrap.bin"
    if root_boot.is_file() and (root / "sdcard").is_dir():
        return root_boot
    return None


def sdcard_root(root: Path) -> Path:
    # When pointing at an extracted release zip (has sdcard/kaihen), check sdcard/.
    if (root / "sdcard" / "kaihen").is_dir() and not (root / "kaihen").is_dir():
        return root / "sdcard"
    return root


def stage_kaihen(source: Path, dest: Path) -> int:
    source = source.expanduser().resolve()
    dest = dest.expanduser().resolve()
    src_sd = sdcard_root(source)
    boot = resolve_bootstrap(source)
    if boot is None:
        print("STAGE FAIL: bootstrap.bin not found in source", file=sys.stderr)
        return 1
    for required_rel in [rel for _, rel in REQUIRED]:
        if not (src_sd / required_rel).is_file():
            print(f"STAGE FAIL: missing {src_sd / required_rel}", file=sys.stderr)
            return 1
    dest.mkdir(parents=True, exist_ok=True)
    shutil.copytree(src_sd, dest, dirs_exist_ok=True)
    dst_boot = dest / "kaihen/bin/bootstrap.bin"
    dst_boot.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(boot, dst_boot)
    print(f"Staged {src_sd} -> {dest} and bootstrap.bin -> {dst_boot}")
    return 0


def check_item(root: Path, name: str, relative: str, expected: tuple[int, str] | None = None) -> tuple[bool, str]:
    path = root / relative
    if not path.is_file():
        return False, f"MISSING {name}: {path}"
    size = path.stat().st_size
    if size == 0:
        return False, f"EMPTY {name}: {path}"
    if expected is not None:
        exp_size, exp_sha = expected
        if size != exp_size:
            return False, f"SIZE MISMATCH {name}: {path} got={size} expected={exp_size}"
        got_sha = sha256_of(path)
        if got_sha != exp_sha:
            return False, f"SHA256 MISMATCH {name}: {path} got={got_sha}"
    return True, f"OK {name}: {path} ({size} bytes)"


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("root", type=Path, nargs="?", help="microSD root or extracted sdcard/release tree")
    parser.add_argument("--strict", action="store_true", help="also require optional files")
    parser.add_argument("--kaihen-version", default=None, choices=("1.0.0",), help="verify exact 1.0.0 hashes")
    parser.add_argument("--stage-kaihen", nargs=2, metavar=("SRC", "DST"), help="copy kaiHEN package into SD layout")
    args = parser.parse_args()

    if args.stage_kaihen:
        return stage_kaihen(Path(args.stage_kaihen[0]), Path(args.stage_kaihen[1]))

    if args.root is None:
        parser.error("root is required unless --stage-kaihen is given")

    raw_root = args.root.expanduser().resolve()
    if not raw_root.is_dir():
        print(f"NOT A DIRECTORY: {raw_root}", file=sys.stderr)
        return 2
    root = sdcard_root(raw_root)
    if root != raw_root:
        print(f"Using sdcard/ subfolder: {root}")

    failed = False
    exp = KAIHEN_100_FILES if args.kaihen_version == "1.0.0" else {}

    boot = resolve_bootstrap(raw_root)
    if boot is None:
        print("MISSING bootstrap: expected kaihen/bin/bootstrap.bin (canonical), kaihen/bootstrap.bin, or zip root bootstrap.bin")
        failed = True
    else:
        b_exp = exp.get("bootstrap")
        if b_exp and (boot.stat().st_size != b_exp[0] or sha256_of(boot) != b_exp[1]):
            print(f"FAIL bootstrap (wrong content/version for 1.0.0): {boot}")
            failed = True
        else:
            print(f"OK bootstrap: {boot} ({boot.stat().st_size} bytes)")
        if boot == raw_root / "bootstrap.bin":
            print(f"NOTE: bootstrap.bin is at zip root; on the SD card place it at {root / 'kaihen/bin/bootstrap.bin'}")
            if not (root / "kaihen/bin/bootstrap.bin").is_file() and not (root / "kaihen/bootstrap.bin").is_file():
                print("      (will NOT be on the card until moved/copied there)")
                failed = True

    for name, relative in REQUIRED:
        ok, message = check_item(root, name, relative, exp.get(relative))
        print(message)
        failed = failed or not ok

    for name, relative in OPTIONAL:
        ok, message = check_item(root, name, relative, exp.get(relative))
        print(message if ok else "OPTIONAL " + message)
        failed = failed or (args.strict and not ok)

    sysjson = root / "kaihen/system.json"
    if sysjson.is_file():
        try:
            version = json.loads(sysjson.read_text(encoding="utf-8")).get("version", "unknown")
            print(f"system.json version: {version}")
            if args.kaihen_version == "1.0.0" and version != "1.0.0":
                print(f"FAIL system.json version expected 1.0.0, got {version}")
                failed = True
        except Exception as exc:
            print(f"FAIL invalid kaihen/system.json: {exc}")
            failed = True

    if failed:
        print("SD_MANIFEST FAIL")
        return 1
    print("SD_MANIFEST PASS")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
