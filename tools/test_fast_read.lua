-- test_fast_read.lua — offline equivalence tests for the _G.S2_FAST_READ
-- read-batching candidate (default off).
--
-- 1. PROMOTE.read_fs_address_bytes: fast path (one rd + rt.str_all_equal)
--    must return exactly the same result as the default path
--    (has_byte_different_fast + rd) for normal, poison and error reads,
--    while issuing far fewer rt.rd calls.
-- 2. PROMOTE.release_neighbors_and_find_pointers: scan_diff chunked reads
--    (0x40000 per rd) must produce identical pointer candidates and
--    identical LEAK log lines as the default per-bucket loop.
-- 3. rt._str_all_equal (the real helper behind rt.str_all_equal).

package.path = "./?.lua;" .. (package.path or "")

local P = require("s2_prim")
local RT = require("s2_rt")
local PROMOTE = require("s2_promote")

local function fail(msg)
    io.write("FAIL " .. msg .. "\n")
    os.exit(1)
end

-- ---------------------------------------------------------------------------
-- 3. rt._str_all_equal
-- ---------------------------------------------------------------------------
do
    local A5 = string.char(0xA5)
    if RT._str_all_equal("", 0) ~= true then fail("str_all_equal empty") end
    if RT._str_all_equal(string.rep("\0", 64), 0) ~= true then fail("str_all_equal zeros") end
    if RT._str_all_equal(string.rep("\0", 64), 0xA5) ~= false then fail("str_all_equal zeros vs A5") end
    if RT._str_all_equal(string.rep(A5, 0x28000), 0xA5) ~= true then fail("str_all_equal A5 big") end
    if RT._str_all_equal(string.rep(A5, 0x28000 - 1) .. string.char(0xA4), 0xA5) ~= false then
        fail("str_all_equal A5 big tail differs")
    end
    if RT._str_all_equal(string.rep(A5, 0x1000), 0xA5) ~= true then fail("str_all_equal A5 small") end
    if RT._str_all_equal(A5 .. string.rep(A5, 7) .. "\0", 0xA5) ~= false then
        fail("str_all_equal short mixed")
    end
    print("STR_ALL_EQUAL_TEST_PASS")
end

-- ---------------------------------------------------------------------------
-- 1. read_fs_address_bytes equivalence (mock rt / fs)
-- ---------------------------------------------------------------------------
local function make_env(storage)
    local mem = {}
    local next_addr = 0x10000000
    local stats = { rd = 0, rd_1k = 0 }
    local rt = {}
    local function find_base(addr)
        for base, s in pairs(mem) do
            if addr >= base and addr < base + #s then return base, s end
        end
    end
    function rt.alloc_page(size)
        local base = next_addr
        next_addr = next_addr + math.floor((size + 0x1000) / 0x1000) * 0x1000
        mem[base] = string.rep("\0", size)
        return base
    end
    function rt.memset(addr, val, n)
        local base, s = find_base(addr)
        assert(base, "memset address is not allocated")
        local off = addr - base
        mem[base] = s:sub(1, off) .. string.rep(string.char(val % 256), n) .. s:sub(off + n + 1)
    end
    function rt.rd(addr, n)
        local base, s = find_base(addr)
        assert(base, "rd address is not allocated")
        stats.rd = stats.rd + 1
        if n >= 0x1000 then stats.rd_1k = stats.rd_1k + 1 end
        local off = addr - base
        return s:sub(off + 1, off + n)
    end
    function rt.has_byte_different_fast(addr, len, byte_val)
        local pat = string.rep(string.char(byte_val % 256), 0x1000)
        local off = 0
        while off < len do
            local take = math.min(0x1000, len - off)
            local chunk = rt.rd(addr + off, take)
            if chunk ~= pat:sub(1, take) then return true end
            off = off + take
        end
        return false
    end
    function rt.str_all_equal(s, byte_val)
        return RT._str_all_equal(s, byte_val)
    end
    local fs = {}
    function fs.ipc_storage_read(handle, offset, size, buf)
        if storage.err then return { error = storage.err, transport = 0 } end
        local base, s = find_base(buf)
        assert(base, "storage read buffer is not allocated")
        local off = buf - base
        local data = storage.data:sub(offset + 1, offset + size)
        if #data < size then data = data .. string.rep("\0", size - #data) end
        mem[base] = s:sub(1, off) .. data .. s:sub(off + size + 1)
        return { error = 0, transport = 0 }
    end
    return rt, fs, stats
end

local config = {
    CONTROL_SIZE = 0x4000,
    ROOT_CAPTURE_CHUNK = 0x28000,
    STORAGE_SIZE = 0x40000000,
}
local plan = {
    addressBias = 0,
    target = 0x30000,
    storageSize = 0x40000000,
    lowerWindow = { proposedStart = 0 },
}

local function run_read(storage, fast)
    _G.S2_FAST_READ = fast or nil
    local rt, fs, stats = make_env(storage)
    local out = rt.alloc_page(config.ROOT_CAPTURE_CHUNK + 0x2000)
    local res = PROMOTE.read_fs_address_bytes(rt, fs, config, plan, 0x1111,
        0x4000, 0x28000, out, nil)
    _G.S2_FAST_READ = nil
    return res, stats
end

do
    local body = string.rep("Q", 0x28000)
    local d, sd = run_read({ data = body }, false)
    local f, sf = run_read({ data = body }, true)
    if not (d.ok and f.ok) then fail("read_fs_address_bytes ok mismatch") end
    if d.str ~= f.str then fail("read_fs_address_bytes str mismatch") end
    if #d.str ~= 0x28000 then fail("read_fs_address_bytes length mismatch: " .. #d.str) end
    -- has_byte_different_fast returns on the first differing 4 KiB chunk, so
    -- the default path costs 1 rd per chunk read (plus the rd itself):
    -- 2 chunks -> 4 rds; fast path -> 1 rd per chunk = 2 rds.
    if not (sd.rd == 4 and sf.rd == 2) then
        fail(string.format("read_fs_address_bytes rd counts default=%d/%d fast=%d/%d",
            sd.rd, sd.rd_1k, sf.rd, sf.rd_1k))
    end
    print("READ_FS_ADDRESS_BYTES_FAST_RD_TEST_PASS")
end

do
    local A5 = string.char(0xA5)
    local d, sd = run_read({ data = string.rep(A5, 0x28000) }, false)
    local f, sf = run_read({ data = string.rep(A5, 0x28000) }, true)
    if d.ok or f.ok then fail("poison read must fail in both modes") end
    if d.error ~= "read window remained poison" or f.error ~= "read window remained poison" then
        fail("poison error text mismatch: " .. tostring(d.error) .. " / " .. tostring(f.error))
    end
    if not (sd.rd_1k >= 36 and sf.rd == 1) then  -- fast: 1 rd (0x24000 chunk) then poison
        fail(string.format("poison rd counts default=%d/%d fast=%d/%d", sd.rd, sd.rd_1k, sf.rd, sf.rd_1k))
    end
    print("READ_FS_ADDRESS_BYTES_POISON_TEST_PASS")
end

do
    local d = run_read({ err = 0x1234 }, false)
    local f = run_read({ err = 0x1234 }, true)
    if d.ok or f.ok or d.error ~= f.error then
        fail("storage error mismatch: " .. tostring(d.error) .. " / " .. tostring(f.error))
    end
    print("READ_FS_ADDRESS_BYTES_ERROR_TEST_PASS")
end

-- ---------------------------------------------------------------------------
-- 2. scan_diff equivalence through release_neighbors_and_find_pointers
-- ---------------------------------------------------------------------------
local function run_leak(fast)
    _G.S2_FAST_READ = fast or nil
    local mem, next_addr = {}, 0x10000000
    local function find_base(addr)
        for base, s in pairs(mem) do
            if addr >= base and addr < base + #s then return base, s end
        end
    end
    local rt = {}
    function rt.alloc_page(size)
        local base = next_addr
        next_addr = next_addr + math.floor((size + 0x1000) / 0x1000) * 0x1000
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
    local lcfg = {
        CONTROL_SIZE = 0x4000,
        CACHE_READ_SIZE = 0x20000,
        ALIAS_OFFSET = 0x14A0000,
        STORAGE_SIZE = 0x40000000,
    }
    local prime = string.rep("P", 16)
    local before = prime .. string.rep("\0", lcfg.CACHE_READ_SIZE - 16)
    local ptr = 0x1571CB4000
    local after = before:sub(1, 0x5008) .. P.u64s(ptr) .. before:sub(0x5011)
    local snaps = 0
    local fs = {}
    function fs.ipc_storage_read(handle, offset, size, buf)
        if handle == 0x1111 then
            if size == 16 then
                mem[buf] = prime .. string.rep("\0", #mem[buf] - 16)
                return { error = 0, transport = 0 }
            end
            snaps = snaps + 1
            local data = (snaps % 2 == 1) and before or after
            mem[buf] = data .. string.rep("\0", #mem[buf] - #data)
            return { error = 0, transport = 0 }
        end
        return { error = 0, transport = 0 }
    end
    function fs.ipc_storage_invalidate() return 0 end
    local setup = { handles = {
        pinHandle = 0x2222, auxiliaryStorageHandle = 0x3333, storageHandle = 0x4444,
        leakOwners = { { handle = 0x2222, name = "pin" }, { handle = 0x3333, name = "aux" } },
    } }
    local alias_res = { candidateHandle = 0x1111, primeHex = P.hex(prime), aliasInstalled = true }
    local logs = {}
    local res = PROMOTE.release_neighbors_and_find_pointers(
        rt, fs, setup, lcfg, alias_res, function(msg) logs[#logs + 1] = msg end)
    _G.S2_FAST_READ = nil
    return res, logs
end

do
    local d, ld = run_leak(false)
    local f, lf = run_leak(true)
    if #d.pointerCandidates ~= #f.pointerCandidates or #d.pointerCandidates < 1 then
        fail("scan_diff candidate count mismatch")
    end
    for i = 1, #d.pointerCandidates do
        local a, b = d.pointerCandidates[i], f.pointerCandidates[i]
        for _, k in ipairs({"offset", "target", "previous", "round", "neighbor",
                            "changedLink", "changedHeader", "zeroTail", "zeroAfter32", "strength"}) do
            if a[k] ~= b[k] then fail("scan_diff candidate field mismatch: " .. k) end
        end
    end
    if #ld ~= #lf then fail("scan_diff log line count mismatch") end
    for i = 1, #ld do
        if ld[i] ~= lf[i] then
            fail("scan_diff log mismatch at " .. i .. ": " .. ld[i] .. " vs " .. lf[i])
        end
    end
    print("SCAN_DIFF_FAST_EQUIV_TEST_PASS")
end

-- ---------------------------------------------------------------------------
-- 4. inspect_fsp_identity_targets chunk scan equivalence (mock rt / fs)
-- ---------------------------------------------------------------------------
local function run_inspect(fast)
    _G.S2_FAST_READ = fast or nil
    local P2 = P
    local cfg = {
        ROOT_CAPTURE_BACK = 0x500000,
        ROOT_CAPTURE_SIZE = 0x4d8000,
        ROOT_CAPTURE_CHUNKS = 31,
        ROOT_CAPTURE_CHUNK = 0x28000,
        CONTROL_SIZE = 0x4000,
    }
    local bias = 0x100000000
    local anchor = bias + 0x500000
    local capture_start = anchor - cfg.ROOT_CAPTURE_BACK
    local header16 = string.char(0x02, 0x01, 0x60, 0x1f, 0x01, 0x05, 0xc2, 0x81,
                                 0x7e, 0x7e, 0x7e, 0x7e, 0x7e, 0x7e, 0x7e, 0x7e)
    local plan = {
        target = anchor,
        addressBias = bias,
        str = header16,
        storageSize = 0x40000000,
        lowerWindow = { proposedStart = capture_start },
    }
    local owner_tail = P2.u64s(0x40000000) .. P2.u64s(0x4000)

    -- Build a synthetic capture region [capture_start, capture_start + SIZE)
    local size = cfg.ROOT_CAPTURE_SIZE + 0x4000
    local buf = {}
    for i = 0, math.floor(size / 0x1000) - 1 do buf[#buf + 1] = string.rep("\0", 0x1000) end
    local store = table.concat(buf)
    local function put(addr, s)
        local off = addr - bias
        store = store:sub(1, off) .. s .. store:sub(off + #s + 1)
    end
    local array_addr = bias + 0x20400
    local owner_addr = bias + 0x40800
    local dom_addr   = bias + 0x60c00
    local mgr_addr   = bias + 0x70000

    -- retainedCache array (0x5A0)
    local arr = string.rep("\0", 0x5A0)
    arr = header16 .. arr:sub(17)
    put(array_addr, arr)
    -- retainedCache owner (0x78)
    local ow = string.rep("\0", 0x78)
    ow = P2.put_u64(ow, 0x48, array_addr)
    ow = P2.put_u64(ow, 0x50, 0x5A0)
    ow = P2.put_u32(ow, 0x58, 10)
    ow = P2.put_u64(ow, 0x60, 14)
    ow = ow:sub(1, 0x20) .. owner_tail .. ow:sub(0x31)
    put(owner_addr, ow)
    -- domain table candidate (w0, w0 + 0x58, manager)
    local w0 = bias + 0x28E0 + 0x1000
    local dom = P2.u64s(w0) .. P2.u64s(w0 + 0x58) .. P2.u64s(0) .. P2.u64s(mgr_addr)
    put(dom_addr, dom)

    local rt = {}
    local mem, next_addr = {}, 0x20000000
    local function find_base(addr)
        for base, s in pairs(mem) do
            if addr >= base and addr < base + #s then return base, s end
        end
    end
    function rt.alloc_page(sz)
        local base = next_addr
        next_addr = next_addr + math.floor((sz + 0x1000) / 0x1000) * 0x1000
        mem[base] = string.rep("\0", sz)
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
    function rt.has_byte_different_fast(addr, len, byte_val)
        local pat = string.rep(string.char(byte_val % 256), 0x1000)
        local off = 0
        while off < len do
            local take = math.min(0x1000, len - off)
            local chunk = rt.rd(addr + off, take)
            if chunk ~= pat:sub(1, take) then return true end
            off = off + take
        end
        return false
    end
    function rt.str_all_equal(s, byte_val) return RT._str_all_equal(s, byte_val) end
    function rt.close_handle() end
    local fs = {}
    function fs.open_domain_session() return { handle = 0x99, rootObj = 0x8d } end
    function fs.ipc_storage_read(handle, offset, sz, out_buf)
        local base, s = find_base(out_buf)
        local off = out_buf - base
        local data = store:sub(offset + 1, offset + sz)
        if #data < sz then data = data .. string.rep("\0", sz - #data) end
        mem[base] = s:sub(1, off) .. data .. s:sub(off + sz + 1)
        return { error = 0, transport = 0 }
    end
    local logs = {}
    local capture_buf = rt.alloc_page(cfg.ROOT_CAPTURE_CHUNK + 0x2000)
    local res = PROMOTE.inspect_fsp_identity_targets(rt, fs, cfg, plan, 0x1111,
        capture_buf, function(m) logs[#logs + 1] = m end, nil)
    _G.S2_FAST_READ = nil
    return res, logs
end

do
    local d, ld = run_inspect(false)
    local f, lf = run_inspect(true)
    if #ld ~= #lf then fail("inspect log count mismatch: " .. #ld .. " vs " .. #lf) end
    for i = 1, #ld do
        if ld[i] ~= lf[i] then
            fail("inspect log mismatch at " .. i .. ": " .. ld[i] .. " vs " .. lf[i])
        end
    end
    local saw_wrappers = false
    for _, m in ipairs(ld) do
        if m:find("ROOT: wrappers=1 arrays=1 owners=1 pairs=1", 1, true) then saw_wrappers = true end
    end
    if not saw_wrappers then
        fail("inspect scan did not find synthetic wrappers/arrays/owners: " ..
            table.concat(ld, " | "))
    end
    if d.ok ~= f.ok or d.rootCandidateRetryable ~= f.rootCandidateRetryable then
        fail("inspect result mismatch")
    end
    print("INSPECT_SCAN_FAST_EQUIV_TEST_PASS")
end
