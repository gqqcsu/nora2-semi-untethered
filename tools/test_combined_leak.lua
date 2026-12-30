-- Regression test for the combined-leak interior 8-byte candidate scan.

package.path = "./?.lua;" .. (package.path or "")

local P = require("s2_prim")
local PROMOTE = require("s2_promote")

local next_addr = 0x10000000
local mem = {}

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
    assert(base, "memset address is not allocated")
    local off = addr - base
    mem[base] = s:sub(1, off) .. string.rep(string.char(val % 256), n) .. s:sub(off + n + 1)
end

function rt.rd(addr, n)
    local base, s = find_base(addr)
    if not base then return nil end
    local off = addr - base
    return s:sub(off + 1, off + n)
end

local prime = string.rep("P", 16)
local config = {
    CONTROL_SIZE = 0x4000,
    CACHE_READ_SIZE = 0x20000,
    ALIAS_OFFSET = 0x14A0000,
    STORAGE_SIZE = 0x40000000,
}
local candidate = 0x1111
local owner_pin, owner_aux, owner_storage = 0x2222, 0x3333, 0x4444
local before = prime .. string.rep("\0", config.CACHE_READ_SIZE - 16)
local ptr = 0x1571CB4000
local after = before:sub(1, 0x5008) .. P.u64s(ptr) .. before:sub(0x5011)
local snapshots = 0

local fs = {}
function fs.ipc_storage_read(handle, offset, size, buf)
    if handle == candidate then
        if size == 16 then
            mem[buf] = prime .. string.rep("\0", #mem[buf] - 16)
            return { error = 0, transport = 0 }
        end
        snapshots = snapshots + 1
        local data = (snapshots % 2 == 1) and before or after
        mem[buf] = data .. string.rep("\0", #mem[buf] - #data)
        return { error = 0, transport = 0 }
    end
    return { error = 0, transport = 0 }
end

function fs.ipc_storage_invalidate() return 0 end

local setup = {
    handles = {
        pinHandle = owner_pin,
        auxiliaryStorageHandle = owner_aux,
        storageHandle = owner_storage,
        leakOwners = {
            { handle = owner_pin, name = "pin" },
            { handle = owner_aux, name = "aux" },
        },
    },
}
local alias_res = {
    candidateHandle = candidate,
    primeHex = P.hex(prime),
    aliasInstalled = true,
}

local res = PROMOTE.release_neighbors_and_find_pointers(
    rt, fs, setup, config, alias_res, function(msg) print(msg) end)
assert(res.ok and #res.pointerCandidates >= 1, "expected at least one pointer candidate")
local candidate_result = res.pointerCandidates[1]
assert(candidate_result.offset == 0x5008, "candidate offset mismatch")
assert(candidate_result.target == ptr, "candidate target mismatch")
assert(candidate_result.strength == 3 and candidate_result.changedHeader == 8,
    "candidate header strength mismatch")
print("INTERIOR_SCAN_TEST_PASS")

-- Second case: a non-pointer metadata change (small integer) must stay
-- rejected (ptrLike=0 kept=0) and must still emit one raw change sample line
-- so a real ptrLike=0 round can be classified without changing any filter.
local snapshots2 = 0
local before2 = prime .. string.rep("\0", config.CACHE_READ_SIZE - 16)
local after2 = before2:sub(1, 0x5008) .. P.u64s(0x2) .. before2:sub(0x5011)
local logs2 = {}
local fs2 = {}
function fs2.ipc_storage_read(handle, offset, size, buf)
    if handle == candidate then
        if size == 16 then
            mem[buf] = prime .. string.rep("\0", #mem[buf] - 16)
            return { error = 0, transport = 0 }
        end
        snapshots2 = snapshots2 + 1
        local data = (snapshots2 % 2 == 1) and before2 or after2
        mem[buf] = data .. string.rep("\0", #mem[buf] - #data)
        return { error = 0, transport = 0 }
    end
    return { error = 0, transport = 0 }
end
function fs2.ipc_storage_invalidate() return 0 end

local res2 = PROMOTE.release_neighbors_and_find_pointers(
    rt, fs2, setup, config, alias_res, function(msg) logs2[#logs2 + 1] = msg end)
assert(res2.ok and #res2.pointerCandidates == 0,
    "non-pointer change must not become a candidate")
local saw_stats, saw_sample = false, false
for _, msg in ipairs(logs2) do
    if msg:find("ptrLike=0 kept=0", 1, true) then saw_stats = true end
    if msg:find("LEAK: change samples round=initial-release 0x5008:0x0->0x2", 1, true) then
        saw_sample = true
    end
end
assert(saw_stats, "expected ptrLike=0 kept=0 stats line")
assert(saw_sample, "expected raw change sample line")
print("NON_POINTER_SAMPLE_TEST_PASS")

-- Third case: Nora 2 pools can live below the legacy 64 GiB lower bound.
-- A canonical 0x4000-aligned pointer around 0x617... must remain eligible.
local snapshots3 = 0
local low_ptr = 0x617B14000
local before3 = prime .. string.rep("\0", config.CACHE_READ_SIZE - 16)
local after3 = before3:sub(1, 0x5008) .. P.u64s(low_ptr) .. before3:sub(0x5011)
local fs3 = {}
function fs3.ipc_storage_read(handle, offset, size, buf)
    if handle == candidate then
        if size == 16 then
            mem[buf] = prime .. string.rep("\0", #mem[buf] - 16)
            return { error = 0, transport = 0 }
        end
        snapshots3 = snapshots3 + 1
        local data = (snapshots3 % 2 == 1) and before3 or after3
        mem[buf] = data .. string.rep("\0", #mem[buf] - #data)
        return { error = 0, transport = 0 }
    end
    return { error = 0, transport = 0 }
end
function fs3.ipc_storage_invalidate() return 0 end

local res3 = PROMOTE.release_neighbors_and_find_pointers(
    rt, fs3, setup, config, alias_res, function() end)
assert(res3.ok and #res3.pointerCandidates >= 1,
    "low-address pointer candidate must remain eligible")
assert(res3.pointerCandidates[1].target == low_ptr,
    "low-address pointer target mismatch")
print("LOW_ADDRESS_POINTER_TEST_PASS")
