-- test_kh_read_fast.lua — offline equivalence tests for the _G.S2_KH_READ_FAST
-- Stage C read-batching candidate (default off).
--
-- 1. KH._endpoint_layer (s2_kaihen.lua): flag off (3 storage IPCs per
--    pointer-changing read_fs) and flag on (2 IPCs: pointer write + one
--    descriptor+data read) must return identical bytes, keep the write paths
--    identical, and raise the same assert messages for every failure mode.
-- 2. KHRO._gate_read_state (s2_kh_ro.lua): the combined selections+row window
--    read must return identical selection/inspect tables to the default
--    two-read path when the row lies inside the 0x4000 window after the
--    selections, and fall back to the default two reads when it does not.
-- 3. KHRO._gate_read_request (s2_kh_ro.lua): the fast 0x100 request read must
--    expose the same header word as the default 4-byte read and return the
--    full block that the default path reads separately after the header.

package.path = "./?.lua;" .. (package.path or "")

local P = require("s2_prim")
local KH = require("s2_kaihen")
local KHRO = require("s2_kh_ro")

local function fail(msg)
    io.write("FAIL " .. msg .. "\n")
    os.exit(1)
end

local function patch(s, off, data)
    return s:sub(1, off) .. data .. s:sub(off + #data + 1)
end

local function new_mem()
    local mem = {}
    local next_addr = 0x10000000
    local function find_base(addr)
        for base, s in pairs(mem) do
            if addr >= base and addr < base + #s then return base, s end
        end
    end
    local m = {}
    function m.alloc(size)
        local base = next_addr
        next_addr = next_addr + math.ceil(size / 0x1000) * 0x1000
        mem[base] = string.rep("\0", size)
        return base
    end
    function m.read(addr, n)
        local base, s = find_base(addr)
        if not base then error(string.format("mock read of unallocated 0x%x+%d", addr, n)) end
        local off = addr - base
        if off + n > #s then error(string.format("mock read past region 0x%x+%d", addr, n)) end
        return s:sub(off + 1, off + n)
    end
    function m.write(addr, data)
        local base, s = find_base(addr)
        if not base then error(string.format("mock write of unallocated 0x%x", addr)) end
        local off = addr - base
        if off + #data > #s then error(string.format("mock write past region 0x%x", addr)) end
        mem[base] = s:sub(1, off) .. data .. s:sub(off + #data + 1)
    end
    return m
end

-- ---------------------------------------------------------------------------
-- 1. Endpoint storage layer equivalence (s2_kaihen._endpoint_layer)
-- ---------------------------------------------------------------------------
local function new_ep_env(fast)
    _G.S2_KH_READ_FAST = fast or nil
    local m = new_mem()
    local game = m.alloc(0x40000)
    local filler = {}
    for i = 1, 0x40000 do filler[i] = string.char((i * 37 + 11) % 251 + 1) end
    m.write(game, table.concat(filler))
    local owner    = game + 0x1000
    local array    = game + 0x2000
    local scratch  = game + 0x10000
    local scratch2 = game + 0x12000
    m.write(owner + 0x48, P.u64s(array))
    m.write(owner + 0x58, P.u32s(0))

    local init_pointer = game + 0x8000
    local entry = string.rep("\0", 0x30)
    entry = patch(entry, 0x00, P.u64s(0x4000) .. P.u64s(0x4000))
    entry = patch(entry, 0x10, string.char(1))
    entry = patch(entry, 0x20, P.u64s(init_pointer))
    local control = string.rep("\0", 0x4000)
    control = patch(control, 0x00, P.u64s(0) .. P.u64s(0x4000))
    control = patch(control, 0x90, entry)

    local st = {
        control = control,
        pointer = init_pointer,
        ipc_reads = 0,
        ipc_writes = 0,
        ignore_pointer_write = false,
        ignore_data_write = false,
        read_err = nil,
    }

    local rt = {}
    function rt.alloc_page(size) return m.alloc(size) end
    function rt.memset(addr, val, n) m.write(addr, string.rep(string.char(val % 256), n)) end
    function rt.rd(addr, n) return m.read(addr, n) end
    function rt.wr(addr, s) m.write(addr, s) end

    local fs = {}
    function fs.ipc_storage_read(handle, off, len, buf)
        st.ipc_reads = st.ipc_reads + 1
        if st.read_err then return { transport = 0, error = st.read_err } end
        local parts, at, stop = {}, off, off + len
        while at < stop do
            if at < 0x4000 then
                local take = math.min(stop, 0x4000) - at
                parts[#parts + 1] = st.control:sub(at + 1, at + take)
                at = at + take
            elseif at < 0x8000 then
                local take = math.min(stop, 0x8000) - at
                parts[#parts + 1] = m.read(st.pointer + (at - 0x4000), take)
                at = at + take
            else
                parts[#parts + 1] = string.rep("\0", stop - at)
                at = stop
            end
        end
        m.write(buf, table.concat(parts))
        return { transport = 0, error = 0 }
    end
    function fs.ipc_storage_write(handle, off, buf, len)
        st.ipc_writes = st.ipc_writes + 1
        local data = m.read(buf, len)
        if off == 0xB0 then
            if not st.ignore_pointer_write then
                st.control = patch(st.control, 0xB0, data)
                st.pointer = P.u64(st.control, 0xB0)
            end
        elseif off >= 0x4000 and off + len <= 0x8000 then
            if not st.ignore_data_write then
                m.write(st.pointer + (off - 0x4000), data)
            end
        else
            error(string.format("unexpected storage write off=0x%x len=%d", off, len))
        end
        return { transport = 0, error = 0 }
    end

    local function arena_alloc(bytes)
        return m.alloc(math.ceil(bytes / 0x1000) * 0x1000)
    end

    local ctx = {
        candidateHandle = 7,
        state = {
            endpoint = {
                array = array,
                owner = owner,
                arrayLength = 0x5A0,
                dataOffset = 0x4000,
                dataEntryOffset = 0x90,
            },
        },
    }
    local logs = {}
    local epl = KH._endpoint_layer(ctx, fs, rt, arena_alloc, function(msg) logs[#logs + 1] = msg end)
    return epl, {
        st = st, m = m, ctx = ctx, logs = logs,
        owner = owner, array = array, scratch = scratch, scratch2 = scratch2,
    }
end

local function run_ep_script(fast)
    local epl, h = new_ep_env(fast)
    local out, counts = {}, {}
    local function step(name, fn)
        local r0, w0 = h.st.ipc_reads, h.st.ipc_writes
        local res = fn()
        out[#out + 1] = name .. "=" .. tostring(res)
        counts[name] = {
            reads = h.st.ipc_reads - r0,
            writes = h.st.ipc_writes - w0,
            total = (h.st.ipc_reads - r0) + (h.st.ipc_writes - w0),
        }
    end
    step("arm", function()
        epl.arm_endpoint()
        return string.format("ptr=0x%x armed=%s", epl.ep.pointer, tostring(epl.ep.armed))
    end)
    step("same", function() return epl.read_fs(h.array, 0x40) end)
    step("newptr", function() return epl.read_fs(h.owner, 0x78) end)
    step("multi", function() return epl.read_fs(h.owner + 0x100, 0x5000) end)
    step("multi2", function() return epl.read_fs(h.owner + 0x100, 0x5000) end)
    step("write_fs", function() epl.write_fs(h.scratch, string.rep("W", 0x40)); return "ok" end)
    step("read_scratch", function() return epl.read_fs(h.scratch, 0x40) end)
    step("write_unverified", function() epl.write_fs_unverified(h.scratch2, "HELLO-UNVERIFIED"); return "ok" end)
    step("read_scratch2", function() return epl.read_fs(h.scratch2, 16) end)
    step("compare_write", function()
        epl.compare_write_fs(h.scratch, string.rep("W", 0x40), string.rep("Z", 0x40))
        return "ok"
    end)
    step("read_scratch3", function() return epl.read_fs(h.scratch, 0x40) end)
    step("big", function() return epl.read_fs(h.owner, 0x8000) end)
    _G.S2_KH_READ_FAST = nil
    return out, counts, h, epl
end

do
    local out0, c0, h0, epl0 = run_ep_script(false)
    local out1, c1, h1, epl1 = run_ep_script(true)
    if #out0 ~= #out1 then fail("endpoint result count mismatch") end
    for i = 1, #out0 do
        if out0[i] ~= out1[i] then
            fail("endpoint result mismatch at " .. i .. ": " .. out0[i] .. " vs " .. out1[i])
        end
    end
    if out0[1] ~= out1[1] or out0[2] ~= out1[2] then fail("arm/same result unexpected") end
    if #h0.logs ~= 1 or h0.logs[1] ~= h1.logs[1] then fail("arm log mismatch") end
    if h0.ctx.ep ~= epl0.ep or h1.ctx.ep ~= epl1.ep then fail("ctx.ep not bound") end
    if not h0.logs[1]:find("endpoint armed array=0x", 1, true) then fail("arm log text") end

    -- Default path is unchanged: 3 IPCs per pointer-changing read_fs.
    local expect0 = {
        arm = 7, same = 1, newptr = 3, multi = 6, multi2 = 6,
        write_fs = 4, read_scratch = 1, write_unverified = 3, read_scratch2 = 1,
        compare_write = 6, read_scratch3 = 1, big = 6,
    }
    -- Fast path: 2 IPCs per pointer-changing read_fs, write paths unchanged.
    local expect1 = {
        arm = 6, same = 1, newptr = 2, multi = 4, multi2 = 4,
        write_fs = 4, read_scratch = 1, write_unverified = 3, read_scratch2 = 1,
        compare_write = 5, read_scratch3 = 1, big = 4,
    }
    for name, want in pairs(expect0) do
        local c = c0[name]
        if not c or c.total ~= want then
            fail(string.format("default ipc count %s: got %s want %d",
                name, c and tostring(c.total) or "nil", want))
        end
    end
    for name, want in pairs(expect1) do
        local c = c1[name]
        if not c or c.total ~= want then
            fail(string.format("fast ipc count %s: got %s want %d",
                name, c and tostring(c.total) or "nil", want))
        end
    end
    if not (c1.arm.writes == 2 and c1.newptr.writes == 1 and c1.newptr.reads == 1) then
        fail("fast pointer-change shape unexpected")
    end
    print("ENDPOINT_LAYER_EQUIV_TEST_PASS")
end

-- Failure modes: both modes must raise the same "KH: ..." assert text.
do
    local function expect_err(name, fast, mutate, op, needle)
        local epl, h = new_ep_env(fast)
        if mutate then mutate(h, epl) end
        local ok, err = pcall(op, epl, h)
        _G.S2_KH_READ_FAST = nil
        if ok then fail(name .. " (fast=" .. tostring(fast) .. ") did not raise") end
        if type(err) ~= "string" or not err:find(needle, 1, true) then
            fail(name .. " (fast=" .. tostring(fast) .. ") wrong error: " .. tostring(err))
        end
    end
    local function both(name, mutate, op, needle)
        expect_err(name, false, mutate, op, needle)
        expect_err(name, true, mutate, op, needle)
    end
    both("descriptor-changed",
        function(h) h.st.control = patch(h.st.control, 0x90 + 0x10, string.char(2)) end,
        function(epl, h) return epl.read_fs(h.owner, 0x40) end,
        "KH: retained data descriptor changed")
    both("pointer-readback",
        function(h) h.st.ignore_pointer_write = true end,
        function(epl, h) return epl.read_fs(h.owner, 0x40) end,
        "KH: retained pointer readback differs")
    both("read-error",
        function(h) h.st.read_err = 5 end,
        function(epl, h) return epl.read_fs(h.owner, 0x40) end,
        "KH: ep storage read failed")
    both("compare-precondition",
        nil,
        function(epl, h) return epl.compare_write_fs(h.scratch, "XXXX", "YYYY") end,
        "KH: compare_write_fs precondition differs")
    both("write-readback",
        function(h) h.st.ignore_data_write = true end,
        function(epl, h) return epl.write_fs(h.scratch, "abcd") end,
        "KH: write_fs readback differs")
    both("arm-head",
        function(h) h.st.control = patch(h.st.control, 0, P.u64s(1)) end,
        function(epl) return epl.arm_endpoint() end,
        "KH: control bucket head invalid")
    print("ENDPOINT_LAYER_ERROR_TEST_PASS")
end

-- ---------------------------------------------------------------------------
-- 2. Gate selections+inspect read equivalence (s2_kh_ro._gate_read_state)
-- ---------------------------------------------------------------------------
local function same_sel(a, b)
    for i = 1, 7 do if a[i] ~= b[i] then return false end end
    return true
end

local function same_ses(a, b)
    return a.parent == b.parent and a.state == b.state and a.receiveResult == b.receiveResult
end

do
    local m = new_mem()
    local region = m.alloc(0x20000)
    local Mgr = region
    local filler = {}
    for i = 1, 0x20000 do filler[i] = string.char((i * 53 + 7) % 251 + 1) end
    m.write(region, table.concat(filler))
    local waiters = {}
    for i = 0, 6 do waiters[i + 1] = Mgr + 0x410 + i * 0x110 end
    local sel_base = waiters[1] + 0x10
    local sel_len = 6 * 0x110 + 8

    local function run_gate(off, selected_idx, fast)
        _G.S2_KH_READ_FAST = fast or nil
        local row_address = Mgr + 0xd48 + off
        for i = 0, 6 do
            local v = ((i + 1) == selected_idx) and row_address or (0x70000000 + i * 0x100)
            m.write(sel_base + i * 0x110, P.u64s(v))
        end
        local parent = 0x710e00000 + off
        m.write(row_address + 0x28, P.u64s(parent))
        m.write(row_address + 0x40, P.u32s(1))
        m.write(row_address + 0x44, P.u32s(3))
        local calls, bytes = 0, 0
        local function read_fs(addr, len)
            calls = calls + 1
            bytes = bytes + len
            if len > 0x4000 then error("gate window read exceeds 0x4000: " .. len) end
            return m.read(addr, len)
        end
        local sel, ses = KHRO._gate_read_state(read_fs, row_address, waiters)
        _G.S2_KH_READ_FAST = nil
        return sel, ses, calls, bytes, row_address
    end

    local cases = {
        { off = 0x0000, sel = 3,   inwin = true },
        { off = 0x0100, sel = nil, inwin = true },
        { off = 0x1F58, sel = 7,   inwin = true },
        { off = 0x3650, sel = 1,   inwin = true },  -- window exactly 0x4000 bytes
        { off = 0x3651, sel = 2,   inwin = false }, -- first offset past the window
        { off = 0x3F00, sel = nil, inwin = false },
        { off = 0x5000, sel = 4,   inwin = false },
    }
    for _, c in ipairs(cases) do
        local d_sel, d_ses, d_calls, d_bytes = run_gate(c.off, c.sel, false)
        local f_sel, f_ses, f_calls, f_bytes, row_address = run_gate(c.off, c.sel, true)
        if not same_sel(d_sel, f_sel) then fail(string.format("gate sel mismatch off=0x%x", c.off)) end
        if not same_ses(d_ses, f_ses) then fail(string.format("gate ses mismatch off=0x%x", c.off)) end
        if d_ses.parent ~= 0x710e00000 + c.off or d_ses.state ~= 1 or d_ses.receiveResult ~= 3 then
            fail(string.format("gate ses values wrong off=0x%x", c.off))
        end
        for i = 1, 7 do
            local want = (i == c.sel) and row_address or (0x70000000 + (i - 1) * 0x100)
            if d_sel[i] ~= want then fail(string.format("gate sel values wrong off=0x%x i=%d", c.off, i)) end
        end
        if d_calls ~= 2 or d_bytes ~= sel_len + 0x88 then
            fail(string.format("gate default reads off=0x%x calls=%d bytes=%d", c.off, d_calls, d_bytes))
        end
        if c.inwin then
            if f_calls ~= 1 or f_bytes ~= (0x928 + c.off + 0x88) then
                fail(string.format("gate fast window off=0x%x calls=%d bytes=%d", c.off, f_calls, f_bytes))
            end
        else
            if f_calls ~= 2 or f_bytes ~= sel_len + 0x88 then
                fail(string.format("gate fast fallback off=0x%x calls=%d bytes=%d", c.off, f_calls, f_bytes))
            end
        end
    end
    print("GATE_READ_STATE_EQUIV_TEST_PASS")
end

-- ---------------------------------------------------------------------------
-- 3. Gate request header read equivalence (s2_kh_ro._gate_read_request)
-- ---------------------------------------------------------------------------
do
    local m = new_mem()
    local RQ = m.alloc(0x1000)
    local function run_req(hdr, fast)
        _G.S2_KH_READ_FAST = fast or nil
        local body = {}
        for i = 5, 0x100 do body[#body + 1] = string.char((i * 29 + 3) % 251 + 1) end
        local buf = P.u32s(hdr) .. table.concat(body)
        m.write(RQ, buf)
        local calls, bytes = 0, 0
        local function read_fs(addr, len)
            calls = calls + 1
            bytes = bytes + len
            return m.read(addr, len)
        end
        local h, blk = KHRO._gate_read_request(read_fs, RQ)
        _G.S2_KH_READ_FAST = nil
        return h, blk, calls, bytes, buf
    end
    for _, hdr in ipairs({ 0x12345678, 0xFFFFFFFF, 0x00000000, 0x80000001 }) do
        local h0, b0, c0, by0, full = run_req(hdr, false)
        local h1, b1, c1, by1 = run_req(hdr, true)
        if h0 ~= hdr or h1 ~= hdr then fail(string.format("request hdr mismatch 0x%x", hdr)) end
        if b0 ~= nil then fail("request default block must be nil") end
        if type(b1) ~= "string" or #b1 ~= 0x100 or b1 ~= full then fail("request fast block mismatch") end
        if P.u32(b1, 0) ~= h0 then fail("request fast block header differs") end
        if c0 ~= 1 or by0 ~= 4 then fail("request default read shape") end
        if c1 ~= 1 or by1 ~= 0x100 then fail("request fast read shape") end
    end
    print("GATE_READ_REQUEST_EQUIV_TEST_PASS")
end

if _G.S2_KH_READ_FAST ~= nil then fail("test left S2_KH_READ_FAST set") end
print("ALL KH READ FAST TESTS PASSED")
