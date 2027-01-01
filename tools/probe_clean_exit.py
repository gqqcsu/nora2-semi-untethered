#!/usr/bin/env python3
"""Read-only precheck for v1.4.0 auto-close on the console.

Runs `clean_exit_precheck` (verifies the Nora 2 SDK ExitApplication and
ISelfController::Exit byte signatures plus the live selfController vtable
pointer) WITHOUT calling Exit — the game stays open.

Usage:
  python3 tools/probe_clean_exit.py 192.168.100.60
"""
import sys
import urllib.request

HOST = sys.argv[1] if len(sys.argv) > 1 else "192.168.100.60"
BASE = f"http://{HOST}:8080"

LUA = r'''
package.path = "save:/?.lua;save:/lib/?.lua;" .. (package.path or "")
local P = require("s2_prim")
local KH = require("s2_kaihen")
local rt = P.bind_n2h(_G.n2h)
local ok, a, b = KH.clean_exit_precheck(rt)
print(string.format("CLEAN_EXIT_PRECHECK ok=%s a=%s b=%s sdk=0x%x", tostring(ok), tostring(a), tostring(b), rt.SDK))
if ok then
    print("Expected: ok=true, a=selfController pointer, b=sdk+0xF1260")
end
return string.format("CLEAN_EXIT_PRECHECK_RESULT ok=%s", tostring(ok))
'''


def main() -> int:
    req = urllib.request.Request(BASE + "/eval", data=LUA.encode("utf-8"),
                                 headers={"Content-Type": "text/plain"}, method="POST")
    with urllib.request.urlopen(req, timeout=20) as resp:
        body = resp.read().decode("utf-8", "replace")
    print(body)
    return 0 if "ok=true" in body else 1


if __name__ == "__main__":
    raise SystemExit(main())
