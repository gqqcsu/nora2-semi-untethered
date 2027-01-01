-- test_v140_upgrades.lua — offline unit/equivalence tests for the v1.4.0
-- changes (Civ-Autoloader v1.7.8-beta reliability/speed + kaiHEN 1.0.0):
--   1. fnv1a32_hex known vectors (cross-checked against Python).
--   2. clean_exit_precheck_pure positive + rejection cases (signature,
--      g_Interfaces slot, SelfController pointer, vtable+0x20 slot).
--   3. regime_gate_run freshness enforce switch (default off = log-only).
--   4. M.base_attempts() override + classify_stage_c_failure wording classes.
--   5. install_address_header commit-not-confirmed hard stop + latch (never
--      rewrites dirty data after a non-zero Commit), max waves override.
--   6. release_neighbors_and_find_pointers blind resweep (default off; on
--      retries without waves and finds candidates from a later sweep).

package.path = "./?.lua;" .. (package.path or "")

local P = require("s2_prim")
local KH = require("s2_kaihen")
local RACE = require("s2_race")
local PROMOTE = require("s2_promote")
local MAIN = require("s2_main")

local passed = 0
local function check(name, cond, extra)
    if cond then
        passed = passed + 1
        io.write("OK  " .. name .. "\n")
    else
        io.write("FAIL " .. name .. (extra and (" -- " .. tostring(extra)) or "") .. "\n")
        os.exit(1)
    end
end

-- 1. FNV-1a
check("fnv1a32 vectors",
    KH.fnv1a32_hex("") == "811c9dc5" and
    KH.fnv1a32_hex("a") == "e40c292c" and
    KH.fnv1a32_hex("foobar") == "bf9cf968" and
    KH.fnv1a32_hex("abc") == "1a47e90b" and
    KH.fnv1a32_hex("123456789") == "bb86b11c" and
    KH.fnv1a32_hex("kaihen 1.0.0") == "a9d563c8")

-- 2. Clean exit precheck (pure memory model)
do
    local sdk = 0x40000000
    local mem = {}
    local function u64w(v)
        return string.char(
            v % 256, math.floor(v / 256) % 256, math.floor(v / 65536) % 256,
            math.floor(v / 16777216) % 256, 0, 0, 0, 0)
    end
    local function put(addr, bytes)
        for i = 1, #bytes do mem[addr + i - 1] = bytes:sub(i, i) end
    end
    local function read_bytes(addr, n)
        local t = {}
        for i = 0, n - 1 do t[#t + 1] = mem[addr + i] or "\0" end
        return table.concat(t)
    end
    local function read_u64(addr)
        local b = read_bytes(addr, 8)
        return P.u64(b, 0)
    end
    local function setup_good()
        mem = {}
        put(sdk + KH.CLEAN_EXIT_OFFSETS.exit_application, P.unhex(KH.CLEAN_EXIT_OFFSETS.exit_app_sig))
        put(sdk + KH.CLEAN_EXIT_OFFSETS.exit_wrapper, P.unhex(KH.CLEAN_EXIT_OFFSETS.exit_wrap_sig))
        local gint = sdk + 0x1800000
        local selfp = sdk + 0x1900000
        local vptr = sdk + 0x100000
        put(sdk + KH.CLEAN_EXIT_OFFSETS.interfaces_slot, u64w(gint))
        put(gint + KH.CLEAN_EXIT_OFFSETS.self_offset, u64w(selfp))
        put(selfp, u64w(vptr))
        put(vptr + 0x20, u64w(sdk + KH.CLEAN_EXIT_OFFSETS.exit_wrapper))
        return gint, selfp, vptr
    end

    setup_good()
    local ok, self_ptr, exit_fn = KH.clean_exit_precheck_pure(sdk, read_bytes, read_u64)
    check("clean exit precheck: valid layout passes", ok == true and
        self_ptr == sdk + 0x1900000 and exit_fn == sdk + 0xF1260)

    setup_good()
    put(sdk + KH.CLEAN_EXIT_OFFSETS.exit_application, "BAD!")
    check("clean exit precheck: ExitApplication signature mismatch rejected",
        select(1, KH.clean_exit_precheck_pure(sdk, read_bytes, read_u64)) == false)

    setup_good()
    put(sdk + KH.CLEAN_EXIT_OFFSETS.exit_wrapper, "BAD!")
    check("clean exit precheck: Exit wrapper signature mismatch rejected",
        select(1, KH.clean_exit_precheck_pure(sdk, read_bytes, read_u64)) == false)

    setup_good()
    put(sdk + KH.CLEAN_EXIT_OFFSETS.interfaces_slot, u64w(0))
    check("clean exit precheck: nil g_Interfaces rejected",
        select(1, KH.clean_exit_precheck_pure(sdk, read_bytes, read_u64)) == false)

    local gint = select(1, setup_good())
    put(gint + KH.CLEAN_EXIT_OFFSETS.self_offset, u64w(0))
    check("clean exit precheck: nil selfController rejected",
        select(1, KH.clean_exit_precheck_pure(sdk, read_bytes, read_u64)) == false)

    local _, selfp, vptr = setup_good()
    put(vptr + 0x20, u64w(sdk + 0x1E7010)) -- points to ExitApplication instead
    check("clean exit precheck: vtable+0x20 must be Exit wrapper (not ExitApplication)",
        select(1, KH.clean_exit_precheck_pure(sdk, read_bytes, read_u64)) == false)

    check("clean exit precheck: implausible sdk rejected",
        select(1, KH.clean_exit_precheck_pure(0x100, read_bytes, read_u64)) == false)
end

-- 3. Regime gate enforce
do
    local function make_env(level)
        local env = {logs = {}}
        env.rt = {
            alloc_page = function() return 0x5000 end,
            free_raw = function() end,
            close_handle = function() end,
        }
        env.fs = {
            open_fsp_session = function() return 0x77 end,
            read_allocation_counters = function()
                local t = {}
                for i = 1, 16 do t[i] = 0 end
                t[4] = level
                return t
            end,
        }
        env.log = function(m) env.logs[#env.logs + 1] = m end
        return env
    end
    _G.S2_REGIME_GATE = true
    _G.S2_REGIME_GATE_ENFORCE = nil
    local env = make_env(0x5c000)
    local r = RACE.regime_gate_run(env.rt, env.fs, env.log)
    check("regime enforce: default off keeps log-only above-band pass", r.ok == true and r.level == 0x5c000)

    _G.S2_REGIME_GATE_ENFORCE = true
    env = make_env(0x5c000)
    r = RACE.regime_gate_run(env.rt, env.fs, env.log)
    check("regime enforce: above-band level refused when on",
        r.ok == false and r.enforceBlocked == true and env.logs[#env.logs]:find("Hard power off 15s", 1, true) ~= nil)

    env = make_env(0x4000)
    r = RACE.regime_gate_run(env.rt, env.fs, env.log)
    check("regime enforce: fresh 0x4000 allowed", r.ok == true and r.level == 0x4000)
    _G.S2_REGIME_GATE_ENFORCE = nil
    _G.S2_REGIME_GATE = nil
end

-- 4. base_attempts & failure classifier
do
    _G.S2_BASE_ATTEMPTS = nil
    check("base_attempts default 10", MAIN.base_attempts() == 10)
    _G.S2_BASE_ATTEMPTS = 16
    check("base_attempts override 16", MAIN.base_attempts() == 16)
    _G.S2_BASE_ATTEMPTS = 0
    check("base_attempts rejects 0 -> 10", MAIN.base_attempts() == 10)
    _G.S2_BASE_ATTEMPTS = nil

    local c1, p1 = MAIN.classify_stage_c_failure("KH: bootstrap failed op=7 rc=0x1759")
    local c2, p2 = MAIN.classify_stage_c_failure("KH: required SD files missing: /kaihen/bin/ro/main")
    local c3, p3 = MAIN.classify_stage_c_failure("KH: watch deadline op=7 res=0x0 elapsed=20000ms")
    check("stage C failure classifier classes",
        c1 == "bootstrap" and p1 == true and
        c2 == "sd-files" and p2 == false and
        c3 == "bootstrap-timeout" and p3 == true)
end

-- 5. install_address_header commit-not-confirmed stop + latch + wave override
do
    -- Run install_address_header with mocked RACE helpers.
    local function run_header(commit_rc, max_waves_override)
        local waves = 0
        local dirty_writes = 0
        local state = {workerStateSafe = true, pinFirstWaveQualified = true}
        local setup = {handles = {savedHandle = 1}, dirtyFilePath = "/tmp/dirty", pinPkt = 0x100, pinStr200 = "p",
            gates = {groupSessionSlot = 0x200, triggerHandleSlot = 0x300}, REQ = {}}
        for i = 1, 13 do setup.REQ[i] = 0x400 + i * 0x10 end
        local rt = {
            wr = function() end, wr_u32 = function() end, close_handle = function() end,
            alloc_page = function() return 0x9000 end, memset = function() end,
            now_ms = function() return waves * 100 end,
        }
        local fs = {
            write_dirty_data = function() dirty_writes = dirty_writes + 1; return true end,
            open_reservation_group = function() return {ok = true, outer = 1, session = 2} end,
            close_reservation_group = function() end,
        }
        -- Hook into s2_race module table (s2_wave calls M.* on RACE itself).
        local orig_reset = RACE.reset_wave_state
        local orig_payload = RACE.configure_payload
        local orig_exec = RACE.execute_wave
        local orig_analyze = RACE.analyze_wave
        local orig_stop = _G.S2_MAX_COPY_WAVES_PER_STEP
        RACE.reset_wave_state = function() end
        RACE.configure_payload = function() return true end
        RACE.execute_wave = function() waves = waves + 1; return {created = 11, joined = 11, workerStateSafe = true} end
        RACE.analyze_wave = function()
            return {window = false, commitResult = commit_rc, preReleaseUsed = 100,
                shape = 8, overlapCount = 8, changedPaths = {}, triggerCanonical = 0x2eec02,
                triggerAborted = false, releaseWasSent = true}
        end
        _G.S2_MAX_COPY_WAVES_PER_STEP = max_waves_override
        local cfg = {DET_SHOT = true, MAX_COPY_WAVES_PER_STEP = 3, FIELD_MINIMUM_CACHE_HELD = 0x600,
            ALIAS_OFFSET = 0x14A0000, COPY_BATCHES = 1}
        local ok_call, res = pcall(RACE.install_address_header, rt, fs, setup, cfg, state,
            {0, 0, 0, 0, 0, 0, 0}, "test", function() end, nil, 1)
        -- Restore
        RACE.reset_wave_state = orig_reset
        RACE.configure_payload = orig_payload
        RACE.execute_wave = orig_exec
        RACE.analyze_wave = orig_analyze
        _G.S2_MAX_COPY_WAVES_PER_STEP = orig_stop
        if not ok_call then error(res) end
        return res, waves, dirty_writes, state
    end

    local res0, w0, dw0, st0 = run_header(0, nil)
    check("header waves: commit=0 normal failure respects default 3 waves",
        res0.ok == false and w0 == 3 and dw0 == 3 and st0.copyCommitUnconfirmed ~= true,
        string.format("ok=%s waves=%d dirty=%d", tostring(res0.ok), w0, dw0))

    local res6, w6, dw6 = run_header(0, 6)
    check("header waves: S2_MAX_COPY_WAVES_PER_STEP=6 override works",
        res6.ok == false and w6 == 6 and dw6 == 6 and res6.failureReason == "copy-step-failed")

    local resC, wC, dwC, stC = run_header(0x2EEC02, 6)
    check("header commit!=0 stops after 1st wave and latches",
        resC.ok == false and resC.failureReason == "commit-not-confirmed" and
        wC == 1 and dwC == 1 and stC.copyCommitUnconfirmed == true)

    -- Second call on same campaign_state must not write dirty or fire waves
    local blocked = RACE.install_address_header({}, {}, {}, {}, stC, {0}, "again", function() end)
    check("header latch blocks all subsequent install calls", blocked.ok == false and
        blocked.failureReason == "commit-not-confirmed-latched" and blocked.wavesTotal == 0)
end

-- 6. Blind resweep (default off, opt-in 1 sweep on 0 candidates)
do
    local next_addr = 0x20000000
    local mem = {}
    local function find_base(addr)
        for base, s in pairs(mem) do
            if addr >= base and addr < base + #s then return base, s end
        end
    end
    local function mk_rt()
        local rt = {}
        function rt.alloc_page(size)
            local base = next_addr
            next_addr = next_addr + math.ceil(size / 0x1000) * 0x1000
            mem[base] = string.rep("\0", size)
            return base
        end
        function rt.memset(addr, val, n)
            local base, s = find_base(addr)
            local off = addr - base
            mem[base] = s:sub(1, off) .. string.rep(string.char(val % 256), n) .. s:sub(off + n + 1)
        end
        function rt.rd(addr, n)
            local base, s = find_base(addr)
            if not base then return nil end
            local off = addr - base
            return s:sub(off + 1, off + n)
        end
        return rt
    end

    local function run_discovery(resweep_val, resweep_hits)
        next_addr = 0x20000000
        mem = {}
        local prime = string.rep("P", 16)
        local reads = {}
        local snapshots = 0
        local config = {CONTROL_SIZE = 0x4000, CACHE_READ_SIZE = 0x20000,
            ALIAS_OFFSET = 0x14A0000, STORAGE_SIZE = 0x40000000}
        local fs = {}
        local before = prime .. string.rep("\0", config.CACHE_READ_SIZE - 16)
        function fs.ipc_storage_read(handle, offset, size, buf)
            if handle == 0x1111 then
                if size == 16 then
                    mem[buf] = prime .. string.rep("\0", #mem[buf] - 16)
                    return {error = 0, transport = 0}
                end
                snapshots = snapshots + 1
                reads[#reads + 1] = size
                -- Odd snapshots are "before": prime only.
                -- Even snapshots are "after": inject ptr only on sweep #3+ if resweep_hits.
                local data = before
                local sweep_idx = math.floor((snapshots + 1) / 2)
                if snapshots % 2 == 0 and (sweep_idx >= 3 and resweep_hits or sweep_idx == 2 and resweep_hits == "sweep2") then
                    data = before:sub(1, 0x5008) .. P.u64s(0x1571CB4000) .. before:sub(0x5011)
                end
                mem[buf] = data .. string.rep("\0", #mem[buf] - #data)
                return {error = 0, transport = 0}
            end
            return {error = 0, transport = 0}
        end
        fs.ipc_storage_invalidate = function() return 0 end
        local setup = {handles = {pinHandle = 0x2222, storageHandle = 0x4444, auxiliaryStorageHandle = 0x3333,
            leakOwners = {{handle = 0x2222, name = "pin"}}}}
        local alias_res = {candidateHandle = 0x1111, primeHex = P.hex(prime), aliasInstalled = true}
        local old = _G.S2_BLIND_RESWEEP
        local old_groom = _G.S2_GROOM_ROUNDS
        _G.S2_BLIND_RESWEEP = resweep_val
        _G.S2_GROOM_ROUNDS = 1
        local r = PROMOTE.release_neighbors_and_find_pointers(mk_rt(), fs, setup, config, alias_res, function() end)
        _G.S2_BLIND_RESWEEP = old
        _G.S2_GROOM_ROUNDS = old_groom
        return #r.pointerCandidates, snapshots, r.ok
    end

    local c_off, s_off = run_discovery(nil, true)
    check("blind resweep: default off runs only initial+combined-0 (0 candidates)",
        c_off == 0 and s_off == 4)
    local c_on, s_on = run_discovery(1, true)
    check("blind resweep: =1 runs one extra sweep without waves and finds candidate",
        c_on == 1 and s_on == 6)
    local c_zero, s_zero = run_discovery(1, false)
    check("blind resweep: still 0 candidates stays clean 0", c_zero == 0 and s_zero == 6)
end

-- 7. Regression: auto-close decision string in s2_kh_ro.lua must be
-- `(S2_KH_CLEAN_EXIT == true) and (S2_KH_NO_CLOSE ~= true)` (guard against
-- inverted `~= true` typo like v1.4.0 initial build that skipped press-A exit).
do
    local fh = assert(io.open("s2_kh_ro.lua", "rb"))
    local src = fh:read("*a"); fh:close()
    check("clean exit want_exit condition is not inverted",
        src:find("local want_exit = (_G.S2_KH_CLEAN_EXIT == true) and (_G.S2_KH_NO_CLOSE ~= true)", 1, true) ~= nil and
        src:find("S2_KH_AUTO_CLOSE_ALLOW", 1, true) == nil)

    -- Behavioral evaluation of the decision expression under all flag combos
    local function want_exit_eval(clean_exit, no_close)
        local _G_env = { S2_KH_CLEAN_EXIT = clean_exit, S2_KH_NO_CLOSE = no_close }
        local f = loadstring("local _G = ...; return (_G.S2_KH_CLEAN_EXIT == true) and (_G.S2_KH_NO_CLOSE ~= true)")
        return f(_G_env)
    end
    check("want_exit truth table",
        want_exit_eval(true, nil) == true and
        want_exit_eval(true, true) == false and
        want_exit_eval(nil, nil) == false and
        want_exit_eval(false, false) == false)

    local mh = assert(io.open("s2_main.lua", "rb"))
    local msrc = mh:read("*a"); mh:close()
    check("s2_main keeps synchronous M.run alive by forcing NO_CLOSE unless S2_KH_EVAL_CLOSE",
        msrc:find("if _G.S2_KH_EVAL_CLOSE ~= true then _G.S2_KH_NO_CLOSE = true end", 1, true) ~= nil and
        msrc:find("_G.S2_KH_NO_CLOSE = saved_no_close", 1, true) ~= nil)
end

io.write(string.format("ALL V1.4.0 UPGRADE TESTS PASSED (%d checks)\n", passed))
