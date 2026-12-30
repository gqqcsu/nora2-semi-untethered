#!/usr/bin/env python3
"""Offline guard for the authorized LoadNRO ordering."""

import sys
from pathlib import Path


def main() -> int:
    here = Path(__file__).resolve().parent
    candidate = here.parent / "lua" / "s2_kh_ro.lua"
    source_path = candidate if candidate.exists() else here / "s2_kh_ro.lua"
    source = source_path.read_text(encoding="utf-8")

    terminate = source.find("TerminateProcess failed")
    start = source.find("StartProcess failed")
    load = source.find("LoadNRO failed")
    shell = source.find("ctx.pm.shell")
    monitor = source.find("ctx.pm.monitor")

    checks = {
        "pm:shell present": shell >= 0,
        "pm:dmnt present": monitor >= 0,
        "TerminateProcess present": terminate >= 0,
        "StartProcess present": start >= 0,
        "LoadNRO present": load >= 0,
        "terminate before start": 0 <= terminate < start,
        "start before LoadNRO": 0 <= start < load,
    }

    failed = False
    for name, ok in checks.items():
        print(("OK   " if ok else "FAIL ") + name)
        failed = failed or not ok

    print("RO_TAKEOVER_ORDER " + ("FAIL" if failed else "PASS"))
    return 1 if failed else 0


if __name__ == "__main__":
    raise SystemExit(main())
