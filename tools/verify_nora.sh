#!/bin/sh
set -eu

LUA_BIN="${LUA_BIN:-$HOME/.local/bin/lua5.1}"
PYTHON_BIN="${PYTHON_BIN:-python3}"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

echo "Using Lua: $LUA_BIN"
"$LUA_BIN" -v
echo
cd "$ROOT/lua"
"$LUA_BIN" "$SCRIPT_DIR/verify_nora_offline.lua"
"$LUA_BIN" "$SCRIPT_DIR/test_s2_aim.lua"
"$LUA_BIN" "$SCRIPT_DIR/test_s2_det.lua"
"$LUA_BIN" "$SCRIPT_DIR/test_combined_leak.lua"
"$LUA_BIN" "$SCRIPT_DIR/test_fast_read.lua"
"$LUA_BIN" "$SCRIPT_DIR/test_wave_read_batch.lua"
"$LUA_BIN" "$SCRIPT_DIR/test_kh_read_fast.lua"
"$LUA_BIN" "$SCRIPT_DIR/test_bootstrap_monitor.lua"
"$LUA_BIN" "$SCRIPT_DIR/test_log_rotation.lua"
"$LUA_BIN" "$SCRIPT_DIR/test_v140_upgrades.lua"
"$PYTHON_BIN" "$SCRIPT_DIR/test_boot_watch.py"
