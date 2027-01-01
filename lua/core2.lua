-- core2.lua — Safe Bootstrap Wrapper for Nora 2 (save:/core2.lua)
-- Preserves stock save:/core.lua, save:/inject.iet, save:/inject.lua, and save:/http.lua.
-- Holding '-' (MINUS, key 114) at the launcher menu skips core2.lua and enters Recovery Mode.
-- Pressing 'Y' (key 113) starts the stock HTTP server on port 8080.
-- Pressing 'A' launches save:/exploita2.lua -> save:/s2_main.lua.

if not _G.n2h then
    local f = io.open("save:/core.lua", "rb")
    if f then
        f:close()
        dofile("save:/core.lua")
    else
        dofile("save:/ax_core.lua")
    end
end

if _G.e then
    package.path = "save:/?.lua;save:/lib/?.lua"
else
    package.path = "save:/?.lua;save:/lib/?.lua;./?.lua;" .. (package.path or "")
end

local is_minus = (_G.n2h_was_recovery == true)
local is_y     = false
if _G.e and type(_G.e.isDown) == "function" then
    local ok1, m = pcall(_G.e.isDown, _G.e, 114) -- KEYS.MINUS
    if ok1 and m then is_minus = true end
    local ok2, y = pcall(_G.e.isDown, _G.e, 113) -- KEYS.Y
    if ok2 and y then is_y = true end
end

if not is_minus and not is_y and _G.S2_AUTORUN_ON_CORE2 == true then
    _G.__s2_ran_from_core2 = true
    -- Delivery configuration (round 18): same opt-ins/parameters as the
    -- verified /eval stage_c_full path (boot_watch.py STAGE_C_FULL_LUA).
    _G.S2_HOLE_READ_SIZE = 0xC0000
    _G.S2_USE_PIN_SESSION = true
    _G.S2_VERIFY_THREAD_UNMAP = true
    _G.S2_SKIP_ALIAS_HEALTH = true
    _G.S2_QUIET_THREAD_LOG = true
    _G.S2_KH_ALLOW_CHAIN = true
    _G.S2_KH_WAKE_HOLD_MS = 1
    _G.S2_ALIAS_BUCKET_START = 1
    _G.S2_EW_DIAG = true
    -- Accelerated promote (v1.1.0, same as exploita.lua): skip the
    -- always-failing 0x28000 bucket probe (4 waves) and the post-discovery
    -- alias reinstall (6 waves); both fall back to the original path on mismatch.
    _G.S2_SKIP_PERIOD_PROBE = true
    _G.S2_SKIP_ALIAS_REQUAL = true
    -- Phase 2 (CivSwitchFS 1.7.0 deterministic wave engine, v1.2.0 modules):
    -- deterministic shot (aim 0x1670, 4 guards), shot loop (readback verdict)
    -- and the log-only regime gate; validated on Y-mode /eval round 2.5.
    _G.S2_DET_WAVE = true
    _G.S2_SHOT_LOOP = true
    _G.S2_SHOT_RUNG = 1
    _G.S2_REGIME_GATE = true
    -- Discovery groom rounds (v1.3.1): combined-1/combined-2 never changed a block
    -- in 44 rounds of the 2026-12-21 nora2_run.log; blind discovery runs only
    -- initial-release + combined-0 (2 snapshots / ~2.6 s instead of 4 / ~6.8 s).
    -- Validated on Y-mode /eval rounds 2026-12-21 19:55 / 19:58 (READY).
    _G.S2_GROOM_ROUNDS = 1
    _G.S2_CURRENT_STAGE = "full"
    -- v1.4.0: same v1.4.0 block as exploita.lua (Civ-Autoloader v1.7.8 + kaiHEN 1.0.0).
    _G.S2_BASE_ATTEMPTS = 16
    _G.S2_MAX_COPY_WAVES_PER_STEP = 6
    _G.S2_BLIND_RESWEEP = 1
    _G.S2_REGIME_GATE_ENFORCE = true
    _G.S2_KH_FAST_POLL = true
    _G.S2_KH_WAKE_GATE_HOLD_MS = 12
    _G.S2_KH_HANDOFF_WAIT_MS = 1500
    _G.S2_KH_SD_EVIDENCE = false
    _G.S2_KH_PRECOMMIT_SAVE = true
    _G.S2_DONOR_FAST_CACHE = true
    _G.S2_KH_CLEAN_RETIRE = true
    _G.S2_KH_CLEAN_EXIT = true
    _G.S2_IPC_FAST = true
    _G.S2_FAST_READ = true
    _G.S2_WAVE_READ_BATCH = true
    _G.S2_KH_READ_FAST = true
    _G.S2_FIRST_WAVE_SETTLE_MS = 0
    _G.S2_AUTORUN_MAIN = true
    local ok, err = xpcall(function()
        dofile("save:/s2_main.lua")
    end, function(e) return tostring(e) end)
    if not ok then
        print("core2 error: " .. tostring(err))
    end
end
