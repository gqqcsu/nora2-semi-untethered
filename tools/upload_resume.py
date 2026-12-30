#!/usr/bin/env python3
"""Resumable uploader for the Artemis (nora2hax) HTTP server.

The console's HTTP server only lives while the engine keeps calling
onEnterFrame, which in practice is a few seconds per button press.  So this
tool uploads in small chunks and records progress locally; rerun it after
each fresh "press Y" and it continues where it stopped.

Protocol used (only the four upstream endpoints):
  GET  /status                      -> health check
  PUT  /save?path=<name>            -> create/truncate, write first chunk, commit
  POST /eval                        -> arbitrary Lua; used to append

Usage (run from the repository root; the Lua files live in ./lua):
  python3 tools/upload_resume.py <SWITCH_IP>
  python3 tools/upload_resume.py <SWITCH_IP> --chunk 16384
  python3 tools/upload_resume.py <SWITCH_IP> --reset
  python3 tools/upload_resume.py <SWITCH_IP> --files exploita.lua s2_prim.lua
  python3 tools/upload_resume.py --check            # verify source/wire caps locally

NOTE: this tool uploads in chunks and records progress locally. The legacy
28,672-byte cap below is the Seedsow/mac2jb single-shot compatibility check;
Nora 2's http.lua uses REQ_CAP=0x40000 and BODY_CAP=REQ_CAP-0x1000 (258,048
bytes), and chunking is still used because the HTTP window is short.
"""

import argparse
import base64
import hashlib
import json
import os
import re
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
STATE = os.path.join(HERE, ".upload_state.json")
# Lua payload sources live in ../lua (repository layout) or next to this script.
_CANDIDATE_LUA = os.path.join(os.path.dirname(HERE), "lua")
SRC_DIR = os.environ.get("NORA2_LUA_DIR") or (
    _CANDIDATE_LUA if os.path.isdir(_CANDIDATE_LUA) else HERE)

# Default module set. exploita.lua must go last: it is the entry point that
# starts the chain, so uploading it early would leave a half-installed chain.
DEFAULT_FILES = [
    "s2_prim.lua",
    "s2_fs.lua",
    "s2_fshlp.lua",
    "s2_rt.lua",
    "s2_aim.lua",
    "s2_det.lua",
    "s2_race.lua",
    "s2_wave.lua",
    "s2_scan.lua",
    "s2_promote.lua",
    "s2_kaihen.lua",
    "s2_kh_ro.lua",
    "s2_main.lua",
    "exploita.lua",
]

PROTECTED = {
    "core.lua", "inject.iet", "inject.lua", "http.lua",
    "proggy.ttf", "save9999.dat", "saveg.dat", "system.dat",
}

# Legacy Seedsow semi-untethered single-shot caps (tools/upload-semi-untethered.cjs).
UPLOAD_CAP = 32000  # source bytes, after CRLF->LF normalization
WIRE_CAP = 28600    # < 0x7000 (28,672) mac2jb http.lua single-shot PUT BODY_CAP

# Optional Seedsow-style compatibility alias slots. Not enabled by default.
# Each entry is (source_local_file, save_destination_name).
COMPAT_SLOTS = [
    ("exploita.lua", "exploita.lua"),
    ("exploita.lua", "exploit1.lua"),
    ("exploita.lua", "ax_exploita2.lua"),
    ("inject2.lua", "ax_inject2.lua"),
]


def sha256(data):
    return hashlib.sha256(data).hexdigest()


def prepare_wire_bytes(raw_text):
    """Normalize a Lua source file for the single-shot wire cap.

    Mirrors seedsow upload-semi-untethered.cjs prepareWireBytes:
    1. CRLF -> LF.
    2. If still over the wire cap, strip full lines that are Lua comments.
    3. If still over, strip leading whitespace from every line.
    4. Raise if still over.
    Returns the bytes that would be sent on the wire.
    """
    text = raw_text.replace("\r\n", "\n")
    raw = text.encode("utf-8")
    if len(raw) <= WIRE_CAP:
        return raw
    text = "\n".join("" if re.match(r"^\s*--", line) else line for line in text.split("\n"))
    if len(text.encode("utf-8")) > WIRE_CAP:
        text = "\n".join(line.lstrip() for line in text.split("\n"))
    out = text.encode("utf-8")
    if len(out) > WIRE_CAP:
        raise ValueError("wire size %d exceeds cap %d" % (len(out), WIRE_CAP))
    return out


def check_files(names):
    """Print per-file source/wire caps and return 0 if every file is present.

    This uploader transfers in chunks. The 32,000/28,600 numbers are the legacy
    Seedsow single-shot compatibility report; Nora 2's http.lua BODY_CAP is
    258,048 bytes, and chunking is still required because its HTTP window is
    short. `--check` never hard-fails on oversized files and returns 1 only
    when a named local file is missing.
    """
    ok = True
    checked = 0
    for name in names:
        if name in PROTECTED:
            continue
        path = os.path.join(SRC_DIR, name)
        if not os.path.exists(path):
            print("[missing] %-16s file not found" % name)
            ok = False
            continue
        with open(path, "r", encoding="utf-8") as fh:
            raw = fh.read()
        checked += 1
        source_bytes = len(raw.replace("\r\n", "\n").encode("utf-8"))
        source_ok = 1 <= source_bytes <= UPLOAD_CAP
        try:
            wire_bytes = len(prepare_wire_bytes(raw))
            wire_ok = wire_bytes <= WIRE_CAP
        except ValueError as exc:
            wire_bytes = -1
            wire_ok = False
        if source_ok and wire_ok:
            print("OK    %-16s %6d src / %6d wire bytes  (single-shot compatible)"
                  % (name, source_bytes, wire_bytes))
        else:
            reasons = []
            if wire_ok is False:
                reasons.append("wire OVER cap (single-shot only)")
            if not source_ok:
                reasons.append("source OVER cap (single-shot only)")
            print("NOTE  %-16s %6d src / %6d wire bytes  (%s; uploads OK via chunks)"
                  % (name, source_bytes, wire_bytes, "; ".join(reasons)))
    if checked == 0:
        print("[!] no files to check")
        return 1
    if ok:
        print("[+] %d files present; see per-file single-shot compatibility above"
              % checked)
    return 0 if ok else 1


def load_state():
    if os.path.exists(STATE):
        try:
            with open(STATE, "r", encoding="utf-8") as fh:
                return json.load(fh)
        except (OSError, ValueError):
            pass
    return {"files": {}}


def save_state(state):
    tmp = STATE + ".tmp"
    with open(tmp, "w", encoding="utf-8") as fh:
        json.dump(state, fh, indent=2)
    os.replace(tmp, STATE)


def request(base, path, data=None, method=None, timeout=3.0):
    url = base + path
    req = urllib.request.Request(url, data=data, method=method)
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        return resp.status, resp.read()


def health(base, timeout=3.0):
    try:
        code, body = request(base, "/", timeout=timeout)
        return code == 200 and b"n2h HTTP server" in body, body
    except (urllib.error.URLError, OSError) as exc:
        return False, str(exc).encode()


def put_save(base, name, blob, timeout=8.0):
    """Create/truncate the file and write the first chunk."""
    q = urllib.parse.quote(name, safe="")
    code, body = request(base, "/save?path=" + q, data=blob, method="PUT", timeout=timeout)
    # The upstream server answers 200 with "N bytes to save:/name". Some
    # builds answer 200 with a shorter body; HTTP 200 is the contract we need.
    return code == 200, body


def remote_delete(base, name, timeout=8.0):
    q = urllib.parse.quote(name, safe="")
    try:
        code, body = request(base, "/delete?path=" + q, method="DELETE", timeout=timeout)
        return code == 200, body
    except (urllib.error.URLError, OSError) as exc:
        return False, str(exc).encode()


def eval_lua(base, src, timeout=8.0):
    code, body = request(base, "/eval", data=src.encode(), method="POST", timeout=timeout)
    if code != 200:
        return False, body
    return b"status: ok" in body, body


def build_compile_gate_lua(remote_name, live_name):
    src_path = "save:/" + remote_name
    dst_path = "save:/" + live_name
    return (
        "local src_p=%s\n"
        "local dst_p=%s\n"
        "local fi=assert(io.open(src_p,'rb'))\n"
        "local s=fi:read('*a'); fi:close()\n"
        "local f,err=(loadstring or load)(s,'@'..src_p)\n"
        "if not f then print('SYNTAX_ERR '..tostring(err)); return end\n"
        "print('SYNTAX_OK')\n"
        "local renamed,rerr=os.rename(src_p,dst_p)\n"
        "if renamed then print('INSTALLED_RENAME') else\n"
        "  local fo,ferr=io.open(dst_p,'wb')\n"
        "  if not fo then print('INSTALL_ERR '..tostring(ferr)); return end\n"
        "  fo:write(s); fo:close()\n"
        "  print('INSTALLED_COPY')\n"
        "end\n"
        "local vf=assert(io.open(dst_p,'rb'))\n"
        "local vd=vf:read('*a'); vf:close()\n"
        "if vd~=s then print('INSTALL_VERIFY_FAIL'); return end\n"
        "print('INSTALL_VERIFY_OK')\n"
    ) % (json.dumps(src_path), json.dumps(dst_path))


def finalize_compile_gate(base, remote_name, live_name):
    src = build_compile_gate_lua(remote_name, live_name)
    ok, body = eval_lua(base, src)
    installed = (
        ok
        and b"SYNTAX_OK" in body
        and b"INSTALL_VERIFY_OK" in body
    )
    remote_delete(base, remote_name)
    return installed, body


def build_commit_save_lua(mount_name="save"):
    """Lua that calls nn::fs::CommitSaveData(mount) through the same deep-call
    path http.lua's PUT /save uses (core.lua offsets_sdk.fs_commit_save_data).

    The compile-gate install path appends chunks with plain io.open/append and
    os.rename, which do not commit the save data set; without an explicit
    commit a power cycle could roll the installed files back (observed
    2026-12-15 22:45-22:46).  This mirrors the upstream uploader's commit step
    (a NUL-terminated "save\\0" TString, like its `local s = "save\\0"`).
    """
    if not re.match(r"^[A-Za-z0-9_]+$", mount_name):
        raise ValueError("bad mount name")
    lua_name = '"%s\\0"' % mount_name
    return (
        "local N = _G.n2h\n"
        "if type(N) ~= 'table' or not N.call_deep or not N.sdk then\n"
        "  print('COMMIT unavailable'); return\n"
        "end\n"
        "local ok, err = pcall(function()\n"
        "  local name = " + lua_name + "\n"
        "  local p = N.str_addr(name) + 0x18\n"
        "  local r = N.call_deep(N.sdk('fs_commit_save_data'), p, 0, 0, 0, 0)\n"
        "  local v = 0\n"
        "  if type(r) == 'number' then v = r end\n"
        "  print(string.format('COMMIT rc=0x%x', v))\n"
        "end)\n"
        "if not ok then print('COMMIT error ' .. tostring(err)) end\n"
    )


def commit_save_data(base, timeout=15.0):
    """Ask fsp-srv to commit the save data set.  Returns (ok, body)."""
    try:
        ok, body = eval_lua(base, build_commit_save_lua(), timeout)
    except (urllib.error.URLError, OSError) as exc:
        return False, str(exc).encode()
    return (ok and b"COMMIT rc=0x0" in body), body


def upload_file(base, state, local_path, state_name, live_name, blob, digest,
                chunk, retries, compile_gate, force=False):
    """Upload one blob resumably, optionally behind the on-console compile gate."""
    entry = state["files"].get(state_name, {})
    if not force and entry.get("sha256") == digest and entry.get("done"):
        print("[done] %-18s %6d bytes" % (live_name, len(blob)))
        return 0, "done"

    target_name = ("tmp_" + live_name) if compile_gate else live_name
    if (not force and entry.get("sha256") == digest and
            entry.get("upload_target") == target_name):
        offset = entry.get("offset", 0)
    else:
        offset = 0
    print("[..] %-18s %6d bytes, resume at %d -> %s"
          % (live_name, len(blob), offset, target_name))

    if offset == 0:
        first = blob[:chunk]
        sent = False
        resp = b""
        for _ in range(retries + 1):
            try:
                sent, resp = put_save(base, target_name, first)
                break
            except (urllib.error.URLError, OSError) as exc:
                resp = str(exc).encode()
                sent = False
        if not sent:
            print("    PUT failed: %s" % resp.decode("utf-8", "replace")[:120])
            print("    press Y and rerun")
            save_state(state)
            return 3, "put-failed"
        offset = len(first)
        state["files"][state_name] = {
            "sha256": digest,
            "offset": offset,
            "done": False,
            "upload_target": target_name,
        }
        save_state(state)

    while offset < len(blob):
        part = blob[offset:offset + chunk]
        src = append_lua(target_name, base64.b64encode(part).decode())
        appended = False
        resp = b""
        for _ in range(retries + 1):
            try:
                appended, resp = eval_lua(base, src)
                break
            except (urllib.error.URLError, OSError) as exc:
                resp = str(exc).encode()
                appended = False
        if not appended:
            print("    append failed at %d: %s"
                  % (offset, resp.decode("utf-8", "replace")[:120]))
            print("    press Y and rerun")
            save_state(state)
            return 4, "append-failed"
        offset += len(part)
        state["files"][state_name] = {
            "sha256": digest,
            "offset": offset,
            "done": False,
            "upload_target": target_name,
        }
        save_state(state)

    if compile_gate:
        installed, resp = finalize_compile_gate(base, target_name, live_name)
        if not installed:
            print("    compile gate failed for %s: %s"
                  % (live_name, resp.decode("utf-8", "replace")[:200]))
            print("    live file left untouched; press Y and rerun after fixing the Lua")
            state["files"].pop(state_name, None)
            save_state(state)
            return 5, "compile-failed"

    state["files"][state_name] = {
        "sha256": digest,
        "offset": len(blob),
        "done": True,
        "upload_target": live_name,
    }
    save_state(state)
    print("[ok] %-18s %6d bytes" % (live_name, len(blob)))
    return 0, "ok"


def append_lua(name, b64chunk):
    """Lua that appends base64-decoded bytes to save:/<name>."""
    return (
        'local B="ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"\n'
        'local s="%s"\n'
        'local o={}\n'
        'local i=1\n'
        'while i<=#s do\n'
        '  local c1=B:find(s:sub(i,i),1,true)-1\n'
        '  local c2=B:find(s:sub(i+1,i+1),1,true)-1\n'
        '  local c3=B:find(s:sub(i+2,i+2),1,true)\n'
        '  local c4=B:find(s:sub(i+3,i+3),1,true)\n'
        '  c3=(c3 and c3-1) or 0\n'
        '  c4=(c4 and c4-1) or 0\n'
        '  local n=c1*262144+c2*4096+c3*64+c4\n'
        '  o[#o+1]=string.char(math.floor(n/65536)%%256)\n'
        '  if s:sub(i+2,i+2)~="=" then o[#o+1]=string.char(math.floor(n/256)%%256) end\n'
        '  if s:sub(i+3,i+3)~="=" then o[#o+1]=string.char(n%%256) end\n'
        '  i=i+4\n'
        'end\n'
        'local f=assert(io.open("save:/%s","ab"))\n'
        'f:write(table.concat(o))\n'
        'f:close()\n'
        'print("appended")\n'
    ) % (b64chunk, name)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("host", nargs="?", help="console IP, e.g. 192.168.1.50")
    ap.add_argument("--port", default="8080")
    ap.add_argument("--chunk", type=int, default=16384, help="bytes per request (default 16384)")
    ap.add_argument("--reset", action="store_true", help="forget recorded progress")
    ap.add_argument("--force", action="store_true",
                    help="ignore recorded hashes and upload the selected files again")
    ap.add_argument("--files", nargs="*", default=None)
    ap.add_argument("--retries", type=int, default=1)
    ap.add_argument("--check", action="store_true",
                    help="verify source/wire caps locally and exit (no upload)")
    gate = ap.add_mutually_exclusive_group()
    gate.add_argument("--compile-gate", dest="compile_gate", action="store_true",
                      default=True,
                      help="compile each Lua file on-console before replacing live file (default)")
    gate.add_argument("--no-compile-gate", dest="compile_gate", action="store_false",
                      help="upload directly to live save:/ names (legacy unsafe mode)")
    ap.add_argument("--compat-slots", action="store_true",
                    help="also write Seedsow-style alias slots (off by default)")
    ap.add_argument("--no-commit", action="store_true",
                    help="skip the final nn::fs::CommitSaveData(save) call")
    args = ap.parse_args()

    files = args.files or DEFAULT_FILES

    if args.check:
        return check_files(files)

    if not args.host:
        ap.error("host is required unless --check is used")

    base = "http://%s:%s" % (args.host, args.port)

    state = {"files": {}} if args.reset else load_state()

    ok, body = health(base)
    if not ok:
        print("[!] server not reachable: %s" % body.decode("utf-8", "replace")[:120])
        print("    press Y in the launcher, then rerun this command")
        return 2
    print("[+] server up")

    total_bytes = 0
    done_files = 0
    compat_done = 0

    for name in files:
        if name in PROTECTED:
            print("[skip] %s is protected" % name)
            continue
        path = os.path.join(SRC_DIR, name)
        if not os.path.exists(path):
            print("[skip] %s missing locally" % name)
            continue
        with open(path, "rb") as fh:
            blob = fh.read()
        digest = sha256(blob)
        rc, _ = upload_file(
            base, state, path, name, name, blob, digest,
            args.chunk, args.retries, args.compile_gate, args.force)
        if rc != 0:
            return rc
        done_files += 1
        total_bytes += len(blob)

    if args.compat_slots:
        for src_name, dst_name in COMPAT_SLOTS:
            src_path = os.path.join(SRC_DIR, src_name)
            if not os.path.exists(src_path) or src_name in PROTECTED:
                print("[skip] compat slot %s <- %s missing" % (dst_name, src_name))
                continue
            with open(src_path, "rb") as fh:
                blob = fh.read()
            digest = sha256(blob)
            rc, _ = upload_file(
                base, state, src_path, dst_name, dst_name, blob, digest,
                args.chunk, args.retries, args.compile_gate, args.force)
            if rc != 0:
                return rc
            compat_done += 1
            total_bytes += len(blob)

    compat_text = (" + %d compat slots" % compat_done) if args.compat_slots else ""
    print("\n[+] %d/%d files%s, %d bytes"
          % (done_files, len(files), compat_text, total_bytes))
    if done_files > 0 and not args.no_commit:
        # Persist what was installed (the compile-gate rename/append path does
        # not commit the save data set by itself).
        committed, cbody = commit_save_data(base)
        text = cbody.decode("utf-8", "replace").strip().replace("\n", " ")[:120]
        if committed:
            print("[+] commit save data: %s" % text)
        else:
            print("[!] commit save data failed: %s" % text)
    if done_files == len([f for f in files if f not in PROTECTED]):
        print("[+] all files uploaded; restart the game and press A")
    else:
        print("[i] press Y again and rerun to continue")
    return 0


if __name__ == "__main__":
    sys.exit(main())
