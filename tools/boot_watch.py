#!/usr/bin/env python3
"""Watch the Nora 2 HTTP server across boots and run one staged test case per boot.

Usage:
  python3 boot_watch.py 192.168.1.50 --case alias_two --boots 5

The user only needs to restart the game and press Y for each boot.  The script
polls until the HTTP server appears, runs the staged Lua requests, records the
result in test_log.md, and waits for the next boot.
"""

import argparse
import datetime
import json
import os
import socket
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
LOG_TEST = os.path.join(HERE, "log_test.py")
RAW_LOG_DIR = os.path.join(HERE, "raw_logs")
STAGE_C_PREFLIGHT_TIMEOUT = 240.0
STAGE_C_FULL_TIMEOUT = 600.0
# Budget after a client-side /eval timeout: try to read _G.S2_LAST_LOG before
# declaring the boot lost.  The HTTP handler may still answer once the long
# request unwinds; if it is truly single-threaded/busy this just times out.
RECOVER_LOG_TIMEOUT = 15.0
# With --trace on: a traced stage_c_full / stage_c_resume /eval is abandoned
# when no trace byte arrives for this long (the console froze or hung).  The
# longest normal silent gaps in Stage B/C are ~30 s (25 s poll window with no
# diag line only when done<13; normally diag lines arrive every ~1 s) and
# ~8 s (retire wait); 45 s leaves headroom.
TRACE_STALL_TIMEOUT = 45.0

PACKAGE_HEAD = (
    'package.path = "save:/?.lua;save:/lib/?.lua;./?.lua;" .. (package.path or "")\n'
)

# Network trace (2026-12-19): a user-confirmed test showed the Artemis screen
# only refreshes AFTER a synchronous /eval returns (20 lines logged 1 s apart
# appeared together at the end), so on-screen breadcrumbs cannot localize a
# mid-run freeze.  Instead, every N.log line (buf_log's liveLog, the [EW:*]
# diag lines, KH: lines) is streamed as an "@T <line>\n" frame directly over
# the client's own /eval TCP connection with socket_send (non-blocking).  The
# Python client (eval_lua_traced) reads those frames in real time before the
# HTTP response and appends them to a *-trace.txt file, so the last received
# line is the last completed step even if the console freezes.
# The hook is installed right after the ALREADY_RUN guard, before the first
# boot_bc(), and is reused (not re-wrapped) if a template runs again on the
# same process (stage_c_resume).
NET_TRACE_HOOK_LUA = r'''
-- Network trace: stream each log line over the live /eval connection.
local s2_trace = (function()
  if type(_G.__S2_TRACE_SEND) == "function" then
    pcall(_G.__S2_TRACE_SEND, "TRACE online (reused)")
    return {send = _G.__S2_TRACE_SEND}
  end
  local N = _G.n2h
  if type(N) ~= "table" or type(N.call_deep) ~= "function" or type(N.sdk) ~= "function" then return nil end
  if type(debug) ~= "table" or type(debug.getupvalue) ~= "function" then return nil end
  local fn = _G.n2h_http_frame
  if type(fn) ~= "function" then return nil end
  local st
  for i = 1, 16 do
    local name, val = debug.getupvalue(fn, i)
    if not name then break end
    if name == "st" and type(val) == "table" then st = val break end
  end
  if not st then return nil end
  local ok_s, send_fn = pcall(N.sdk, "socket_send")
  if not ok_s or type(send_fn) ~= "number" then return nil end
  local count, cap = 0, 4000
  local function send(line)
    if count >= cap then return end
    local fd = st.cfd
    if type(fd) ~= "number" or fd < 0 then return end
    count = count + 1
    pcall(function()
      local s = "@T " .. tostring(line) .. "\n"
      local a = N.str_addr(s)
      if a then N.call_deep(send_fn, fd, a + 0x18, #s, 0, 0) end
    end)
  end
  local orig = N.log
  if type(orig) == "function" then
    N.log = function(...)
      local n = select("#", ...)
      if n == 1 then
        local a = ...
        send(tostring(a))
      else
        local parts = {}
        for k = 1, n do parts[k] = tostring((select(k, ...))) end
        send(table.concat(parts, " "))
      end
      return orig(...)
    end
  end
  _G.__S2_TRACE_SEND = send
  send("TRACE online fd=" .. tostring(st.cfd) .. " phase=" .. tostring(st.phase))
  return {send = send}
end)()
'''

CLEAN_SETUP_LUA = PACKAGE_HEAD + r'''
if _G.N2_SETUP ~= nil then print("CASE_RESULT ALREADY_SETUP"); return end
local P = require("s2_prim")
local rt = P.bind_n2h(_G.n2h)
local FS = require("s2_fs")
local fs = FS.bind_fs(rt)
local D = require("fsdirect")
local mount = D.find_mount(nil, nil, "save")
if not mount then print("CASE_RESULT NO_SAVE_MOUNT"); return end
local ab = rt.safe_read(mount.accessor, 0x30)
local impl = ab and P.u64(ab, 0x28) or 0
local ib = impl ~= 0 and rt.safe_read(impl, 0x10) or nil
local inner = ib and P.u64(ib, 0x08) or 0
local nb = inner ~= 0 and rt.safe_read(inner, 0x20) or nil
local mgr = nb and P.u64(nb, 0x10) or 0
local obj = nb and P.u32(nb, 0x18) or 0
local mb = mgr ~= 0 and rt.safe_read(mgr, 0x50) or nil
local head = mb and P.u64(mb, 0x40) or 0
local hb = head ~= 0 and rt.safe_read(head, 4) or nil
local borrowed = hb and P.u32(hb, 0) or 0
if borrowed == 0 or obj == 0 then print("CASE_RESULT NO_SAVE_DOMAIN"); return end
local saved = fs.clone_object(borrowed, obj)
if saved == 0 then print("CASE_RESULT CLONE_FAIL"); return end
local hole = fs.ipc_get_entry_type(saved, "/hole")
if hole.result == 0 then
  local res = fs.remove_scratch_tree(saved, "/hole")
  print("CLEANED hole remove=" .. tostring(res.remove) .. " commit=" .. tostring(res.commit))
end
rt.close_handle(saved)
require("s2_wave")
local RACE = require("s2_race")
_G.S2_QUIET_THREAD_LOG = true
_G.S2_EW_DIAG = true
_G.S2_SKIP_ALIAS_HEALTH = true
local config = RACE.create_config(1)
print("CFG HOLE=" .. tostring(config.HOLE_READ_SIZE) .. " GUARD=" .. tostring(config.guardDelays[1]) .. "," .. tostring(config.guardDelays[2]))
local setup = RACE.setup_attempt(rt, fs, config, function(m) print("SETUP " .. tostring(m)) end)
print("SETUP_OK " .. tostring(setup.ok) .. " reason=" .. tostring(setup.failureReason))
if not setup.ok then print("CASE_RESULT SETUP_FAIL"); return end
local dirty_buf = rt.alloc_page(config.DIRTY_FILE_SIZE + 0x2000, false)
rt.memset(dirty_buf, 0x66, config.DIRTY_FILE_SIZE)
local dirty_pkt = rt.alloc_page(0x2000, false)
local read_buf = rt.alloc_page(config.WAVE_READ_SIZE + 0x2000, false)
setup.reqStrs[2] = P.apply_context(P.packet(0, P.u64s(0) .. P.u64s(config.HOLE_READ_SIZE), { b = {{ addr = read_buf, size = config.HOLE_READ_SIZE, mode = 1 }} }), 9)
local state = { pinHandle = setup.handles.pinHandle or 0, pinFirstWaveQualified = false, workerStateSafe = true, canaryQualified = false }
_G.N2_SETUP = setup; _G.N2_CFG = config; _G.N2_RT = rt; _G.N2_FS = fs; _G.N2_RACE = RACE; _G.N2_P = P; _G.N2_CTRL_STATE = state
_G.N2_DIRTY_BUF = dirty_buf; _G.N2_DIRTY_PKT = dirty_pkt; _G.N2_READ_BUF = read_buf
print("CASE_RESULT SETUP_OK pinSession=" .. tostring(setup.handles.pinSession)
  .. " pinSplit=" .. tostring(setup.handles.pinSessionIndependent))
'''

STAGE_B_SYNC_LUA = PACKAGE_HEAD + r'''
if _G.N2_SETUP ~= nil or _G.S2_LAST_LOG ~= nil then
  print("CASE_RESULT ALREADY_RUN")
  return
end
@@TRACE_HOOK@@
local boot_bc_n = 0
local function boot_bc(tag)
  boot_bc_n = boot_bc_n + 1
  print("BOOT: " .. tostring(tag))
  if boot_bc_n == 1 and _G.n2h_clear then pcall(_G.n2h_clear) end
  if _G.n2h and _G.n2h.log then pcall(_G.n2h.log, "BOOT: " .. tostring(tag)) end
end
_G.S2_AUTORUN_MAIN = false
_G.S2_HOLE_READ_SIZE = 0xC0000
_G.S2_USE_PIN_SESSION = true
_G.S2_VERIFY_THREAD_UNMAP = true
_G.S2_SKIP_ALIAS_HEALTH = true
_G.S2_QUIET_THREAD_LOG = true
local function print_saved_logs(res)
  local logs = (type(res) == "table" and res.logs) or _G.S2_LAST_LOG or {}
  for i = 1, #logs do print(tostring(logs[i])) end
end
boot_bc("stage_b start")
boot_bc("require s2_prim"); require("s2_prim")
boot_bc("require s2_fs"); require("s2_fs")
boot_bc("require s2_race"); require("s2_race")
boot_bc("require s2_promote"); require("s2_promote")
boot_bc("require s2_main")
local M = require("s2_main")
boot_bc("s2_main loaded; M.run begin")
local ok, res = pcall(M.run, {maxAttempts = 1, skipKaihen = true, sdLog = false})
print_saved_logs(res)
if not ok then
  print("CASE_RESULT STAGE_B ok=false error=" .. tostring(res))
  return
end
print(string.format("CASE_RESULT STAGE_B ok=%s promoted=%s exhausted=%s unsafe=%s reason=%s",
  tostring(res and res.ok), tostring(res and res.promoted),
  tostring(res and res.exhausted), tostring(res and res.unsafeToRetry),
  tostring(res and res.failureReason)))
'''

STAGE_C_PREFLIGHT_LUA = PACKAGE_HEAD + r'''
if _G.N2_SETUP ~= nil or _G.S2_LAST_LOG ~= nil or
   _G.fsKaihen ~= nil or _G.__KH ~= nil then
  print("CASE_RESULT ALREADY_RUN")
  return
end
@@TRACE_HOOK@@
local boot_bc_n = 0
local function boot_bc(tag)
  boot_bc_n = boot_bc_n + 1
  print("BOOT: " .. tostring(tag))
  if boot_bc_n == 1 and _G.n2h_clear then pcall(_G.n2h_clear) end
  if _G.n2h and _G.n2h.log then pcall(_G.n2h.log, "BOOT: " .. tostring(tag)) end
end
_G.S2_AUTORUN_MAIN = false
_G.S2_HOLE_READ_SIZE = 0xC0000
_G.S2_USE_PIN_SESSION = true
_G.S2_VERIFY_THREAD_UNMAP = true
_G.S2_SKIP_ALIAS_HEALTH = true
_G.S2_QUIET_THREAD_LOG = true
local function print_saved_logs(res)
  local logs = (type(res) == "table" and res.logs) or _G.S2_LAST_LOG or {}
  for i = 1, #logs do print(tostring(logs[i])) end
end
boot_bc("stage_c_preflight start")
boot_bc("require s2_prim"); require("s2_prim")
boot_bc("require s2_fs"); require("s2_fs")
boot_bc("require s2_race"); require("s2_race")
boot_bc("require s2_promote"); require("s2_promote")
boot_bc("require s2_main")
local M = require("s2_main")
boot_bc("s2_main loaded; M.run begin")
local ok, res = pcall(M.run, {maxAttempts = 1, stageCPreflight = true, sdLog = false})
print_saved_logs(res)
if not ok then
  print("CASE_RESULT STAGE_C_PREFLIGHT ok=false error=" .. tostring(res))
  return
end
print(string.format("CASE_RESULT STAGE_C_PREFLIGHT ok=%s promoted=%s reason=%s",
  tostring(res and res.ok), tostring(res and res.promoted),
  tostring(res and res.failureReason)))
'''

STAGE_C_FULL_LUA = PACKAGE_HEAD + r'''
if _G.N2_SETUP ~= nil or _G.S2_LAST_LOG ~= nil or
   _G.fsKaihen ~= nil or _G.__KH ~= nil then
  print("CASE_RESULT ALREADY_RUN")
  return
end
@@TRACE_HOOK@@
local boot_bc_n = 0
local function boot_bc(tag)
  boot_bc_n = boot_bc_n + 1
  print("BOOT: " .. tostring(tag))
  if boot_bc_n == 1 and _G.n2h_clear then pcall(_G.n2h_clear) end
  if _G.n2h and _G.n2h.log then pcall(_G.n2h.log, "BOOT: " .. tostring(tag)) end
end
_G.S2_AUTORUN_MAIN = false
_G.S2_HOLE_READ_SIZE = 0xC0000
_G.S2_USE_PIN_SESSION = true
_G.S2_VERIFY_THREAD_UNMAP = true
_G.S2_SKIP_ALIAS_HEALTH = true
_G.S2_QUIET_THREAD_LOG = true
_G.S2_KH_ALLOW_CHAIN = true
_G.S2_KH_WAKE_HOLD_MS = @@WAKE_HOLD_MS@@
_G.S2_ALIAS_BUCKET_START = @@ALIAS_BUCKET_START@@
_G.S2_EW_DIAG = true
_G.S2_SKIP_PERIOD_PROBE = true
_G.S2_SKIP_ALIAS_REQUAL = true
_G.S2_CURRENT_STAGE = "full"
local function print_saved_logs(res)
  local logs = (type(res) == "table" and res.logs) or _G.S2_LAST_LOG or {}
  for i = 1, #logs do print(tostring(logs[i])) end
end
local function live_kh_log(msg)
  if _G.n2h and _G.n2h.log then _G.n2h.log(tostring(msg)) end
end
boot_bc("stage_c_full start")
boot_bc("require s2_prim"); require("s2_prim")
boot_bc("require s2_fs"); require("s2_fs")
boot_bc("require s2_race"); require("s2_race")
boot_bc("require s2_promote"); require("s2_promote")
boot_bc("require s2_main")
local M = require("s2_main")
boot_bc("s2_main loaded; M.run begin")
local ok, res = pcall(M.run, {
  maxAttempts = @@MAX_ATTEMPTS@@, skipKaihen = false, stageCPreflight = false, sdLog = true,
  liveLog = live_kh_log})
print_saved_logs(res)
if not ok then
  print("CASE_RESULT STAGE_C_FULL ok=false error=" .. tostring(res))
  return
end
print(string.format("CASE_RESULT STAGE_C_FULL ok=%s promoted=%s startup=%s reason=%s",
  tostring(res and res.ok), tostring(res and res.promoted),
  tostring(res and res.henStartup ~= nil), tostring(res and res.failureReason)))
'''


def _fill_trace_hook(template, trace=True):
    """Replace the @@TRACE_HOOK@@ placeholder with the network-trace hook
    (or with nothing when trace=False)."""
    if "@@TRACE_HOOK@@" not in template:
        return template
    return template.replace("@@TRACE_HOOK@@", NET_TRACE_HOOK_LUA if trace else "")


def _fill_stage_c_template(template, wake_hold_ms, alias_bucket_start, trace=True,
                           max_attempts=1):
    hold_ms = int(wake_hold_ms)
    if hold_ms < 0 or hold_ms > 1000:
        raise ValueError("wake_hold_ms must be in 0..1000")
    bucket_start = int(alias_bucket_start)
    if bucket_start < 1 or bucket_start > 5:
        raise ValueError("alias_bucket_start must be in 1..5")
    attempts = int(max_attempts)
    if attempts < 1 or attempts > 10:
        raise ValueError("max_attempts must be in 1..10")
    return _fill_trace_hook(
        template
        .replace("@@WAKE_HOLD_MS@@", str(hold_ms))
        .replace("@@ALIAS_BUCKET_START@@", str(bucket_start))
        .replace("@@MAX_ATTEMPTS@@", str(attempts)),
        trace,
    )


def build_stage_c_full_lua(wake_hold_ms, alias_bucket_start=1, trace=True,
                           max_attempts=1):
    return _fill_stage_c_template(STAGE_C_FULL_LUA, wake_hold_ms, alias_bucket_start,
                                  trace, max_attempts)


# Same-boot continuation after a successful stage_c_preflight.  M.run sees the
# promoted `_G.fsKaihen` session, logs "reusing existing promoted" and goes
# straight to Stage C instead of rolling the Stage B lottery again.
# The ALREADY_RUN guard of stage_c_full is intentionally absent here.
STAGE_C_RESUME_LUA = PACKAGE_HEAD + r'''
if _G.fsKaihen == nil or _G.fsKaihen.domainSession == nil then
  print("CASE_RESULT RESUME_NO_PROMOTED")
  return
end
@@TRACE_HOOK@@
local boot_bc_n = 0
local function boot_bc(tag)
  boot_bc_n = boot_bc_n + 1
  print("BOOT: " .. tostring(tag))
  if boot_bc_n == 1 and _G.n2h_clear then pcall(_G.n2h_clear) end
  if _G.n2h and _G.n2h.log then pcall(_G.n2h.log, "BOOT: " .. tostring(tag)) end
end
_G.S2_AUTORUN_MAIN = false
_G.S2_KH_ALLOW_CHAIN = true
_G.S2_KH_WAKE_HOLD_MS = @@WAKE_HOLD_MS@@
_G.S2_ALIAS_BUCKET_START = @@ALIAS_BUCKET_START@@
_G.S2_EW_DIAG = true
_G.S2_CURRENT_STAGE = "resume"
local function print_saved_logs(res)
  local logs = (type(res) == "table" and res.logs) or _G.S2_LAST_LOG or {}
  for i = 1, #logs do print(tostring(logs[i])) end
end
local function live_kh_log(msg)
  if _G.n2h and _G.n2h.log then _G.n2h.log(tostring(msg)) end
end
boot_bc("stage_c_resume start")
boot_bc("require s2_prim"); require("s2_prim")
boot_bc("require s2_fs"); require("s2_fs")
boot_bc("require s2_race"); require("s2_race")
boot_bc("require s2_promote"); require("s2_promote")
boot_bc("require s2_main")
local M = require("s2_main")
boot_bc("s2_main loaded; M.run begin")
local ok, res = pcall(M.run, {
  maxAttempts = 1, skipKaihen = false, stageCPreflight = false, sdLog = true,
  liveLog = live_kh_log})
print_saved_logs(res)
if not ok then
  print("CASE_RESULT STAGE_C_RESUME ok=false error=" .. tostring(res))
  return
end
print(string.format("CASE_RESULT STAGE_C_RESUME ok=%s promoted=%s startup=%s reason=%s",
  tostring(res and res.ok), tostring(res and res.promoted),
  tostring(res and res.henStartup ~= nil), tostring(res and res.failureReason)))
'''


def build_stage_c_resume_lua(wake_hold_ms, alias_bucket_start=1, trace=True):
    return _fill_stage_c_template(STAGE_C_RESUME_LUA, wake_hold_ms, alias_bucket_start, trace)


# Read-only probe used after a client-side /eval timeout.  If the original
# request has unwound (or the HTTP handler is re-entrant) this returns the
# accumulated in-memory log so a timeout does not lose the whole run.
RECOVER_LOG_LUA = PACKAGE_HEAD + r'''
local logs = (type(_G.S2_LAST_LOG) == "table") and _G.S2_LAST_LOG or nil
if not logs then
  local ok_m, M = pcall(require, "s2_main")
  if ok_m and type(M) == "table" and type(M.last_logs) == "table" then
    logs = M.last_logs
  end
end
if not logs then
  print("CASE_RESULT RECOVERED lines=0")
  return
end
print("=== RECOVERED S2_LAST_LOG lines=" .. tostring(#logs) .. " ===")
for i = 1, #logs do print(tostring(logs[i])) end
print("CASE_RESULT RECOVERED lines=" .. tostring(#logs))
'''


ALIAS_PRECHECK_LUA = r'''
local P = _G.N2_P; local rt = _G.N2_RT; local fs = _G.N2_FS
local setup = _G.N2_SETUP; local config = _G.N2_CFG
if not setup then print("CASE_RESULT NO_SETUP"); return end
local control_buf = rt.alloc_page(config.CONTROL_SIZE + 0x1000)
rt.memset(control_buf, 0xA5, config.CONTROL_SIZE)
local c_read = fs.ipc_storage_read(setup.handles.storageHandle, 0, config.CONTROL_SIZE, control_buf)
local control_hex = (c_read.error == 0) and P.hex(rt.rd(control_buf, 16)) or ""
if c_read.error ~= 0 then print("CASE_RESULT CONTROL_READ_FAIL"); return end
local group = fs.open_reservation_group(setup.handles.rootSession, setup.pktBuf, 59)
if not group.ok then print("CASE_RESULT GROUP_FAIL"); return end
local before_cand = fs.read_allocation_counters(setup.handles.rootSession, setup.pktBuf)
local cand = fs.open_content_storage(setup.handles.rootSession)
setup.handles.candidateHandle = cand
local prime_buf = rt.alloc_page(0x1000)
rt.memset(prime_buf, 0xA5, 16)
local p_read = (cand ~= 0) and fs.ipc_storage_read(cand, 0, 16, prime_buf) or { error = 0xFFFFFFFF }
local prime_hex = (p_read.error == 0) and P.hex(rt.rd(prime_buf, 16)) or ""
local after_cand = fs.read_allocation_counters(setup.handles.rootSession, setup.pktBuf)
local alloc_cost = (before_cand and after_cand) and (before_cand[6] - after_cand[6]) or -1
if group.before and group.held then
  group.before[6] = group.before[6] - alloc_cost
  group.held[6] = group.held[6] - alloc_cost
end
_G.N2_ALIAS_GROUP = group
_G.N2_ALIAS_PRIME = prime_hex
config.ALIAS_OFFSET = 0x14A0000
config.CACHE_ALIAS_PREFIX = P.str_to_bytes(P.u64s(0x14A0000) .. "AAAAAAAA\1\0")
local match = (cand ~= 0 and prime_hex ~= "" and prime_hex == control_hex)
if not match then
  fs.close_reservation_group(group, true, setup.pktBuf)
  _G.N2_ALIAS_GROUP = nil
  print(string.format("CASE_RESULT PRECHECK_FAIL cand=0x%X alloc=%d match=false", cand or 0, alloc_cost))
  return
end
print(string.format("CASE_RESULT PRECHECK cand=0x%X alloc=%d match=true", cand or 0, alloc_cost))
'''

ALIAS_STEP_LUA = r'''
local P = _G.N2_P; local rt = _G.N2_RT; local fs = _G.N2_FS
local FS = require("s2_fs"); local RACE = _G.N2_RACE
local setup = _G.N2_SETUP; local config = _G.N2_CFG; local state = _G.N2_CTRL_STATE
local step_idx = tonumber(_G.N2_STEP_IDX)
if not setup then print("CASE_RESULT NO_SETUP"); return end
local steps = FS.nul_writes(config.CACHE_ALIAS_PREFIX)
local payload = steps[step_idx].bytes
local group = _G.N2_ALIAS_GROUP
if not group then group = fs.open_reservation_group(setup.handles.rootSession, setup.pktBuf, 59); _G.N2_ALIAS_GROUP = group end
if not group.ok then print("CASE_RESULT GROUP_FAIL"); return end
local okw = fs.write_dirty_data(setup.handles.savedHandle, setup.dirtyFilePath, config.DIRTY_FILE_SIZE, _G.N2_DIRTY_BUF, _G.N2_DIRTY_PKT)
if not okw then print("CASE_RESULT DIRTY_FAIL"); return end
RACE.reset_wave_state(rt, setup)
RACE.configure_payload(rt, setup, config, payload)
rt.wr(setup.REQ[10], P.domain_close_object(group.outer))
rt.wr_u32(setup.gates.groupSessionSlot, group.session)
rt.wr_u32(setup.gates.triggerHandleSlot, setup.handles.triggerHandle)
local create_pin = (state.pinHandle == 0) or (state.pinFirstWaveQualified == false)
if state.pinFirstWaveQualified == false and state.pinHandle ~= 0 then
  rt.close_handle(state.pinHandle); state.pinHandle = 0; setup.handles.pinHandle = 0
end
rt.wr(setup.pinPkt, create_pin and setup.pinStr200 or setup.pinStr1009)
print("CASE_STAGE step=" .. tostring(step_idx) .. " create_pin=" .. tostring(create_pin))
local wave = RACE.execute_wave(rt, setup)
if wave.created < 13 or wave.joined < 13 then
  fs.close_reservation_group(group, true, setup.pktBuf); _G.N2_ALIAS_GROUP = nil
  print("CASE_RESULT JOIN_FAIL"); return
end
local wres = RACE.analyze_wave(rt, fs, setup, config, "cache-alias", wave, group, create_pin, state)
fs.close_reservation_group(group, not wres.releaseWasSent, setup.pktBuf)
_G.N2_ALIAS_GROUP = nil
print(string.format("CASE_RESULT STEP%d shape=%d margin=%.0fus win=%s preUsed=%d rej=[%s] chg=[%s] pinQ=%s",
  step_idx, wres.shape, wres.marginUs or -1, tostring(wres.window), wres.preReleaseUsed or -1,
  table.concat(wres.rejections or {}, ","), table.concat(wres.changedPaths or {}, ","),
  tostring(state.pinFirstWaveQualified)))
'''

ABORT_WAVE_LUA = r'''
local P = _G.N2_P; local rt = _G.N2_RT; local fs = _G.N2_FS
local RACE = _G.N2_RACE; local setup = _G.N2_SETUP; local config = _G.N2_CFG; local state = _G.N2_CTRL_STATE
local round = tonumber(_G.N2_ROUND or 1)
local reset_mode = _G.N2_RESET_MODE or "default"
if not setup then print("CASE_RESULT NO_SETUP"); return end
if reset_mode == "default" then
  RACE.reset_wave_state(rt, setup)
else
  local CLEAR = rt.SDK + P.OFFSETS.SDK.EVENT_CLEAR
  if reset_mode == "no_gate_memset" then
    for _, name in ipairs({"masterGate","bottleneckDoneGate","groupReleasedGate","guardLaunchedGate"}) do
      rt.N.call_deep(CLEAR, setup.gates[name], 0, 0, 0, 0)
    end
  elseif reset_mode == "no_snapshot" then
    RACE.reset_gates(rt, setup.gates)
  end
  for i=1,13 do
    rt.memset(setup.REQ[i], 0, 0x200)
    rt.wr(setup.REQ[i], setup.reqStrs[i])
  end
  rt.memset(setup.clearPkt, 0, 0x200); rt.wr(setup.clearPkt, setup.pinStr1009)
  rt.memset(setup.prePkt, 0, 0x200); rt.wr(setup.prePkt, setup.pinStr1009)
  if reset_mode == "no_gate_memset" then
    for i=1,13 do
      local w = setup.waveData.workers[i]
      rt.memcpy(w.base, w.snapshot, w.proof.bytes)
    end
  end
end
rt.wr_u32(setup.gates.completedFlag, 1)
RACE.configure_profile(rt, setup, config, "abort-control")
local group = fs.open_reservation_group(setup.handles.rootSession, setup.pktBuf, 59)
if not group.ok then print("CASE_RESULT GROUP_FAIL"); return end
rt.wr(setup.REQ[10], P.domain_close_object(group.outer))
rt.wr_u32(setup.gates.groupSessionSlot, group.session)
rt.wr_u32(setup.gates.triggerHandleSlot, setup.handles.triggerHandle)
local create_pin = (state.pinHandle == 0)
rt.wr(setup.pinPkt, create_pin and setup.pinStr200 or setup.pinStr1009)
print("CASE_STAGE abort_round=" .. tostring(round))
local wave = RACE.execute_wave(rt, setup)
if wave.created < 13 or wave.joined < 13 then
  fs.close_reservation_group(group, true, setup.pktBuf); print("CASE_RESULT JOIN_FAIL"); return
end
local wres = RACE.analyze_wave(rt, fs, setup, config, "abort-control", wave, group, create_pin, state)
fs.close_reservation_group(group, not wres.releaseWasSent, setup.pktBuf)
print(string.format("CASE_RESULT ROUND%d shape=%d margin=%.0fus win=%s abCtrl=%s pinQ=%s",
  round, wres.shape, wres.marginUs or -1, tostring(wres.window), tostring(wres.abortControl), tostring(state.pinFirstWaveQualified)))
'''

THREAD_STRESS_ROUND_LUA = PACKAGE_HEAD + r'''
local P = require("s2_prim")
local rt = P.bind_n2h(_G.n2h)
if type(rt.create_thread_with_frame) ~= "function" then print("CASE_RESULT NO_THREAD_API"); return end
local MEMSET = rt.SDK + 0x4B47BC
local round = tonumber(_G.N2_THREAD_ROUND or 1)
local requested_prio = tonumber(_G.S2_THREAD_PRIORITY or 0) or 0
if round == 1 then _G.N2_THREAD_PREV_ALIASES = nil end
if _G.N2_THREAD_PREV_ALIASES and type(rt.memory_is_mapped) == "function" then
  local still_mapped = 0
  for _, a in ipairs(_G.N2_THREAD_PREV_ALIASES) do
    local mapped = rt.memory_is_mapped(a)
    if mapped then still_mapped = still_mapped + 1 end
  end
  if still_mapped > 0 then
    print(string.format("CASE_RESULT PREV_ALIAS_LEAK_FAIL still_mapped=%d/%d",
      still_mapped, #_G.N2_THREAD_PREV_ALIASES))
    return
  end
end
local frames, ths = {}, {}
for i=1,13 do
  local f = rt.alloc_page(0x10000, false)
  rt.write_worker_frame(f, 0x10000, {{fn = MEMSET, args = {f + 0x10, 0x50 + i, 1, 0}}}, 0)
  frames[i] = f
end
local created = 0
local aliases, alias_seen, alias_unique = {}, {}, 0
local priority_bad = 0
for i=1,13 do
  local th = rt.create_thread_with_frame(frames[i], 0x20000)
  ths[i] = th
  if th ~= 0 then
    created = created + 1
    if requested_prio ~= 0
        and tonumber(rt.last_thread_priority_observed or -1) ~= requested_prio then
      priority_bad = priority_bad + 1
    end
    local a = rt.rd_u64(th + 0x50)
    aliases[#aliases + 1] = a
    if a ~= 0 and not alias_seen[a] then
      alias_seen[a] = true
      alias_unique = alias_unique + 1
    end
  else
    break
  end
end
if created < 13 then
  for i=1,13 do
    if ths[i] ~= nil and ths[i] ~= 0 then rt.join_thread(ths[i]) end
  end
  if _G.N2_LAST_THREAD_START_FAILURE == nil then
    for i=1,13 do
      if frames[i] ~= nil and frames[i] ~= 0 then rt.free_raw(frames[i]) end
    end
  end
  print(string.format("CASE_RESULT CREATE_FAIL round=%d created=%d", round, created))
  return
end
local joined = 0
local unmap_leaks = 0
for i=1,13 do
  if ths[i] ~= 0 then
    local jrc = rt.join_thread(ths[i])
    if jrc == 0 then
      joined = joined + 1
    elseif jrc == 2 then
      unmap_leaks = unmap_leaks + 1
    end
  end
end
for i=1,13 do
  if frames[i] ~= nil and frames[i] ~= 0 then rt.free_raw(frames[i]) end
end
_G.N2_THREAD_PREV_ALIASES = aliases
if unmap_leaks > 0 then
  print(string.format("CASE_RESULT UNMAP_LEAK_FAIL round=%d joined=%d leaks=%d",
    round, joined, unmap_leaks))
  return
end
if priority_bad > 0 then
  print(string.format("CASE_RESULT PRIORITY_FAIL round=%d requested=%d bad=%d",
    round, requested_prio, priority_bad))
  return
end
if joined ~= 13 then
  print(string.format("CASE_RESULT JOIN_FAIL round=%d created=%d joined=%d",
    round, created, joined))
  return
end
print(string.format("CASE_RESULT ROUND%d created=%d joined=%d alias_unique=%d prio=%d",
  round, created, joined, alias_unique,
  requested_prio ~= 0 and tonumber(rt.last_thread_priority_observed or -1) or 0))
'''

PHASED_ARM_LUA = r'''
local P = _G.N2_P; local rt = _G.N2_RT; local fs = _G.N2_FS; local RACE = _G.N2_RACE
local setup = _G.N2_SETUP; local config = _G.N2_CFG; local state = _G.N2_CTRL_STATE
local round = tonumber(_G.N2_ROUND or 1)
if not setup then print("CASE_RESULT NO_SETUP"); return end
if _G.S2_VERIFY_THREAD_UNMAP == nil then _G.S2_VERIFY_THREAD_UNMAP = true end
local function mgr_state()
  local N = rt.N; local SDK = rt.SDK
  local gs = string.rep("\0", 0x100); _G._ph_mgr_gs = gs
  local sa = N.str_addr(gs) + 0x18
  N.call_deep(SDK + 0x489890, sa, SDK + 0xB0C158, 8, 0, 0)
  local mp = 0
  for i = 7, 0, -1 do mp = mp * 256 + (gs:byte(i + 1) or 0) end
  local mgr = mp + 0x68
  return rt.rd_u32(mgr + 0x1e8), rt.rd_u64(mgr + 0x1e0)
end
local prev_still_mapped, prev_count = 0, 0
local prev_sample = ""
if _G.N2_PHASE_PREV then
  for _, a in ipairs(_G.N2_PHASE_PREV) do
    prev_count = prev_count + 1
    local mapped, q = rt.memory_is_mapped(a)
    if mapped then
      prev_still_mapped = prev_still_mapped + 1
      if prev_sample == "" then
        prev_sample = string.format("0x%X:base=0x%X,type=%d,perm=%d,size=0x%X",
          a, q.base, q.mem_type, q.perm, q.size)
      end
    end
  end
end
if prev_still_mapped > 0 then
  print(string.format("CASE_RESULT PREV_ALIAS_LEAK_FAIL round=%d still_mapped=%d/%d%s",
    round, prev_still_mapped, prev_count, prev_sample ~= "" and (" sample=" .. prev_sample) or ""))
  return
end
rt.wait_ms(tonumber(_G.S2_FIRST_WAVE_SETTLE_MS) or tonumber(setup.FIRST_WAVE_SETTLE_MS) or 0)
RACE.reset_wave_state(rt, setup)
rt.wr_u32(setup.gates.completedFlag, 1)
RACE.configure_profile(rt, setup, config, "abort-control")
local group = fs.open_reservation_group(setup.handles.rootSession, setup.pktBuf, 59)
if not group.ok then print("CASE_RESULT GROUP_FAIL"); return end
rt.wr(setup.REQ[10], P.domain_close_object(group.outer))
rt.wr_u32(setup.gates.groupSessionSlot, group.session)
rt.wr_u32(setup.gates.triggerHandleSlot, setup.handles.triggerHandle)
local create_pin = (state.pinHandle == 0)
rt.wr(setup.pinPkt, create_pin and setup.pinStr200 or setup.pinStr1009)
local mgr_n_before, mgr_used_before = mgr_state()
local workers = setup.waveData.workers
local threads = {}
local created = 0
local requested_prio = tonumber(_G.S2_THREAD_PRIORITY or 0) or 0
local priority_bad = 0
for i=1,13 do
  local w = workers[i]
  local th = rt.create_thread_with_frame(w.base, 0x20000)
  w.thread = th
  w.joined = false
  threads[i] = th
  if th ~= 0 then
    created = created + 1
    if requested_prio ~= 0
        and tonumber(rt.last_thread_priority_observed or -1) ~= requested_prio then
      priority_bad = priority_bad + 1
    end
  else
    break
  end
end
if created < 13 or priority_bad > 0 then
  local gates = setup.gates
  for _, gate in ipairs({gates.masterGate, gates.groupReleasedGate, gates.guardLaunchedGate, gates.bottleneckDoneGate}) do
    rt.N.call_deep(rt.SDK + P.OFFSETS.SDK.EVENT_SIGNAL, gate, 0, 0, 0, 0)
  end
  rt.sleep_ns(30000000)
  for i=1,13 do
    if threads[i] ~= nil and threads[i] ~= 0 then rt.join_thread(threads[i]) end
  end
  fs.close_reservation_group(group, true, setup.pktBuf)
  if priority_bad > 0 then
    print(string.format("CASE_RESULT PRIORITY_FAIL round=%d requested=%d bad=%d",
      round, requested_prio, priority_bad))
  else
    print(string.format("CASE_RESULT CREATE_FAIL round=%d created=%d", round, created))
  end
  return
end
rt.sleep_ns(20000000)
local alias_first, alias_last, active = 0, 0, 0
local alias_seen, alias_unique = {}, 0
for i=1,13 do
  local th = threads[i]
  if th ~= 0 then
    local a = rt.rd_u64(th + 0x50)
    if i == 1 then alias_first = a end
    alias_last = a
    if rt.rd_u8(th + 0x41) ~= 0 then active = active + 1 end
    if a ~= 0 and not alias_seen[a] then
      alias_seen[a] = true
      alias_unique = alias_unique + 1
    end
  end
end
local mgr_n_after, mgr_used_after = mgr_state()
_G.N2_PHASE = {
  round=round,
  group=group,
  create_pin=create_pin,
  threads=threads,
  created=created,
  mgr_n_before=mgr_n_before,
  mgr_used_before=mgr_used_before,
}
local alias_addrs = {}
for i=1,13 do
  local th = threads[i]
  if th ~= 0 then alias_addrs[#alias_addrs + 1] = rt.rd_u64(th + 0x50) end
end
_G.N2_PHASE_PREV = alias_addrs
print(string.format("CASE_RESULT ARM round=%d created=%d alias_active=%d alias_unique=%d alias_first=0x%X alias_last=0x%X delta=0x%X mgr_n_before=%d mgr_n_after=%d mgr_n_delta=%d mgr_used_before=%d mgr_used_after=%d mgr_used_delta=%d prev_alias=%d/%d%s",
  round, created, active, alias_unique, alias_first, alias_last, alias_last - alias_first,
  mgr_n_before, mgr_n_after, mgr_n_after - mgr_n_before,
  mgr_used_before, mgr_used_after, mgr_used_after - mgr_used_before,
  prev_still_mapped, prev_count, prev_sample ~= "" and (" sample=" .. prev_sample) or ""))
'''

PHASED_SIGNAL_LUA = r'''
local P = _G.N2_P; local rt = _G.N2_RT; local RACE = _G.N2_RACE; local setup = _G.N2_SETUP
local ph = _G.N2_PHASE
if not ph then print("CASE_RESULT NO_PHASE"); return end
if (ph.created or 0) < 13 then print(string.format("CASE_RESULT SIGNAL_SKIP created=%d", ph.created or 0)); return end
local gates = setup.gates
local signal_rc = P.u32_norm(rt.N.call_deep(rt.SDK + P.OFFSETS.SDK.EVENT_SIGNAL, gates.masterGate, 0, 0, 0, 0))
rt.sleep_ns(30000000)
local deadline = rt.now_ms() + 25000
local workers = setup.waveData.workers
local done = 0
while true do
  done = 0
  for i=1,13 do
    local w = workers[i]
    if RACE.read_logical_result(rt, w, w.send_li + 1) ~= nil then done = done + 1 end
  end
  if done == 13 or rt.now_ms() >= deadline then break end
  rt.sleep_ns(1000000)
end
ph.done = done
ph.signal_rc = signal_rc
print(string.format("CASE_RESULT SIGNAL round=%d rc=%d done=%d", ph.round, signal_rc, done))
'''

PHASED_JOIN_LUA = r'''
local P = _G.N2_P; local rt = _G.N2_RT; local fs = _G.N2_FS; local RACE = _G.N2_RACE
local setup = _G.N2_SETUP; local config = _G.N2_CFG; local state = _G.N2_CTRL_STATE
local ph = _G.N2_PHASE
if not ph then print("CASE_RESULT NO_PHASE"); return end
local function mgr_state()
  local N = rt.N; local SDK = rt.SDK
  local gs = string.rep("\0", 0x100); _G._ph_mgr_gs = gs
  local sa = N.str_addr(gs) + 0x18
  N.call_deep(SDK + 0x489890, sa, SDK + 0xB0C158, 8, 0, 0)
  local mp = 0
  for i = 7, 0, -1 do mp = mp * 256 + (gs:byte(i + 1) or 0) end
  local mgr = mp + 0x68
  return rt.rd_u32(mgr + 0x1e8), rt.rd_u64(mgr + 0x1e0)
end
if (ph.created or 0) < 13 then
  print(string.format("CASE_RESULT JOIN_SKIP created=%d", ph.created or 0)); return
end
if (ph.done or 0) < 13 then
  print(string.format("CASE_RESULT JOIN_SKIP done=%d", ph.done or 0)); return
end
local workers = setup.waveData.workers
local aliases = {}
for i=1,13 do
  local w = workers[i]
  aliases[i] = (w.thread and w.thread ~= 0) and rt.rd_u64(w.thread + 0x50) or 0
end
local joined, unmap_leaks, safe = 0, 0, true
for i=1,13 do
  local w = workers[i]
  local jrc = rt.join_thread(w.thread)
  if jrc == 0 then
    w.joined = true
    joined = joined + 1
  else
    safe = false
    if jrc == 2 then unmap_leaks = unmap_leaks + 1 end
  end
end
local still_mapped = 0
for i=1,13 do
  if aliases[i] ~= nil and aliases[i] ~= 0 then
    local mapped = rt.memory_is_mapped(aliases[i])
    if mapped then still_mapped = still_mapped + 1 end
  end
end
if unmap_leaks > 0 or still_mapped > 0 then
  local release_sent = (RACE.read_logical_result(rt, workers[10], workers[10].send_li) == 0)
  fs.close_reservation_group(ph.group, not release_sent, setup.pktBuf)
  local mgr_n, mgr_used = mgr_state()
  print(string.format("CASE_RESULT UNMAP_LEAK_FAIL round=%d joined=%d join_leaks=%d still_mapped=%d/%d mgr_n=%d mgr_used=%d",
    ph.round, joined, unmap_leaks, still_mapped, #aliases, mgr_n, mgr_used))
  return
end
if joined ~= 13 then
  local release_sent = (RACE.read_logical_result(rt, workers[10], workers[10].send_li) == 0)
  fs.close_reservation_group(ph.group, not release_sent, setup.pktBuf)
  local mgr_n, mgr_used = mgr_state()
  print(string.format("CASE_RESULT JOIN_FAIL round=%d joined=%d still_mapped=%d/%d mgr_n=%d mgr_used=%d",
    ph.round, joined, still_mapped, #aliases, mgr_n, mgr_used))
  return
end
local wave = {created=13, started=13, done=ph.done, joined=joined, workerStateSafe=safe, signalResult=ph.signal_rc or 0}
local wres = RACE.analyze_wave(rt, fs, setup, config, "abort-control", wave, ph.group, ph.create_pin, state)
fs.close_reservation_group(ph.group, not wres.releaseWasSent, setup.pktBuf)
local mgr_n, mgr_used = mgr_state()
print(string.format("CASE_RESULT JOIN round=%d joined=%d safe=%s shape=%d margin=%.0fus abCtrl=%s pinQ=%s prio=%d mgr_n_before=%d mgr_n=%d mgr_n_delta=%d mgr_used_before=%d mgr_used=%d mgr_used_delta=%d still_mapped=%d/%d",
  ph.round, joined, tostring(safe), wres.shape, wres.marginUs or -1, tostring(wres.abortControl),
  tostring(state.pinFirstWaveQualified),
  tonumber(rt.last_thread_priority_observed or 0),
  tonumber(ph.mgr_n_before or -1), mgr_n, mgr_n - tonumber(ph.mgr_n_before or mgr_n),
  tonumber(ph.mgr_used_before or -1), mgr_used, mgr_used - tonumber(ph.mgr_used_before or mgr_used),
  still_mapped, #aliases))
'''


def http_get(base, timeout=2.0):
    try:
        with urllib.request.urlopen(base + "/", timeout=timeout) as resp:
            return resp.status == 200
    except Exception:
        return False


def eval_lua(base, src, timeout=40.0):
    req = urllib.request.Request(base + "/eval", data=src.encode(), method="POST")
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        return resp.read().decode("utf-8", "replace")


class TracedEvalError(Exception):
    """Raised when a traced /eval fails; carries the trace lines received so far."""

    def __init__(self, cause, trace_lines):
        Exception.__init__(self, repr(cause))
        self.cause = cause
        self.trace_lines = list(trace_lines)


def eval_lua_traced(base, src, timeout=40.0, on_trace=None, stall_timeout=None):
    """POST /eval and read '@T <line>\n' trace frames from the same TCP
    connection while the device runs.  The device's http.lua answers with
    'Content-Length: N' and closes; every '@T ' line before the HTTP response
    is a trace line, the rest is the response body.  on_trace(line) is called
    for each trace line as soon as it arrives.  stall_timeout (seconds, optional)
    aborts the request when no byte at all arrives for that long (a frozen
    console stops sending trace frames).  Raises TracedEvalError on any
    transport failure (timeout, reset, EOF before the response) carrying the
    trace lines received so far."""
    trace = []
    parsed = urllib.parse.urlsplit(base)
    host = parsed.hostname or "127.0.0.1"
    port = parsed.port or 80
    sock = socket.create_connection((host, port), timeout=timeout)
    try:
        body = src.encode()
        head = ("POST /eval HTTP/1.1\r\nHost: %s:%d\r\nContent-Type: application/octet-stream\r\n"
                "Content-Length: %d\r\nConnection: close\r\n\r\n" % (host, port, len(body))).encode()
        sock.sendall(head + body)
        buf = b""
        header = None
        deadline = time.time() + timeout
        while header is None:
            remaining = deadline - time.time()
            if remaining <= 0:
                raise TimeoutError("timed out")
            if stall_timeout is not None:
                remaining = min(remaining, stall_timeout)
            sock.settimeout(max(0.05, remaining))
            try:
                chunk = sock.recv(65536)
            except socket.timeout:
                if stall_timeout is not None and time.time() < deadline:
                    raise TimeoutError("no data for %.1fs (stalled)" % stall_timeout)
                raise
            if not chunk:
                raise ConnectionError("EOF before HTTP response (trace lines=%d)" % len(trace))
            buf += chunk
            # emit complete trace lines; stop when the HTTP response starts
            while True:
                nl = buf.find(b"\n")
                if nl < 0:
                    break
                line = buf[:nl]
                if line.startswith(b"HTTP/"):
                    header = buf
                    break
                if line.startswith(b"@T "):
                    txt = line[3:].decode("utf-8", "replace").rstrip("\r")
                    trace.append(txt)
                    if on_trace:
                        on_trace(txt)
                buf = buf[nl + 1:]
        if buf.startswith(b"@T "):
            # a trace line that arrived in the same chunk as the HTTP header:
            # emit any complete '@T ' lines that precede the HTTP status line
            pass
        idx = header.find(b"\r\n\r\n")
        if idx < 0:
            # header split across reads: keep reading until the blank line
            while idx < 0:
                remaining = deadline - time.time()
                if remaining <= 0:
                    raise ConnectionError("incomplete HTTP response header")
                sock.settimeout(max(0.05, remaining))
                chunk = sock.recv(65536)
                if not chunk:
                    raise ConnectionError("incomplete HTTP response header")
                header += chunk
                idx = header.find(b"\r\n\r\n")
        head_txt = header[:idx].decode("latin-1", "replace")
        rest = header[idx + 4:]
        clen = None
        for ln in head_txt.split("\r\n")[1:]:
            k, _, v = ln.partition(":")
            if k.strip().lower() == "content-length":
                try:
                    clen = int(v.strip())
                except ValueError:
                    clen = None
        while clen is not None and len(rest) < clen:
            remaining = deadline - time.time()
            if remaining <= 0:
                break
            sock.settimeout(max(0.05, remaining))
            try:
                chunk = sock.recv(65536)
            except socket.timeout:
                break
            if not chunk:
                break
            rest += chunk
        if clen is not None:
            rest = rest[:clen]
        return rest.decode("utf-8", "replace")
    except TracedEvalError:
        raise
    except Exception as exc:
        raise TracedEvalError(exc, trace)
    finally:
        try:
            sock.close()
        except Exception:
            pass


def extract_result(text):
    lines = text.splitlines()
    for line in reversed(lines):
        if line.startswith("CASE_RESULT "):
            return line[len("CASE_RESULT "):].strip()
    for line in reversed(lines):
        if line.startswith("CASE_STAGE "):
            return line
    return ""


STAGE_B_KEY_PREFIXES = (
    "LEAK:", "PROMOTE MATCH:", "ROOT VERIFIED", "STAGE B COMPLETE",
    "STOP:", "FATAL:",
)
STAGE_C_PREFLIGHT_KEY_PREFIXES = (
    "LEAK: change samples", "LEAK: stats", "LEAK: round=",
    "PROMOTE MATCH:", "ROOT VERIFIED", "PREFLIGHT:", "STAGE B COMPLETE",
    "DISCOVERY FAIL", "STOP:", "FATAL:",
)
STAGE_C_FULL_KEY_PREFIXES = (
    "LEAK: change samples", "LEAK: stats", "LEAK: round=",
    "PROMOTE MATCH:", "ROOT VERIFIED", "PREFLIGHT:",
    "bootstrap op=", "bootstrap step marker", "bootstrap wake clear",
    "bootstrap wake pulses=", "bootstrap record:", "=== HEN IS RUNNING",
    "=== READY!", "KAIHEN ERROR:", "STOP:", "FATAL:",
)


def extract_key_lines(text, prefixes):
    key_lines = []
    seen = set()
    for raw_line in text.splitlines():
        line = raw_line.strip()
        if not line or line in seen:
            continue
        if any(line.startswith(prefix) for prefix in prefixes):
            seen.add(line)
            key_lines.append(line)
    return key_lines


def compact_key_lines(lines, limit=12):
    if len(lines) <= limit:
        return list(lines)
    head = limit // 2
    tail = limit - head
    omitted = len(lines) - limit
    return list(lines[:head]) + ["... %d lines omitted ..." % omitted] + list(lines[-tail:])


def save_raw_output(case_name, text, raw_dir=None):
    directory = raw_dir or RAW_LOG_DIR
    os.makedirs(directory, exist_ok=True)
    stamp = datetime.datetime.now().strftime("%Y%m%d-%H%M%S-%f")
    path = os.path.join(directory, "%s-%s.txt" % (stamp, case_name))
    with open(path, "w", encoding="utf-8") as fh:
        fh.write(text if text else "(empty /eval response)\n")
    return path


def display_raw_path(path):
    try:
        return os.path.relpath(path, HERE)
    except ValueError:
        return path


def diagnostic_summary(summary, text, raw_path, prefixes):
    parts = [summary] if summary else []
    key_lines = extract_key_lines(text, prefixes)
    if key_lines:
        parts.append("diagnostics=" + " ; ".join(compact_key_lines(key_lines)))
    if raw_path:
        parts.append("raw=" + display_raw_path(raw_path))
    return " ; ".join(parts) if parts else "unknown"


def recovered_log_lines(rec):
    """Return N from RECOVER_LOG_LUA's `CASE_RESULT RECOVERED lines=N`, or None."""
    if not rec:
        return None
    for line in rec.splitlines():
        line = line.strip()
        if line.startswith("CASE_RESULT RECOVERED lines="):
            try:
                return int(line[len("CASE_RESULT RECOVERED lines="):].strip())
            except ValueError:
                return None
    return None


def try_recover_log(base, raw_path, timeout=RECOVER_LOG_TIMEOUT):
    """After an /eval timeout/crash, try once to read _G.S2_LAST_LOG from the
    device.  Returns the recovered text (or None); appends it to raw_path so a
    timeout no longer leaves only the one-line EXCEPTION record.

    A response of `CASE_RESULT RECOVERED lines=0` means the device answered but
    had no accumulated log (fresh process, or the run never reached M.run).
    That is recorded in raw_path but reported as no recovery (None), so the
    summary does not claim `recovered=S2_LAST_LOG` when zero lines came back."""
    try:
        rec = eval_lua(base, RECOVER_LOG_LUA, timeout)
    except Exception as exc:
        try:
            with open(raw_path, "a", encoding="utf-8") as fh:
                fh.write("\n=== RECOVERY FAILED: %r\n" % (exc,))
        except OSError:
            pass
        return None
    try:
        with open(raw_path, "a", encoding="utf-8") as fh:
            fh.write("\n=== RECOVERED RESPONSE ===\n" + rec + "\n")
    except OSError:
        pass
    if recovered_log_lines(rec) == 0:
        return None
    return rec


def error_summary(base, label, exc, raw_path, prefixes, trace_path=None):
    """Build the FAIL/TIMEOUT summary for an exception path, with recovery."""
    rec = try_recover_log(base, raw_path)
    parts = [
        "stage=%s error=%s" % (label, type(exc).__name__),
        "recovered=%s" % ("S2_LAST_LOG" if rec is not None else "no"),
    ]
    if trace_path:
        parts.append("trace=" + display_raw_path(trace_path))
    if rec:
        key_lines = extract_key_lines(rec, prefixes)
        if key_lines:
            parts.append("diagnostics=" + " ; ".join(compact_key_lines(key_lines)))
    parts.append("raw=" + display_raw_path(raw_path))
    return " ; ".join(parts)


def _print_trace_tail(summary, n=6):
    """Print the last few trace lines recorded for this run (if any)."""
    m = None
    for part in (summary or "").split(" ; "):
        if part.startswith("trace="):
            m = part[len("trace="):]
    if not m:
        return
    path = m if os.path.isabs(m) else os.path.join(HERE, m)
    try:
        with open(path, encoding="utf-8", errors="replace") as fh:
            lines = [ln.rstrip("\n") for ln in fh if ln.strip()]
    except OSError:
        return
    if not lines:
        print("[watch] trace file empty: %s" % m, flush=True)
        return
    print("[watch] trace lines=%d last=%r" % (len(lines), lines[-1]), flush=True)
    for ln in lines[-n:]:
        print("[watch]   trace | %s" % ln, flush=True)


def _with_trace(summary, trace_path):
    """Append ' ; trace=<relpath>' to a normal (non-error) summary."""
    if not trace_path:
        return summary
    return (summary + " ; trace=" + display_raw_path(trace_path)) if summary else ("trace=" + display_raw_path(trace_path))


def trace_last_line(trace_path):
    """Last line received over the network trace (or None if the file is missing/empty)."""
    try:
        with open(trace_path, encoding="utf-8", errors="replace") as fh:
            lines = [ln.rstrip("\n") for ln in fh if ln.strip()]
    except OSError:
        return None
    return lines[-1] if lines else None


def _traced_eval(base, src, timeout, raw_dir, error_name, stall_timeout=None):
    """Run one traced /eval; returns (out, trace_path, raw_path, exc) where exc
    is None on success (out is then the response text) and a TracedEvalError
    otherwise (raw + trace files already written)."""
    directory = raw_dir or RAW_LOG_DIR
    os.makedirs(directory, exist_ok=True)
    stamp = datetime.datetime.now().strftime("%Y%m%d-%H%M%S-%f")
    trace_path = os.path.join(directory, "%s-%s-trace.txt" % (stamp, error_name))
    trace_count = {"n": 0}

    def on_trace(line):
        trace_count["n"] += 1
        with open(trace_path, "a", encoding="utf-8") as fh:
            fh.write(line + "\n")

    try:
        out = eval_lua_traced(base, src, timeout=timeout, on_trace=on_trace,
                              stall_timeout=stall_timeout)
    except TracedEvalError as exc:
        lines = list(exc.trace_lines)
        if not os.path.exists(trace_path) and lines:
            with open(trace_path, "w", encoding="utf-8") as fh:
                fh.write("\n".join(lines) + "\n")
        raw_path = save_raw_output(
            error_name + "-error", "EXCEPTION: %r\n" % (exc.cause,), raw_dir)
        return None, trace_path, raw_path, exc
    raw_path = save_raw_output(error_name, out, raw_dir)
    return out, trace_path, raw_path, None


def build_stage_b_lua(trace=True):
    return _fill_trace_hook(STAGE_B_SYNC_LUA, trace)


def build_stage_c_preflight_lua(alias_bucket_start=1, trace=True):
    bucket_start = int(alias_bucket_start)
    if bucket_start < 1 or bucket_start > 5:
        raise ValueError("alias_bucket_start must be in 1..5")
    return "_G.S2_ALIAS_BUCKET_START = %d\n" % bucket_start + _fill_trace_hook(STAGE_C_PREFLIGHT_LUA, trace)


def run_stage_b(base, timeout=120.0, raw_dir=None, trace=False):
    source = build_stage_b_lua(trace)
    if trace:
        out, trace_path, raw_path, exc = _traced_eval(
            base, source, timeout, raw_dir, "stage_b")
        if exc is not None:
            msg = str(exc.cause).lower()
            kind = "TIMEOUT/HANG" if (
                "timed out" in msg or "stalled" in msg or isinstance(exc.cause, (TimeoutError, socket.timeout))
            ) else "CRASH"
            summary = error_summary(base, "sync_run", exc.cause, raw_path, STAGE_B_KEY_PREFIXES, trace_path)
            return kind, summary, ""
    else:
        try:
            out = eval_lua(base, source, timeout)
        except Exception as exc:
            raw_path = save_raw_output("stage_b-error", "EXCEPTION: %r\n" % (exc,), raw_dir)
            msg = str(exc).lower()
            kind = "TIMEOUT/HANG" if (
                "timed out" in msg or isinstance(exc, (TimeoutError, socket.timeout))
            ) else "CRASH"
            summary = error_summary(base, "sync_run", exc, raw_path, STAGE_B_KEY_PREFIXES)
            return kind, summary, ""
        raw_path = save_raw_output("stage_b", out, raw_dir)
    if "status: error" in out:
        summary = diagnostic_summary(
            "stage=sync_run lua_error", out, raw_path, STAGE_B_KEY_PREFIXES)
        return "FAIL", summary, extract_result(out) or "unknown"
    lines = [line.strip() for line in out.splitlines() if line.strip()]
    result_line = extract_result(out)
    last = lines[-1] if lines else "no output"
    tp = trace_path if trace else None
    if "STAGE B COMPLETE" in out or "CASE_RESULT STAGE_B ok=true" in out:
        summary = diagnostic_summary(
            result_line or last, out, raw_path, STAGE_B_KEY_PREFIXES)
        return "OK", _with_trace(summary, tp), last
    if "CASE_RESULT ALREADY_RUN" in out:
        summary = diagnostic_summary(
            "CASE_RESULT ALREADY_RUN", out, raw_path, STAGE_B_KEY_PREFIXES)
        return "ALREADY_SETUP", _with_trace(summary, tp), last
    important = [line for line in lines if "STOP:" in line or "FATAL:" in line]
    summary = important[-1] if important else (result_line or last)
    summary = diagnostic_summary(summary, out, raw_path, STAGE_B_KEY_PREFIXES)
    return "FAIL", _with_trace(summary, tp), last


def run_stage_c_preflight(base, timeout=STAGE_C_PREFLIGHT_TIMEOUT,
                          raw_dir=None, alias_bucket_start=1, trace=False):
    bucket_start = int(alias_bucket_start)
    if bucket_start < 1 or bucket_start > 5:
        raise ValueError("alias_bucket_start must be in 1..5")
    source = build_stage_c_preflight_lua(bucket_start, trace)
    if trace:
        out, trace_path, raw_path, exc = _traced_eval(
            base, source, timeout, raw_dir, "stage_c_preflight")
        if exc is not None:
            msg = str(exc.cause).lower()
            kind = "TIMEOUT/HANG" if (
                "timed out" in msg or "stalled" in msg or isinstance(exc.cause, (TimeoutError, socket.timeout))
            ) else "CRASH"
            summary = error_summary(
                base, "preflight", exc.cause, raw_path, STAGE_C_PREFLIGHT_KEY_PREFIXES, trace_path)
            return kind, summary, ""
    else:
        try:
            out = eval_lua(base, source, timeout)
        except Exception as exc:
            raw_path = save_raw_output(
                "stage_c_preflight-error", "EXCEPTION: %r\n" % (exc,), raw_dir)
            msg = str(exc).lower()
            kind = "TIMEOUT/HANG" if (
                "timed out" in msg or isinstance(exc, (TimeoutError, socket.timeout))
            ) else "CRASH"
            summary = error_summary(
                base, "preflight", exc, raw_path, STAGE_C_PREFLIGHT_KEY_PREFIXES)
            return kind, summary, ""
        raw_path = save_raw_output("stage_c_preflight", out, raw_dir)
    if "status: error" in out:
        summary = diagnostic_summary(
            "stage=preflight lua_error", out, raw_path, STAGE_C_PREFLIGHT_KEY_PREFIXES)
        return "FAIL", summary, extract_result(out) or "unknown"
    lines = [line.strip() for line in out.splitlines() if line.strip()]
    last = lines[-1] if lines else "no output"
    result_line = extract_result(out)
    tp = trace_path if trace else None
    if "CASE_RESULT STAGE_C_PREFLIGHT ok=true" in out:
        summary = diagnostic_summary(
            result_line or last, out, raw_path, STAGE_C_PREFLIGHT_KEY_PREFIXES)
        return "OK", _with_trace(summary, tp), last
    if "CASE_RESULT ALREADY_RUN" in out:
        summary = diagnostic_summary(
            "CASE_RESULT ALREADY_RUN", out, raw_path, STAGE_C_PREFLIGHT_KEY_PREFIXES)
        return "ALREADY_SETUP", _with_trace(summary, tp), last
    important = [line for line in lines if "PREFLIGHT:" in line or "STOP:" in line or "FATAL:" in line]
    summary = important[-1] if important else (result_line or last)
    summary = diagnostic_summary(summary, out, raw_path, STAGE_C_PREFLIGHT_KEY_PREFIXES)
    return "FAIL", _with_trace(summary, tp), last


def run_stage_c_full(base, wake_hold_ms=1, timeout=STAGE_C_FULL_TIMEOUT,
                     raw_dir=None, alias_bucket_start=1, trace=False, stall_timeout=None,
                     max_attempts=1):
    source = build_stage_c_full_lua(wake_hold_ms, alias_bucket_start, trace, max_attempts)
    if trace:
        out, trace_path, raw_path, exc = _traced_eval(
            base, source, timeout, raw_dir, "stage_c_full", stall_timeout=stall_timeout)
        if exc is not None:
            msg = str(exc.cause).lower()
            kind = "TIMEOUT/HANG" if (
                "timed out" in msg or "stalled" in msg or isinstance(exc.cause, (TimeoutError, socket.timeout))
            ) else "CRASH"
            summary = error_summary(base, "full", exc.cause, raw_path, STAGE_C_FULL_KEY_PREFIXES, trace_path)
            return kind, summary, ""
    else:
        try:
            out = eval_lua(base, source, timeout)
        except Exception as exc:
            raw_path = save_raw_output(
                "stage_c_full-error", "EXCEPTION: %r\n" % (exc,), raw_dir)
            msg = str(exc).lower()
            kind = "TIMEOUT/HANG" if (
                "timed out" in msg or isinstance(exc, (TimeoutError, socket.timeout))
            ) else "CRASH"
            summary = error_summary(base, "full", exc, raw_path, STAGE_C_FULL_KEY_PREFIXES)
            return kind, summary, ""
        raw_path = save_raw_output("stage_c_full", out, raw_dir)
    if trace:
        tlast = trace_last_line(trace_path)
        if tlast and "CASE_RESULT" not in out and not extract_result(out):
            # response came back but the device-side prints never reached the
            # body (e.g. truncated response): fall back to the last trace line.
            out = out + "\n" + tlast + "\n"
    if "status: error" in out:
        summary = diagnostic_summary(
            "stage=full lua_error", out, raw_path, STAGE_C_FULL_KEY_PREFIXES)
        return "FAIL", summary, extract_result(out) or "unknown"
    lines = [line.strip() for line in out.splitlines() if line.strip()]
    last = lines[-1] if lines else "no output"
    result_line = extract_result(out)
    tp = trace_path if trace else None
    if "CASE_RESULT STAGE_C_FULL ok=true" in out or "=== READY!" in out:
        summary = diagnostic_summary(
            result_line or last, out, raw_path, STAGE_C_FULL_KEY_PREFIXES)
        return "OK", _with_trace(summary, tp), last
    if "CASE_RESULT ALREADY_RUN" in out:
        summary = diagnostic_summary(
            "CASE_RESULT ALREADY_RUN", out, raw_path, STAGE_C_FULL_KEY_PREFIXES)
        return "ALREADY_SETUP", _with_trace(summary, tp), last
    important = [
        line for line in lines
        if "KAIHEN ERROR:" in line or "STOP:" in line or "FATAL:" in line
    ]
    summary = important[-1] if important else (result_line or last)
    summary = diagnostic_summary(summary, out, raw_path, STAGE_C_FULL_KEY_PREFIXES)
    return "FAIL", _with_trace(summary, tp), last


def run_stage_c_resume(base, wake_hold_ms=1, timeout=STAGE_C_FULL_TIMEOUT,
                       raw_dir=None, alias_bucket_start=1, trace=False, stall_timeout=None):
    """Continue Stage C on the SAME promoted process after a preflight OK."""
    source = build_stage_c_resume_lua(wake_hold_ms, alias_bucket_start, trace)
    if trace:
        out, trace_path, raw_path, exc = _traced_eval(
            base, source, timeout, raw_dir, "stage_c_resume", stall_timeout=stall_timeout)
        if exc is not None:
            msg = str(exc.cause).lower()
            kind = "TIMEOUT/HANG" if (
                "timed out" in msg or "stalled" in msg or isinstance(exc.cause, (TimeoutError, socket.timeout))
            ) else "CRASH"
            summary = error_summary(base, "resume", exc.cause, raw_path, STAGE_C_FULL_KEY_PREFIXES, trace_path)
            return kind, summary, ""
    else:
        try:
            out = eval_lua(base, source, timeout)
        except Exception as exc:
            raw_path = save_raw_output(
                "stage_c_resume-error", "EXCEPTION: %r\n" % (exc,), raw_dir)
            msg = str(exc).lower()
            kind = "TIMEOUT/HANG" if (
                "timed out" in msg or isinstance(exc, (TimeoutError, socket.timeout))
            ) else "CRASH"
            summary = error_summary(base, "resume", exc, raw_path, STAGE_C_FULL_KEY_PREFIXES)
            return kind, summary, ""
        raw_path = save_raw_output("stage_c_resume", out, raw_dir)
    if "status: error" in out:
        summary = diagnostic_summary(
            "stage=resume lua_error", out, raw_path, STAGE_C_FULL_KEY_PREFIXES)
        return "FAIL", summary, extract_result(out) or "unknown"
    lines = [line.strip() for line in out.splitlines() if line.strip()]
    last = lines[-1] if lines else "no output"
    result_line = extract_result(out)
    tp = trace_path if trace else None
    if "CASE_RESULT STAGE_C_RESUME ok=true" in out or "=== READY!" in out:
        summary = diagnostic_summary(
            result_line or last, out, raw_path, STAGE_C_FULL_KEY_PREFIXES)
        return "OK", _with_trace(summary, tp), last
    if "CASE_RESULT RESUME_NO_PROMOTED" in out:
        summary = diagnostic_summary(
            "CASE_RESULT RESUME_NO_PROMOTED", out, raw_path, STAGE_C_FULL_KEY_PREFIXES)
        return "ALREADY_SETUP", _with_trace(summary, tp), last
    important = [
        line for line in lines
        if "KAIHEN ERROR:" in line or "STOP:" in line or "FATAL:" in line
    ]
    summary = important[-1] if important else (result_line or last)
    summary = diagnostic_summary(summary, out, raw_path, STAGE_C_FULL_KEY_PREFIXES)
    return "FAIL", _with_trace(summary, tp), last


HARD_RESTART_MARKERS = (
    "STOP: retry unsafe",
    "STOP: cleanup failed",
    "STOP: state unverified",
    "STOP: Stage C failed",
    "STOP: promoted but Stage C did not complete",
    "cache readback unconfirmed",
    "Hard reboot required",
    "KAIHEN ERROR:",
)


def choose_restart(outcome, summary, stage_name):
    """Choose HOME for verified-safe failures; hard power for risky states."""
    text = summary or ""
    if outcome in ("TIMEOUT/HANG", "CRASH", "ALREADY_SETUP"):
        return "hard power 15s"
    if outcome == "OK" and stage_name in (
            "stage_b", "stage_c_preflight", "stage_c_full", "stage_c_resume"):
        return "hard power 15s"
    if any(marker in text for marker in HARD_RESTART_MARKERS):
        return "hard power 15s"
    if "STOP: max attempts" in text:
        return "HOME"
    return "hard power 15s"


def restart_instruction(mode):
    if mode == "HOME":
        return "press HOME to close the game, reopen Nora 2 and press Y ..."
    return "hard power off 15s, reboot, restart game and press Y ..."


def run_stages(base, stages, boot_prefix=""):
    last = ""
    for name, src, timeout in stages:
        try:
            out = eval_lua(base, boot_prefix + src, timeout)
        except Exception as exc:
            msg = str(exc).lower()
            kind = "TIMEOUT/HANG" if (
                "timed out" in msg or isinstance(exc, (TimeoutError, socket.timeout))
            ) else "CRASH"
            return kind, "stage=%s error=%s" % (name, type(exc).__name__), last
        if "status: error" in out:
            return "FAIL", "stage=%s lua_error=%s" % (name, extract_result(out) or "unknown"), last
        last = extract_result(out) or last
        if "CASE_RESULT ALREADY_SETUP" in out:
            return "ALREADY_SETUP", "stage=%s" % name, last
        if "CASE_RESULT " in out and ("FAIL" in last or "NO_" in last or "SKIP" in last):
            return "FAIL", last, last
        if name.startswith("alias_step") and "win=false" in last:
            return "MISS", last, last
    return "OK", last or "no result", last


def append_log(state, variable, stage, result, last_line, restart):
    subprocess.run([
        sys.executable, LOG_TEST,
        "--state", state, "--variable", variable, "--stage", stage,
        "--result", result, "--last-line", last_line, "--restart", restart,
    ], check=False)


def build_case(case, base):
    stages = []
    if case in ("stage_b", "stage_c_preflight", "stage_c_full"):
        return stages
    if case == "alias_two":
        stages.append(("setup", CLEAN_SETUP_LUA, 45))
        stages.append(("precheck", ALIAS_PRECHECK_LUA, 20))
        for idx in (1, 2):
            src = "_G.N2_STEP_IDX = %d\n" % idx + ALIAS_STEP_LUA
            stages.append(("alias_step%d" % idx, src, 45))
    elif case == "abort_three":
        stages.append(("setup", CLEAN_SETUP_LUA, 45))
        for idx in (1, 2, 3):
            src = "_G.N2_ROUND = %d\n" % idx + ABORT_WAVE_LUA
            stages.append(("abort_round%d" % idx, src, 45))
    elif case == "abort_no_snapshot":
        stages.append(("setup", CLEAN_SETUP_LUA, 45))
        for idx in (1, 2, 3):
            src = "_G.N2_ROUND = %d\n_G.N2_RESET_MODE = 'no_snapshot'\n" % idx + ABORT_WAVE_LUA
            stages.append(("abort_round%d" % idx, src, 45))
    elif case == "abort_no_gate_memset":
        stages.append(("setup", CLEAN_SETUP_LUA, 45))
        for idx in (1, 2, 3):
            src = "_G.N2_ROUND = %d\n_G.N2_RESET_MODE = 'no_gate_memset'\n" % idx + ABORT_WAVE_LUA
            stages.append(("abort_round%d" % idx, src, 45))
    elif case == "thread_stress":
        for idx in (1, 2, 3, 4, 5, 6):
            src = "_G.N2_THREAD_ROUND = %d\n" % idx + THREAD_STRESS_ROUND_LUA
            stages.append(("thread_round%d" % idx, src, 60))
    elif case == "phased_abort":
        stages.append(("setup", CLEAN_SETUP_LUA, 45))
        for idx in (1, 2, 3):
            stages.append(("arm%d" % idx, "_G.N2_ROUND = %d\n" % idx + PHASED_ARM_LUA, 45))
            stages.append(("signal%d" % idx, PHASED_SIGNAL_LUA, 45))
            stages.append(("join%d" % idx, PHASED_JOIN_LUA, 45))
    elif case == "setup_wave1":
        stages.append(("setup", CLEAN_SETUP_LUA, 45))
        stages.append(("abort_round1", "_G.N2_ROUND = 1\n" + ABORT_WAVE_LUA, 45))
    else:
        raise ValueError("unknown case: %s" % case)
    return stages


def wait_for_up(base, timeout=300):
    t0 = time.time()
    while time.time() - t0 < timeout:
        if http_get(base):
            return True
        time.sleep(0.5)
    return False


def wait_for_down(base, timeout=30):
    t0 = time.time()
    while time.time() - t0 < timeout:
        if not http_get(base, timeout=1.0):
            return True
        time.sleep(0.5)
    return False


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("host")
    ap.add_argument("--port", default="8080")
    ap.add_argument("--case", default="alias_two", choices=[
        "stage_b", "stage_c_preflight", "stage_c_full", "alias_two", "abort_three",
        "abort_no_snapshot", "abort_no_gate_memset", "thread_stress", "phased_abort",
        "setup_wave1"])
    ap.add_argument("--cases", default="", help="comma-separated case list to rotate across boots")
    ap.add_argument("--boots", type=int, default=1, help="number of boots to run (0 = infinite)")
    ap.add_argument("--pin-session", choices=["split", "shared"], default="split",
                    help="use an independent fsp-srv session for pin (split) or reuse root (shared)")
    ap.add_argument("--thread-priority", type=int, default=0,
                    help="nn::os user priority to set before StartThread (official main uses 16)")
    ap.add_argument("--hole-read-size", type=lambda v: int(v, 0), default=0xE0000,
                    help="IStorage hole read length in bytes (current default 0xE0000)")
    ap.add_argument("--verify-unmap", choices=["auto", "on", "off"], default="auto",
                    help="verify alias stack mappings disappear after WaitThread")
    ap.add_argument("--wake-hold-ms", type=int, default=1,
                    help="stage_c_full bootstrap wake hold budget in ms (0..1000, default 1)")
    ap.add_argument("--alias-bucket-start", type=int, default=1, choices=(1, 2, 3, 4, 5),
                    help="start alias bucket index 1..5 (default 1; 3 = 0x1450000)")
    ap.add_argument("--attempts", type=int, default=1,
                    help="stage_c_full M.run maxAttempts (1..10, default 1). Same-boot retry "
                         "after a verified-safe cleanup, like the press-A delivery path; "
                         "2026-12-20 user-approved for Stage C validation rounds only")
    ap.add_argument("--stage-c-preflight-timeout", type=float,
                    default=STAGE_C_PREFLIGHT_TIMEOUT,
                    help="stage_c_preflight /eval timeout in seconds (default 240)")
    ap.add_argument("--stage-c-full-timeout", type=float, default=STAGE_C_FULL_TIMEOUT,
                    help="stage_c_full /eval timeout in seconds (default 600)")
    ap.add_argument("--resume-after-preflight", choices=("on", "off"), default="on",
                    help="after stage_c_preflight OK, continue Stage C on the same "
                         "promoted process instead of hard-powering the winning boot (default on)")
    ap.add_argument("--raw-dir", default=RAW_LOG_DIR,
                    help="directory for full /eval responses (default: port/build/raw_logs)")
    ap.add_argument("--trace", choices=("on", "off"), default="on",
                    help="stream '@T ' trace lines over the /eval connection into "
                         "raw_logs/<stamp>-<case>-trace.txt while the device runs "
                         "(default on; use --trace off for the plain urllib path)")
    ap.add_argument("--trace-stall-timeout", type=float, default=TRACE_STALL_TIMEOUT,
                    help="with --trace on: abort a stage_c_full/stage_c_resume /eval when "
                         "no trace byte arrives for this many seconds (default %d)" % int(TRACE_STALL_TIMEOUT))
    args = ap.parse_args()
    if args.thread_priority < 0 or args.thread_priority > 63:
        ap.error("--thread-priority must be in 0..63")
    if args.hole_read_size < 0x1000 or args.hole_read_size > 0x180000:
        ap.error("--hole-read-size must be in 0x1000..0x180000")
    if args.wake_hold_ms < 0 or args.wake_hold_ms > 1000:
        ap.error("--wake-hold-ms must be in 0..1000")
    if args.attempts < 1 or args.attempts > 10:
        ap.error("--attempts must be in 1..10")
    if args.stage_c_preflight_timeout <= 0:
        ap.error("--stage-c-preflight-timeout must be positive")
    if args.stage_c_full_timeout <= 0:
        ap.error("--stage-c-full-timeout must be positive")
    base = "http://%s:%s" % (args.host, args.port)
    if args.cases:
        case_list = [c.strip() for c in args.cases.split(",") if c.strip()]
        for c in case_list:
            if c not in ("stage_b", "stage_c_preflight", "stage_c_full"):
                build_case(c, base)
    else:
        case_list = [args.case]
    if not case_list:
        ap.error("--cases must contain at least one case")
    done = 0
    while args.boots == 0 or done < args.boots:
        case_name = case_list[done % len(case_list)]
        stages = build_case(case_name, base)
        print("[watch] waiting for console HTTP ...", flush=True)
        if not wait_for_up(base):
            print("[watch] timeout waiting for HTTP", flush=True)
            return 2
        print("[watch] console up at %s" % datetime.datetime.now().strftime("%H:%M:%S"), flush=True)
        verify_unmap = args.verify_unmap == "on" or (
            args.verify_unmap == "auto" and case_name in ("thread_stress", "phased_abort")
        )
        trace_on = args.trace == "on"
        if case_name == "stage_b":
            outcome, summary, last = run_stage_b(base, raw_dir=args.raw_dir, trace=trace_on)
            print("[watch] attempt case=stage_b: %s | %s" % (outcome, summary), flush=True)
            variable = (
                "case=stage_b, max_attempts=1, skip_kaihen=yes, pin_session=split, "
                "thread_priority=0, hole=0xC0000, verify_unmap=yes, skip_alias_health=yes"
            )
            restart_mode = choose_restart(outcome, summary, "stage_b")
            append_log("fresh boot (watcher)", variable, "stage_b", summary,
                       last or "unknown", restart_mode)
            done += 1
            if args.boots != 0 and done >= args.boots:
                break
            print("[watch] " + restart_instruction(restart_mode), flush=True)
            if not wait_for_down(base, timeout=120):
                print("[watch] server did not go down within 120s; stop to avoid rerunning on same boot", flush=True)
                return 2
            time.sleep(0.5)
            continue
        if case_name == "stage_c_preflight":
            outcome, summary, last = run_stage_c_preflight(
                base, timeout=args.stage_c_preflight_timeout, raw_dir=args.raw_dir,
                alias_bucket_start=args.alias_bucket_start, trace=trace_on)
            print("[watch] attempt case=stage_c_preflight: %s | %s" % (outcome, summary), flush=True)
            variable = (
                "case=stage_c_preflight, max_attempts=1, skip_kaihen=no, "
                "alias_bucket_start=%d, pin_session=split, thread_priority=0, "
                "hole=0xC0000, verify_unmap=yes, skip_alias_health=yes"
            ) % args.alias_bucket_start
            if outcome == "OK" and args.resume_after_preflight == "on":
                # Do not throw away the rare Stage B pass: continue Stage C on
                # the promoted process in the same boot.
                append_log("fresh boot (watcher)", variable, "stage_c_preflight", summary,
                           last or "unknown", "no")
                print("[watch] preflight OK -> resume full Stage C on same promoted process", flush=True)
                r_outcome, r_summary, r_last = run_stage_c_resume(
                    base, wake_hold_ms=args.wake_hold_ms,
                    timeout=args.stage_c_full_timeout, raw_dir=args.raw_dir,
                    alias_bucket_start=args.alias_bucket_start, trace=trace_on,
                    stall_timeout=args.trace_stall_timeout)
                print("[watch] attempt case=stage_c_resume: %s | %s" % (r_outcome, r_summary), flush=True)
                _print_trace_tail(r_summary)
                r_variable = (
                    "case=stage_c_resume (same promoted process after preflight OK), "
                    "S2_KH_ALLOW_CHAIN=true, S2_KH_WAKE_HOLD_MS=%d, "
                    "alias_bucket_start=%d"
                ) % (args.wake_hold_ms, args.alias_bucket_start)
                restart_mode = choose_restart(r_outcome, r_summary, "stage_c_resume")
                append_log("same boot after preflight OK", r_variable, "stage_c_resume",
                           r_summary, r_last or "unknown", restart_mode)
            else:
                restart_mode = choose_restart(outcome, summary, "stage_c_preflight")
                append_log("fresh boot (watcher)", variable, "stage_c_preflight", summary,
                           last or "unknown", restart_mode)
            done += 1
            if args.boots != 0 and done >= args.boots:
                break
            print("[watch] " + restart_instruction(restart_mode), flush=True)
            if not wait_for_down(base, timeout=120):
                print("[watch] server did not go down within 120s; stop to avoid rerunning on same boot", flush=True)
                return 2
            time.sleep(0.5)
            continue
        if case_name == "stage_c_full":
            outcome, summary, last = run_stage_c_full(
                base, wake_hold_ms=args.wake_hold_ms,
                timeout=args.stage_c_full_timeout, raw_dir=args.raw_dir,
                alias_bucket_start=args.alias_bucket_start, trace=trace_on,
                stall_timeout=args.trace_stall_timeout,
                max_attempts=args.attempts)
            print("[watch] attempt case=stage_c_full: %s | %s" % (outcome, summary), flush=True)
            _print_trace_tail(summary)
            variable = (
                "case=stage_c_full, max_attempts=%d, skip_kaihen=no, "
                "S2_KH_ALLOW_CHAIN=true, S2_KH_WAKE_HOLD_MS=%d, "
                "alias_bucket_start=%d, "
                "pin_session=split, thread_priority=0, hole=0xC0000, "
                "verify_unmap=yes, skip_alias_health=yes, skip_period_probe=yes, skip_alias_requal=yes"
            ) % (args.attempts, args.wake_hold_ms, args.alias_bucket_start)
            restart_mode = choose_restart(outcome, summary, "stage_c_full")
            append_log("fresh boot (watcher)", variable, "stage_c_full", summary,
                       last or "unknown", restart_mode)
            done += 1
            if args.boots != 0 and done >= args.boots:
                break
            print("[watch] " + restart_instruction(restart_mode), flush=True)
            if not wait_for_down(base, timeout=120):
                print("[watch] server did not go down within 120s; stop to avoid rerunning on same boot", flush=True)
                return 2
            time.sleep(0.5)
            continue
        boot_prefix = (
            "_G.S2_USE_PIN_SESSION = %s\n"
            "_G.S2_THREAD_PRIORITY = %d\n"
            "_G.S2_VERIFY_THREAD_UNMAP = %s\n"
            "_G.S2_HOLE_READ_SIZE = 0x%X\n"
        ) % (
            "true" if args.pin_session == "split" else "false",
            args.thread_priority,
            "true" if verify_unmap else "false",
            args.hole_read_size,
        )
        outcome, summary, last = run_stages(base, stages, boot_prefix)
        print("[watch] attempt case=%s: %s | %s" % (case_name, outcome, summary), flush=True)
        if outcome == "ALREADY_SETUP":
            print("[watch] process already set up; waiting for a fresh boot ...", flush=True)
            if not wait_for_down(base, timeout=120):
                print("[watch] server did not go down; restart the game and rerun", flush=True)
                return 2
            time.sleep(0.5)
            continue
        variable = "case=%s, pin_session=%s, thread_priority=%d, hole=0x%X, verify_unmap=%s" % (
            case_name, args.pin_session, args.thread_priority, args.hole_read_size,
            "yes" if verify_unmap else "no"
        )
        append_log("fresh boot (watcher)", variable, case_name, summary, last or "unknown", "HOME")
        done += 1
        if args.boots != 0 and done >= args.boots:
            break
        print("[watch] restart game and press Y for next boot ...", flush=True)
        if not wait_for_down(base, timeout=120):
            print("[watch] server did not go down within 120s; stop to avoid rerunning on same boot", flush=True)
            return 2
        time.sleep(0.5)
    return 0


if __name__ == "__main__":
    sys.exit(main())
