-- test_wave_read_batch.lua — offline equivalence tests for the
-- _G.S2_WAVE_READ_BATCH candidate (default off).
--
-- 1. RACE.new_logical_reader: cached per-worker result block must return
--    exactly the same values as RACE.read_logical_result for every logical
--    index (values, SENTINEL cells, missing logical indices), with one
--    rt.rd per worker instead of one per lookup; workers without
--    proof.nativeCalls fall back to the per-lookup read.
-- 2. RACE.analyze_wave: flag off vs flag on over the same memory-backed
--    worker frames must produce identical results and logs while issuing
--    one rt.rd per launched worker and a single roleDoneFlags read.
-- 3. RACE.analyze_pin_wave: same equivalence on the pin mini wave.

package.path = "./?.lua;" .. (package.path or "")

local P = require("s2_prim")
local RACE = require("s2_race")

local function fail(msg)
    io.write("FAIL " .. msg .. "\n")
    os.exit(1)
end
local function check(name, cond, detail)
    if not cond then
        fail(name .. (detail and (" :: " .. tostring(detail)) or ""))
    end
end

-- ---------------------------------------------------------------------------
-- memory-backed mock rt
-- ---------------------------------------------------------------------------
local function new_rt()
    local regions = {}
    local stats = { rd = 0, rd_bytes = 0, rd_u8 = 0, last_n = 0, block = 0 }
    local rt = { stats = stats }
    function rt.set_region(addr, s)
        for i, r in ipairs(regions) do
            if r.addr == addr then r.s = s; return end
        end
        regions[#regions + 1] = { addr = addr, s = s }
    end
    function rt.rd(addr, n)
        stats.rd = stats.rd + 1
        stats.rd_bytes = stats.rd_bytes + (n or 0)
        stats.last_n = n or 0
        if type(addr) ~= "string" and n == 224 then stats.block = stats.block + 1 end
        if type(addr) == "string" then return addr end
        for _, r in ipairs(regions) do
            if addr >= r.addr and addr < r.addr + #r.s then
                local off = addr - r.addr
                local out = r.s:sub(off + 1, off + n)
                if #out < n then out = out .. string.rep("\0", n - #out) end
                return out
            end
        end
        return string.rep("\0", n)
    end
    function rt.rd_u8(addr)
        stats.rd_u8 = stats.rd_u8 + 1
        for _, r in ipairs(regions) do
            if addr >= r.addr and addr < r.addr + #r.s then
                return string.byte(r.s, addr - r.addr + 1) or 0
            end
        end
        return 0
    end
    function rt.rd_u32(addr) return 0 end
    function rt.ticks_to_us(t) return t end
    function rt.close_handle(h) end
    return rt
end

-- Worker whose result cells live in mock memory exactly like a real frame:
-- (nativeCalls + 2) SENTINEL cells at resultsOffset, logical index li maps
-- to native cell li.
local function make_worker(rt, base, res, opts)
    opts = opts or {}
    local RS = opts.resultsOffset or 0x80
    local nc = opts.nativeCalls or 26
    local mem = string.rep("\0", 0x400)
    local blob = string.rep(P.SENTINEL_BYTES, nc + 2)
    mem = mem:sub(1, RS) .. blob .. mem:sub(RS + #blob + 1)
    for li, v in pairs(res) do
        local off = RS + li * 8
        mem = mem:sub(1, off) .. P.u64s(v) .. mem:sub(off + 9)
    end
    rt.set_region(base, mem)
    local lri = {}
    for li = 0, nc - 1 do lri[li + 1] = li end
    local proof = {
        resultsOffset = RS, nativeCalls = nc, logicalResultIndices = lri,
        resultOffset = RS + (nc - 1) * 8, bytes = #mem, mode = "offline",
    }
    if opts.no_native_calls then proof.nativeCalls = nil end
    return { base = base, send_li = opts.send_li or 7, proof = proof, res = res }
end

local function sorted_keys(t)
    local ks = {}
    for k in pairs(t or {}) do ks[#ks + 1] = tostring(k) end
    table.sort(ks)
    return ks
end

-- ---------------------------------------------------------------------------
-- 1. new_logical_reader equivalence + rd counts
-- ---------------------------------------------------------------------------
do
    local rt = new_rt()
    local res1 = { [0] = 0x1111, [1] = 0x2222, [3] = 0x3333, [4] = 0x4444, [5] = 0x5555 }
    local w1 = make_worker(rt, 0x100000, res1, { resultsOffset = 0x80, nativeCalls = 8 })
    local res2 = { [0] = 0, [2] = 0x100000000, [7] = 0x123456789A }
    local w2 = make_worker(rt, 0x200000, res2, { resultsOffset = 0xC0, nativeCalls = 12 })

    -- reference values from the original per-lookup reader
    local want1, want2 = {}, {}
    for li = -1, 10 do want1[li] = RACE.read_logical_result(rt, w1, li) end
    for li = -1, 14 do want2[li] = RACE.read_logical_result(rt, w2, li) end
    check("reader: sentinel cell is nil", want1[2] == nil and want1[6] == nil)
    check("reader: value cells", want1[0] == 0x1111 and want1[5] == 0x5555 and want2[7] == 0x123456789A)
    check("reader: missing logical index is nil", want1[-1] == nil and want1[8] == nil and want2[12] == nil)

    rt.stats.rd, rt.stats.rd_bytes, rt.stats.rd_u8 = 0, 0, 0
    local reader = RACE.new_logical_reader(rt)
    for li = -1, 10 do
        local got = reader(rt, w1, li)
        check("reader: w1 li=" .. li, got == want1[li], tostring(got) .. " vs " .. tostring(want1[li]))
    end
    check("reader: one block rd for all w1 lookups", rt.stats.rd == 1, rt.stats.rd)
    check("reader: block size is (nativeCalls+2)*8", rt.stats.last_n == (8 + 2) * 8, rt.stats.last_n)
    for li = -1, 14 do
        local got = reader(rt, w2, li)
        check("reader: w2 li=" .. li, got == want2[li], tostring(got) .. " vs " .. tostring(want2[li]))
    end
    check("reader: one block rd per worker", rt.stats.rd == 2, rt.stats.rd)
    check("reader: block size w2", rt.stats.last_n == (12 + 2) * 8, rt.stats.last_n)

    -- fallback when proof.nativeCalls is absent: per-lookup read
    local res3 = { [0] = 0x77, [1] = 0x88 }
    local w3 = make_worker(rt, 0x300000, res3, { nativeCalls = 8, no_native_calls = true })
    local want3 = {}
    for li = 0, 3 do want3[li] = RACE.read_logical_result(rt, w3, li) end
    rt.stats.rd = 0
    for li = 0, 3 do
        local got = reader(rt, w3, li)
        check("reader: fallback li=" .. li, got == want3[li], tostring(got) .. " vs " .. tostring(want3[li]))
    end
    check("reader: fallback reads per lookup", rt.stats.rd == 4, rt.stats.rd)
    print("NEW_LOGICAL_READER_TEST_PASS")
end

-- ---------------------------------------------------------------------------
-- 2. analyze_wave equivalence (det shot config, memory-backed workers)
-- ---------------------------------------------------------------------------
do
    local orig_parse = P.parse_response
    local save_det = _G.S2_DET_WAVE
    local save_rung = _G.S2_SHOT_RUNG
    local save_health = _G.S2_SKIP_ALIAS_HEALTH
    _G.S2_SKIP_ALIAS_HEALTH = nil
    _G.S2_DET_WAVE = true
    _G.S2_SHOT_RUNG = nil
    local cfg = RACE.create_config(1)
    _G.S2_DET_WAVE = save_det
    _G.S2_SHOT_RUNG = save_rung
    check("wave: det shot config", cfg.DET_SHOT == true and #cfg.WORKER_IDS == 10
        and #cfg.PROTECTED_ROLES >= 1)

    local function counters(c6)
        local t = {}
        for i = 1, 16 do t[i] = 0 end
        t[6] = c6
        return t
    end

    local function build_rt(opts)
        local rt = new_rt()
        local flags = {}
        for i = 1, 16 do flags[i] = 0 end
        for _, rid in ipairs(cfg.PROTECTED_ROLES) do flags[rid + 1] = 1 end
        if opts and opts.missing_flag then flags[opts.missing_flag + 1] = 0 end
        flags[16] = 1 -- outside protected range: must not be counted
        local fstr = {}
        for i = 1, 16 do fstr[i] = string.char(flags[i]) end
        rt.set_region(0x100, table.concat(fstr))
        return rt
    end

    local function build(opts)
        opts = opts or {}
        local spans = {
            [1] = {0, 2000}, [2] = {0, 1500}, [3] = {10, 1900}, [7] = {20, 1200},
            [8] = {30, 1300}, [9] = {40, 1350}, [10] = {5, 6}, [11] = {50, 1400},
            [12] = {60, 1450}, [13] = {1000, 1100},
        }
        if opts.spans then
            for i, sp in pairs(opts.spans) do spans[i] = sp end
        end
        local rt = build_rt(opts)
        local workers = {}
        for i = 1, 13 do
            local sp = spans[i]
            local w = { send_li = -1, res = {} }
            if sp then
                w.send_li = 7
                w.res[6] = sp[1]
                w.res[7] = 0
                if opts.missing and opts.missing[i] then
                    w.res[8] = nil
                else
                    w.res[8] = sp[2]
                end
            end
            workers[i] = make_worker(rt, 0x100000 + i * 0x1000, w.res,
                { send_li = w.send_li, resultsOffset = 0x80 + (i % 3) * 0x40, nativeCalls = 26 })
        end
        local w9 = workers[10]
        w9.res[1] = 0
        w9.res[3] = 0
        w9.res[5] = 0
        -- rewrite w9 memory with the extra cells
        make_worker(rt, 0x100000 + 10 * 0x1000, w9.res,
            { send_li = 7, resultsOffset = 0x80 + (10 % 3) * 0x40, nativeCalls = 26 })

        local parse_map = {
            pinpkt = { result = 0, moves = {}, copies = {} },
            clearpkt = { result = 0 },
            prepkt = { result = 0, data = string.rep("\0", 40) .. P.u64s(0x10000) },
            req1 = { result = 0 },
            req2 = { result = 0 },
            req3 = { result = 0x00320002 },
            req7 = { result = 0, data = P.u32s(1) },
            req8 = { result = 0x202 },
            req9 = { result = 0x202 },
            req11 = { result = 0x202 },
            req12 = { result = 0x202 },
            req13 = { result = 0x2eec02, data = P.u32s(1) },
        }
        local setup = {
            REQ = {}, gates = { sampledCompleted = 0x10, sampledEarlyHole = 0x20,
                spacingDecision = 0x30, roleDoneFlags = 0x100 },
            pinPkt = "pinpkt", clearPkt = "clearpkt", prePkt = "prepkt",
            handles = { rootSession = 0x10, savedHandle = 0x11 },
            canaryPath = "/canary",
            waveData = { workers = workers, pinLogicalIdx = 1, clearLogicalIdx = 3,
                preLogicalIdx = 5, roleDirect = {} },
        }
        for i = 1, 13 do setup.REQ[i] = "req" .. i end
        return rt, setup, parse_map
    end

    local function run(flag, opts)
        opts = opts or {}
        local rt, setup, parse_map = build(opts)
        local fs = {
            read_allocation_counters = function() return counters(100000) end,
            ipc_get_entry_type = function() return { transport = 0, result = 0, type = 1 } end,
        }
        local group = { reserved = 59, failures = {}, outer = 1,
            before = counters(100000), held = counters(0x10000 + 0x800) }
        local state = { pinFirstWaveQualified = true, pinHandle = 0x55 }
        local wave = { done = 10, joined = 10, signalResult = 0, timing = {} }
        P.parse_response = function(bytes)
            return parse_map[bytes] or { result = 0xFFFFFFFF }
        end
        if flag then _G.S2_WAVE_READ_BATCH = true else _G.S2_WAVE_READ_BATCH = nil end
        local ok, res = pcall(RACE.analyze_wave, rt, fs, setup, cfg, "cache-alias", wave,
            group, false, state)
        _G.S2_WAVE_READ_BATCH = nil
        P.parse_response = orig_parse
        return ok, res, rt.stats
    end

    local function sig(r)
        if type(r) ~= "table" then return tostring(r) end
        local rt_keys = sorted_keys(r.roleTimings)
        local rt_parts = {}
        for _, k in ipairs(rt_keys) do
            local e = r.roleTimings[k] or r.roleTimings[tonumber(k)]
            if type(e) == "table" then
                rt_parts[#rt_parts + 1] = string.format("%s:%.0f:%.0f:%.0f", k,
                    e.relStartUs or 0, e.relEndUs or 0, e.durationUs or 0)
            else
                rt_parts[#rt_parts + 1] = k .. "=" .. tostring(e)
            end
        end
        return table.concat({
            tostring(r.window), tostring(r.shape), tostring(r.overlapCount),
            tostring(r.expectedWorkers), tostring(r.marginUs), tostring(r.marginSpan),
            table.concat(r.changedPaths or {}, ","), table.concat(r.rejections or {}, ","),
            tostring(r.preReleaseUsed), tostring(r.canaryResult), tostring(r.canaryType),
            tostring(r.triggerResult), tostring(r.triggerCanonical), tostring(r.triggerAborted),
            tostring(r.canaryFlipped), tostring(r.extentQualified), tostring(r.negativeControl),
            tostring(r.abortControl), tostring(r.abortHoleControl), tostring(r.postHealthy),
            tostring(r.dose and r.dose.chunks), tostring(r.dose and r.dose.expectedChunks),
            tostring(r.dose and r.dose.guardCount), tostring(r.dose and r.dose.liveCount),
            table.concat(r.shapeMissing or {}, ","),
            table.concat(rt_parts, ","),
        }, "|")
    end

    local ok0, r0, s0 = run(false, {})
    check("wave: default run ok", ok0 == true and type(r0) == "table", r0)
    check("wave: default window ok", r0.window == true, table.concat(r0.rejections or {}, ","))
    local ok1, r1, s1 = run(true, {})
    check("wave: flag run ok", ok1 == true and type(r1) == "table", r1)
    check("wave: identical results", sig(r0) == sig(r1), sig(r0) .. " <> " .. sig(r1))
    check("wave: flag run uses fewer rd calls", s1.rd < s0.rd, tostring(s1.rd) .. " vs " .. tostring(s0.rd))
    check("wave: one block rd per launched worker", s1.block == #cfg.WORKER_IDS, tostring(s1.block))
    check("wave: default has no block reads", s0.block == 0, tostring(s0.block))
    check("wave: default rd_u8 per protected role", s0.rd_u8 == #cfg.PROTECTED_ROLES, tostring(s0.rd_u8))
    check("wave: flag run batches roleDoneFlags (no rd_u8)", s1.rd_u8 == 0, tostring(s1.rd_u8))

    -- protected role flag missing: both paths must agree and reject
    local miss_rid = cfg.PROTECTED_ROLES[1]
    local okm0, rm0 = run(false, { missing_flag = miss_rid })
    local okm1, rm1, sm1 = run(true, { missing_flag = miss_rid })
    check("wave: missing flag default ok", okm0 == true and rm0.window == false)
    check("wave: missing flag identical", sig(rm0) == sig(rm1), sig(rm0) .. " <> " .. sig(rm1))
    local saw_protected = false
    for _, rej in ipairs(rm1.rejections or {}) do
        if rej == "q-protected" then saw_protected = true end
    end
    check("wave: missing flag reported as q-protected", saw_protected,
        table.concat(rm1.rejections or {}, ","))
    check("wave: missing flag flag-run rd_u8 still 0", sm1.rd_u8 == 0, tostring(sm1.rd_u8))

    -- missing span: both paths must agree
    local oks0, rs0 = run(false, { missing = { [12] = true } })
    local oks1, rs1 = run(true, { missing = { [12] = true } })
    check("wave: missing span identical", oks0 == true and oks1 == true and sig(rs0) == sig(rs1),
        sig(rs0) .. " <> " .. sig(rs1))
    print("ANALYZE_WAVE_TEST_PASS")
end

-- ---------------------------------------------------------------------------
-- 3. analyze_pin_wave equivalence (memory-backed workers)
-- ---------------------------------------------------------------------------
do
    local orig_parse = P.parse_response

    local function new_pin_cfg(prior)
        return { PINNING_ALLOCATION_BYTES = prior, PIN_COST_PRIOR = 7440,
            MAX_PLAUSIBLE_PIN_BYTES = 0x100000, HEAP_JITTER_BYTES = 192 }
    end
    local function counters(c6)
        local t = {}
        for i = 1, 16 do t[i] = 0 end
        t[6] = c6
        return t
    end

    local function run(flag, opts)
        local rt = new_rt()
        local closed = {}
        rt.close_handle = function(h) closed[#closed + 1] = h end
        local workers = {}
        for i = 1, 13 do
            workers[i] = make_worker(rt, 0x200000 + i * 0x1000, {}, { send_li = 5, nativeCalls = 26 })
        end
        local w1, w7, w10 = workers[1], workers[7], workers[10]
        local sl = 5
        w1.res[sl] = 0
        w1.res[sl - 1] = 100; w1.res[sl + 1] = 130
        w7.res[sl] = 0
        w7.res[sl - 1] = 200; w7.res[sl + 1] = 260
        w10.res[sl] = 0
        w10.res[10] = 0
        w10.res[14] = 0
        w10.res[18] = 0
        w10.res[9] = 250; w10.res[11] = 255
        make_worker(rt, 0x200000 + 1 * 0x1000, w1.res, { send_li = 5, nativeCalls = 26 })
        make_worker(rt, 0x200000 + 7 * 0x1000, w7.res, { send_li = 5, nativeCalls = 26 })
        make_worker(rt, 0x200000 + 10 * 0x1000, w10.res, { send_li = 5, nativeCalls = 26 })

        local pre_vals = {}
        for i = 1, 16 do pre_vals[i] = 0 end
        pre_vals[6] = 77968
        local parts = {}
        for i = 1, 16 do parts[i] = P.u64s(pre_vals[i]) end
        local parse_map = {
            pin_tok = { result = 0, moves = { 0xABC }, copies = {} },
            clear_tok = { result = 0 },
            pre_tok = { result = 0, data = table.concat(parts) },
            req1_tok = { result = 0 },
            req7_tok = { result = 0, data = P.u32s(1) },
        }
        P.parse_response = function(bytes, popts)
            return parse_map[bytes] or { result = 0xFFFFFFFF, moves = {}, copies = {} }
        end
        local setup = {
            waveData = { workers = workers, roleDirect = {}, pinLogicalIdx = 10,
                clearLogicalIdx = 14, preLogicalIdx = 18 },
            REQ = { [1] = "req1_tok", [7] = "req7_tok" },
            pinPkt = "pin_tok", clearPkt = "clear_tok", prePkt = "pre_tok",
            handles = { rootSession = 30, pinHandle = 0 },
            pktBuf = 31,
        }
        local fs = { read_allocation_counters = function() return counters(100000 - 7440) end }
        local group = { before = counters(100000), held = counters(87728), reserved = 59 }
        local state = { pinHandle = 0 }
        if flag then _G.S2_WAVE_READ_BATCH = true else _G.S2_WAVE_READ_BATCH = nil end
        local ok, res = pcall(RACE.analyze_pin_wave, rt, fs, setup, new_pin_cfg(7440),
            { created = 3, joined = 3, done = 3, signalResult = 0 }, group, state)
        _G.S2_WAVE_READ_BATCH = nil
        P.parse_response = orig_parse
        return ok, res, rt.stats, state
    end

    local function sig(r)
        if type(r) ~= "table" then return tostring(r) end
        return table.concat({
            tostring(r.pinShapeOk), tostring(r.pinWindowOk), tostring(r.pinCostOk),
            tostring(r.restored), tostring(r.pinFirstWaveQualified), tostring(r.pinHandle),
            tostring(r.commitResult), tostring(r.canaryResult), tostring(r.canaryType),
            tostring(r.clearResult), tostring(r.preResult), tostring(r.releaseWasSent),
            tostring(r.transportOk), tostring(r.persistentBytes), tostring(r.expectedBytes),
            tostring(r.preReleaseUsed), table.concat(r.rejections or {}, ","),
        }, "|")
    end

    local ok0, r0, s0 = run(false)
    check("pin: default run ok", ok0 == true and type(r0) == "table", r0)
    check("pin: default qualified", r0.pinShapeOk == true and r0.pinWindowOk == true
        and r0.pinFirstWaveQualified == true, table.concat(r0.rejections or {}, ","))
    local ok1, r1, s1 = run(true)
    check("pin: flag run ok", ok1 == true and type(r1) == "table", r1)
    check("pin: identical results", sig(r0) == sig(r1), sig(r0) .. " <> " .. sig(r1))
    check("pin: flag run uses one block rd per worker", s1.block == 3 and s0.block == 0,
        tostring(s1.block) .. " vs " .. tostring(s0.block))
    check("pin: flag run uses fewer rd calls", s1.rd < s0.rd,
        tostring(s1.rd) .. " vs " .. tostring(s0.rd))
    print("ANALYZE_PIN_WAVE_TEST_PASS")
end

print("ALL WAVE READ BATCH TESTS PASSED")
