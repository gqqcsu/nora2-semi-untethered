-- s2_rt.lua — Live Console Memory, Allocation Tracking & Mount Table Binding (`_G.n2h`)
-- Target: Switch 2 (Ounce) — Nora 2 Demo (Artemis Lua 5.1 VM)
-- Split from s2_prim.lua to stay under the 32,768-byte http.lua PUT /save upload cap.

local str_byte = string.byte
local str_char = string.char
local str_sub  = string.sub
local str_rep  = string.rep
local math_floor = math.floor
local math_max   = math.max
local math_min   = math.min

local R = {}

-- Pure helper behind rt.str_all_equal (also exported for offline tests):
-- true when every byte of s equals byte_val.  The pattern string is cached
-- per byte value and grown on demand (largest length seen), so repeated
-- checks of the same chunk size do not allocate a pattern each call.
local all_equal_pat = {}
function R._str_all_equal(s, byte_val)
    local n = #s
    if n == 0 then return true end
    local b = (byte_val or 0) % 256
    local ent = all_equal_pat[b]
    if not ent or ent.n < n then
        ent = { n = n, pat = str_rep(str_char(b), n) }
        all_equal_pat[b] = ent
    end
    if ent.n == n then return s == ent.pat end
    return s == str_sub(ent.pat, 1, n)
end

function R.attach(M)
    function M.bind_n2h(N)
        N = N or (_G and _G.n2h)
        if not N then return nil end

        local SDK  = N.sdk_base
        local MAIN = N.main_base
        local O    = M.OFFSETS
        -- Nora 2 core.lua exposes peek/poke (8-byte arbitrary read/write) but does
        -- not publish MEMCPY/MEMSET offsets. Prefer MEMCPY when this table has
        -- it (our own build does); otherwise fall back to peek/poke.
        local HAVE_MEMCPY  = type(O.SDK.MEMCPY) == "number" and type(O.SDK.MEMSET) == "number"
        local MEMCPY       = HAVE_MEMCPY and (SDK + O.SDK.MEMCPY) or 0
        local MEMSET       = HAVE_MEMCPY and (SDK + O.SDK.MEMSET) or 0
        local PEEK         = N.peek
        local POKE         = N.poke
        local QUERY        = SDK + O.SDK.SVC_QUERY_MEM
        local SEND_USER    = SDK + O.SDK.SVC_SEND_SYNC_USER
        local CLOSE_HANDLE = SDK + O.SDK.SVC_CLOSE_HANDLE
        local GET_SERVICE  = SDK + O.SDK.SM_GET_SERVICE
        local MAIN_MALLOC  = MAIN + O.MAIN.MALLOC
        local MAIN_FREE    = MAIN + O.MAIN.FREE
        local TICK         = SDK + O.SDK.OS_TICK
        local FREQ         = SDK + O.SDK.OS_TICK_FREQ
        local SLEEP_SVC    = SDK + O.SDK.SVC_SLEEP_THREAD

        local rt = {
            N = N,
            SDK = SDK,
            MAIN = MAIN,
            sleep_scale = 19200000 / 31250000,
            active_tracker = nil,
            last_thread_priority_requested = 0,
            last_thread_priority_observed = 0,
            priority_mismatch_count = 0,
        }

        -- Pinned scratch string buffer for fast `rd` without allocating Lua strings per call
        local RD_CAP = 0x42000
        local rd_buf = str_rep("\0", RD_CAP)
        local rd_buf_addr = N.str_addr(rd_buf) + 0x18

        -- peek/poke fallback: copy word by word through a 16-byte scratch string.
        local io_scratch = str_rep("\0", 16)
        local io_scratch_addr = N.str_addr(io_scratch) + 0x18
        local function io_word_put(addr, value)
            POKE(io_scratch_addr, value)
            -- move 8 bytes from io_scratch_addr to addr
            local lo = PEEK(io_scratch_addr)
            POKE(addr, lo)
        end
        local function read_fallback(addr, n)
            local parts = {}
            local i = 0
            while i + 8 <= n do
                local w = PEEK(addr + i)
                local b = {}
                for k = 0, 7 do
                    b[k + 1] = string.char(math.floor(w / (2 ^ (8 * k))) % 256)
                end
                parts[#parts + 1] = table.concat(b)
                i = i + 8
            end
            if i < n then
                local w = PEEK(addr + i)
                local b = {}
                for k = 0, (n - i) - 1 do
                    b[k + 1] = string.char(math.floor(w / (2 ^ (8 * k))) % 256)
                end
                parts[#parts + 1] = table.concat(b)
            end
            return table.concat(parts)
        end
        local function write_fallback(addr, s)
            local n = #s
            local i = 0
            while i + 8 <= n do
                local v = 0
                for k = 0, 7 do
                    v = v + string.byte(s, i + k + 1) * (2 ^ (8 * k))
                end
                POKE(addr + i, v)
                i = i + 8
            end
            if i < n then
                local v = 0
                for k = 0, (n - i) - 1 do
                    v = v + string.byte(s, i + k + 1) * (2 ^ (8 * k))
                end
                POKE(addr + i, v)
            end
        end

        if HAVE_MEMCPY then
            function rt.rd(addr, n)
                if n <= 0 then return "" end
                if n <= RD_CAP then
                    N.call_deep(MEMCPY, rd_buf_addr, addr, n, 0, 0)
                    return str_sub(rd_buf, 1, n)
                end
                local big = str_rep("\0", n)
                N.call_deep(MEMCPY, N.str_addr(big) + 0x18, addr, n, 0, 0)
                return big
            end

            -- Optional write fast path (_G.S2_IPC_FAST == true): cache the
            -- string data address returned by N.str_addr so repeated writes of
            -- the same string (IPC packets, REQ strings, path strings) skip one
            -- ROP round trip per write. Lua 5.1 strings are immutable and the
            -- GC is non-moving; the cache holds the string itself as key, so
            -- its data address stays valid. Default path (flag unset) is the
            -- original two-round-trip write.
            local wr_addr_cache = {}
            local wr_addr_cache_n = 0
            local wr_addr_cache_bytes = 0
            local WR_ADDR_CACHE_CAP = 2048
            local WR_ADDR_CACHE_MAXLEN = 0x4000
            local WR_ADDR_CACHE_BYTES = 0x40000
            function rt.wr(addr, s)
                if not s or #s == 0 then return end
                local n = #s
                if _G.S2_IPC_FAST == true then
                    local data_addr = wr_addr_cache[s]
                    if not data_addr then
                        data_addr = N.str_addr(s) + 0x18
                        if n <= WR_ADDR_CACHE_MAXLEN and wr_addr_cache_n < WR_ADDR_CACHE_CAP
                                and wr_addr_cache_bytes + n <= WR_ADDR_CACHE_BYTES then
                            wr_addr_cache[s] = data_addr
                            wr_addr_cache_n = wr_addr_cache_n + 1
                            wr_addr_cache_bytes = wr_addr_cache_bytes + n
                        end
                    end
                    N.call_deep(MEMCPY, addr, data_addr, n, 0, 0)
                    return
                end
                N.call_deep(MEMCPY, addr, N.str_addr(s) + 0x18, n, 0, 0)
            end

            function rt.memset(addr, val, n)
                if n <= 0 then return end
                N.call_deep(MEMSET, addr, val or 0, n, 0, 0)
            end

            function rt.memcpy(dst, src, n)
                if n <= 0 then return end
                N.call_deep(MEMCPY, dst, src, n, 0, 0)
            end
        else
            function rt.rd(addr, n)
                if n <= 0 then return "" end
                return read_fallback(addr, n)
            end

            function rt.wr(addr, s)
                if not s or #s == 0 then return end
                write_fallback(addr, s)
            end

            function rt.memset(addr, val, n)
                if n <= 0 then return end
                write_fallback(addr, str_rep(str_char((val or 0) % 256), n))
            end

            function rt.memcpy(dst, src, n)
                if n <= 0 then return end
                write_fallback(dst, read_fallback(src, n))
            end
        end

        function rt.rd_u8(addr)  return str_byte(rt.rd(addr, 1), 1) or 0 end
        function rt.rd_u16(addr) return M.u16(rt.rd(addr, 2), 0) end
        function rt.rd_u32(addr) return M.u32(rt.rd(addr, 4), 0) end
        function rt.rd_u64(addr) return M.u64(rt.rd(addr, 8), 0) end
        function rt.rd_u64_bytes(addr) return rt.rd(addr, 8) end

        function rt.wr_u8(addr, v)  rt.wr(addr, str_char(math_floor(v or 0) % 256)) end
        function rt.wr_u16(addr, v) rt.wr(addr, M.u16s(v)) end
        function rt.wr_u32(addr, v) rt.wr(addr, M.u32s(v)) end
        function rt.wr_u64(addr, v) rt.wr(addr, M.u64s(v)) end
        function rt.wr_str(addr, s) rt.wr(addr, (s or "") .. "\0") end

        -- Fast native buffer comparisons using chunked `rd` + Lua O(1) string equality
        function rt.buffers_equal_fast(addr_a, addr_b, len)
            local step = 0x10000
            local off = 0
            while off < len do
                local take = math_min(step, len - off)
                local sa = rt.rd(addr_a + off, take)
                local sb = rt.rd(addr_b + off, take)
                if sa ~= sb then return false end
                off = off + take
            end
            return true
        end

        function rt.has_byte_different_fast(addr, len, byte_val)
            local pat_4k = str_rep(str_char(byte_val % 256), 0x1000)
            local off = 0
            while off < len do
                local take = math_min(0x1000, len - off)
                local chunk = rt.rd(addr + off, take)
                local expected = (take == 0x1000) and pat_4k or str_sub(pat_4k, 1, take)
                if chunk ~= expected then return true end
                off = off + take
            end
            return false
        end

        -- Optional fast path (_G.S2_FAST_READ == true): the caller has
        -- already copied the bytes into a Lua string with one rt.rd, so the
        -- poison check ("every byte equals byte_val") is a single string
        -- compare against a cached pattern instead of one rd per 4 KiB.
        -- Returns true when every byte of s equals byte_val, i.e. the same
        -- answer as `not has_byte_different_fast(addr, #s, byte_val)`.
        function rt.str_all_equal(s, byte_val)
            return R._str_all_equal(s, byte_val)
        end

        -- Timing & Sleep
        local tick_freq = nil
        function rt.get_tick_freq()
            if not tick_freq then
                local f = N.call_deep(FREQ, 0, 0, 0, 0, 0)
                tick_freq = (f and f > 0) and f or 19200000
            end
            return tick_freq
        end

        function rt.get_tick()
            return N.call_deep(TICK, 0, 0, 0, 0, 0)
        end

        function rt.ticks_to_us(ticks)
            return (ticks * 1000000) / rt.get_tick_freq()
        end

        function rt.now_ms()
            return (rt.get_tick() * 1000) / rt.get_tick_freq()
        end

        function rt.sleep_ns(ns)
            local scaled = math_floor((ns or 0) * rt.sleep_scale + 0.5)
            N.call_deep(SLEEP_SVC, scaled, 0, 0, 0, 0)
        end

        function rt.wait_ms(ms)
            if not ms or ms <= 0 then return end
            rt.sleep_ns(ms * 1000000)
        end

        -- Allocation tracking
        function rt.begin_alloc_tracking()
            if rt.active_tracker then return nil end
            rt.active_tracker = {}
            return rt.active_tracker
        end

        function rt.end_alloc_tracking(tracker)
            if rt.active_tracker ~= tracker then return false end
            rt.active_tracker = nil
            return true
        end

        function rt.alloc_raw(size, track_override)
            local raw = N.call_deep(MAIN_MALLOC, size, 0, 0, 0, 0)
            if not raw or raw == 0 then return 0 end
            if track_override ~= false and rt.active_tracker then
                rt.active_tracker[#rt.active_tracker + 1] = raw
            end
            return raw
        end

        local aligned_to_raw = {}

        function rt.alloc_page(size, track_override)
            size = math_max(size or 0x1000, 0x1000)
            local total = M.align_up(size, 0x1000) + 0x1000
            local raw = rt.alloc_raw(total, track_override)
            if raw == 0 then return 0, 0 end
            local aligned = M.align_up(raw, 0x1000)
            aligned_to_raw[aligned] = raw
            rt.memset(aligned, 0, M.align_up(size, 0x1000))
            return aligned, raw
        end

        function rt.free_raw(ptr)
            if ptr and ptr ~= 0 then
                local actual = aligned_to_raw[ptr] or ptr
                aligned_to_raw[ptr] = nil
                N.call_deep(MAIN_FREE, actual, 0, 0, 0, 0)
            end
        end

        function rt.free_tracked_allocs(tracker)
            if not tracker then return {ok = false, attempted = 0, callsCompleted = 0} end
            local done = 0
            for i = #tracker, 1, -1 do
                local p = tracker[i]
                if p and p ~= 0 then
                    for k, v in pairs(aligned_to_raw) do
                        if v == p then aligned_to_raw[k] = nil end
                    end
                    N.call_deep(MAIN_FREE, p, 0, 0, 0, 0)
                    done = done + 1
                end
                tracker[i] = nil
            end
            return {ok = true, attempted = done, callsCompleted = done}
        end

        -- Query memory info
        -- Nora 2: svcQueryMemory (#0x06) is
        --   str x1,[sp,#-0x10]!; svc #0x06; ldr x2,[sp]; str w1,[x2]; add sp,#0x10; ret
        -- so x0=MemoryInfo*, x1=&pageinfo(u32), x2=addr. q_state only needs 4 bytes.
        local q_info = rt.alloc_raw(0x40, false)
        local q_state = rt.alloc_raw(0x10, false)
        if q_info == 0 or q_state == 0 then
            -- Do not hard-fail here: safe_read() will simply return nil and the
            -- mount walk degrades to an empty list instead of killing the process.
            if N.log then N.log("[!] n2h: QueryMemory scratch alloc failed") end
        end
        function rt.query_memory(addr)
            rt.memset(q_info, 0, 0x40)
            rt.memset(q_state, 0, 0x10)
            local rc = M.signed_ret(N.call_deep(QUERY, q_info, q_state, addr, 0, 0))
            local b = rt.rd(q_info, 0x28)
            return {
                rc = rc,
                base = M.u64(b, 0),
                size = M.u64(b, 8),
                mem_type = M.u32(b, 16),
                attr = M.u32(b, 20),
                perm = M.u32(b, 24),
                ipc_ref = M.u32(b, 28),
                dev_ref = M.u32(b, 32),
                page_info = rt.rd_u32(q_state)
            }
        end

        function rt.memory_is_mapped(addr)
            if not addr or addr == 0 then return false, nil end
            local q = rt.query_memory(addr)
            local mapped = q.rc == 0 and q.size > 0
                and addr >= q.base and addr < (q.base + q.size)
                and (q.mem_type ~= 0 or q.perm ~= 0)
            return mapped, q
        end

        -- Reads used by the mount walk must not go through MEMCPY: a bad
        -- address there aborts the process, and pcall cannot catch a native
        -- fault. Build the bytes from N.peek (8 bytes at a time) instead.
        local function peek_bytes(addr, n)
            if not addr or addr == 0 or n <= 0 then return nil end
            local parts, i = {}, 0
            while i + 8 <= n do
                local w = N.peek(addr + i)
                if w == nil then return nil end
                local b = {}
                for k = 0, 7 do
                    b[k + 1] = string.char(math.floor(w / (2 ^ (8 * k))) % 256)
                end
                parts[#parts + 1] = table.concat(b)
                i = i + 8
            end
            if i < n then
                local w = N.peek(addr + i)
                if w == nil then return nil end
                local b = {}
                for k = 0, (n - i) - 1 do
                    b[k + 1] = string.char(math.floor(w / (2 ^ (8 * k))) % 256)
                end
                parts[#parts + 1] = table.concat(b)
            end
            return table.concat(parts)
        end

        -- QueryMemory is the only safe gate: peek/poke mutate the TValue tag at
        -- addr+8, so calling them on an unmapped or non-TValue address corrupts
        -- whatever lives there. Always prove the range first.
        function rt.safe_read(addr, n)
            if not addr or addr == 0 or n <= 0 then return nil end
            local q = rt.query_memory(addr)
            if q.rc ~= 0 or q.size == 0 then return nil end
            if addr < q.base or (addr + n) > (q.base + q.size) then return nil end
            if (q.perm % 2) ~= 1 then return nil end
            local ok, s = pcall(rt.rd, addr, n)
            if ok and s and #s == n then return s end
            return nil
        end

        -- Direct IPC send via `svc #0x22` veneer (`SDK + 0x168c54`):
        -- CRITICAL: Switch 2 kernel ABI order is `(buf_addr, 0x1000, handle)`!
        function rt.send_ipc(handle, buf_addr)
            return M.u32_norm(N.call_deep(SEND_USER, buf_addr, 0x1000, handle, 0, 0))
        end

        function rt.close_handle(handle)
            if not handle or handle == 0 then return 0 end
            return M.u32_norm(N.call_deep(CLOSE_HANDLE, handle, 0, 0, 0, 0))
        end

        local sm_nbuf = rt.alloc_page(0x1000, false)
        function rt.get_service_sm(name)
            local nbuf = sm_nbuf
            local out  = nbuf + 0x100
            rt.memset(nbuf, 0, 0x200)
            rt.wr_str(nbuf, name)
            rt.wr_u64(out, 0)
            local rc = M.u32_norm(N.call_deep(GET_SERVICE, out, nbuf, #name, 0, 0))
            local h  = rt.rd_u32(out)
            if rc ~= 0 then return 0, rc end
            return h, 0
        end

        -- Read-only Mount Table walk (`SDK + 0xB35868`) from `console/n2h_accessor.lua`
        function rt.list_mounts()
            local head = SDK + O.SDK.MOUNT_TABLE_HEAD
            local hb = rt.safe_read(head, 0x20)
            if not hb then return {} end
            local nextp = M.u64(hb, 8)
            local mounts = {}
            for _ = 1, 32 do
                if nextp == head or nextp == 0 then break end
                local accessor = nextp - 8
                local ab = rt.safe_read(accessor, 128)
                if not ab then break end
                local raw_name = str_sub(ab, 25, 40)
                local name = raw_name:gsub("%z.*$", "")
                local impl = M.u64(ab, 40)
                local entry = {name = name, accessor = accessor, impl = impl}
                local ib = rt.safe_read(impl, 0x60)
                if ib then
                    local service = M.u64(ib, 16)
                    local sb = rt.safe_read(service, 0x80)
                    if sb then
                        entry.service = service
                        entry.vtable = M.u64(sb, 0)
                        entry.manager = M.u64(sb, 16)
                        entry.objId = M.u32(sb, 24)
                        local mb = rt.safe_read(entry.manager, 0x80)
                        if mb then
                            local slots = M.u64(mb, 16)
                            local sb4 = rt.safe_read(slots, 4)
                            if sb4 then
                                entry.handle = M.u32(sb4, 0)
                            end
                        end
                    end
                end
                mounts[#mounts + 1] = entry
                nextp = M.u64(ab, 16)
            end
            return mounts
        end

        function rt.get_mount_handle(mount_name)
            mount_name = mount_name or "save"
            local mounts = rt.list_mounts()
            for i = 1, #mounts do
                local m = mounts[i]
                if m.name == mount_name and m.handle and m.handle ~= 0 and m.objId and m.objId ~= 0 then
                    return m
                end
            end
            return nil
        end

        local function align8_local(n)
            local r = n % 8
            if r == 0 then return n end
            return n + (8 - r)
        end

        -- Jinkies emitter model: build worker chains online through the launcher's
        -- N.new_emitter instead of hand-assembling raw ROP blobs. Nora 2's core.lua
        -- exposes the same E:g1 / E:call_native / E:patch / E:flush API.
        local function build_emitter_worker_frame(base, limit, calls, exit_target)
            if type(calls) ~= "table" or #calls == 0 then
                error("emitter worker frame needs at least one call")
            end
            -- Nora core E:call_native frames: 0x20 + 0x30 + 0x20*4 = 0xD0
            local JOB_CHAIN = 0xD0
            local CH = 0x100
            local count = 0
            for _, call in ipairs(calls) do
                local args = call.args or {}
                for i = 1, 4 do
                    if type(args[i]) == "table" then count = count + 1 end
                end
                count = count + 1
            end
            local CH_END = CH + 0x20 + count * JOB_CHAIN + 0x40
            local DE     = align8_local(CH_END)
            local DE_END = DE + 0x100
            -- Nora core's E:call_native temporarily stores target/0 through
            -- E.scratch (= G_LOAD_X8_CALL5 [x19]).  A per-worker scratch is
            -- mandatory: the default heap rop_scratch is shared and corrupts
            -- concurrent workers with different call targets.
            local SCRATCH = align8_local(DE_END)
            local RS      = align8_local(SCRATCH + 0x40)
            local size   = M.align_up(RS + (count + 2) * 8, 0x1000)
            if size > limit then
                error("emitter worker frame exceeds reserved space")
            end

            rt.memset(base, 0, limit)
            local E = N.new_emitter(
                base + CH, base + DE, base + DE_END, base + CH_END, base + SCRATCH)
            E:g1(0)

            local offsets, logical, cellAddr = {}, {}, {}
            local cell = 0
            local function nextCell()
                local off = RS + cell * 8
                cell = cell + 1
                offsets[cell] = off
                return base + off
            end

            -- Nora core E:call_native layout:
            --   b0=start+0x00 (g1 scratch)
            --   b1=start+0x20: a0 -> [b1+0x10] = start+0x30
            --   b3=start+0x70: a1/a2/a3/a4 -> +0x00/+0x08/+0x10/+0x18
            local function argSlots(callStart)
                return {
                    callStart + 0x30,
                    callStart + 0x70,
                    callStart + 0x78,
                    callStart + 0x80,
                }
            end

            for _, call in ipairs(calls) do
                local args = call.args or {}
                local dyn = {}
                for i = 1, 4 do
                    if type(args[i]) == "table" then dyn[#dyn + 1] = i end
                end
                local targetStart = E.cursor + #dyn * JOB_CHAIN
                local slots = argSlots(targetStart)
                for _, i in ipairs(dyn) do
                    local v = args[i]
                    local src = v.u32
                    if v.result ~= nil then
                        local idx = tonumber(v.result)
                        src = idx and cellAddr[idx + 1]
                        if not src then error("worker dynamic result index out of range") end
                    end
                    if not src then error("dynamic argument needs u32 or result") end
                    E:call_native(MEMCPY, slots[i], src, 4, 0, nil, nextCell())
                end

                local a = {}
                for i = 1, 4 do
                    local v = args[i]
                    a[i] = (type(v) == "table") and 0 or (v or 0)
                end
                local fn = call["function"] or call.fn
                if not fn then error("worker call missing function/fn target") end
                local mc = nextCell()
                logical[#logical + 1] = cell - 1
                cellAddr[#logical] = mc
                E:call_native(fn, a[1], a[2], a[3], a[4], nil, mc)
            end

            E:patch(exit_target or (SDK + M.OFFSETS.SDK.SVC_EXIT_THREAD))
            E:flush()
            rt.wr(base + RS, str_rep(M.SENTINEL_BYTES, count + 2))

            local jmpbuf = str_rep("\0", 0x70)
            jmpbuf = M.put_u64(jmpbuf, 0x58, MAIN + M.OFFSETS.MAIN.G_LOAD_X19)
            jmpbuf = M.put_u64(jmpbuf, 0x68, base + CH)
            rt.wr(base, jmpbuf)

            local cancelCell = cellAddr[math_min(2, #cellAddr)] or (base + RS)
            return {
                proof = {
                    bytes                = size,
                    logicalCalls         = #calls,
                    nativeCalls          = count,
                    resultOffsets        = offsets,
                    logicalResultIndices = logical,
                    resultOffset         = offsets[count],
                    chainStart           = CH,
                    resultsOffset        = RS,
                    cancelCell           = cancelCell,
                    mode                 = "emitter",
                },
            }
        end

        -- Write a built worker frame into native memory at `base` (size `limit`).
        -- Default is the launcher emitter; S2_WORKER_FRAME_MODE="offline" forces
        -- the old byte-builder as a debugging fallback.
        function rt.write_worker_frame(base, limit, calls, snapshot_addr, exit_target)
            local built
            if type(N.new_emitter) == "function"
                and _G.S2_WORKER_FRAME_MODE ~= "offline" then
                built = build_emitter_worker_frame(base, limit, calls, exit_target)
            else
                built = M.build_worker_frame(base, limit, calls, SDK, MAIN, exit_target)
                built.proof.mode = built.proof.mode or "offline"
            end
            local p = built.proof
            if p.mode ~= "emitter" then
                rt.memset(base, 0, limit)
                rt.wr(base, built.jmpbuf)
                rt.wr(base + p.chainStart, built.regs_blob)
                rt.wr(base + p.resultsOffset, built.results_blob)
                rt.wr(base + p.jobsBase, built.jobs_blob)
                rt.wr(base + p.scratchBase, built.scratch_blob)
            end
            if snapshot_addr and snapshot_addr ~= 0 then
                rt.memcpy(snapshot_addr, base, p.bytes)
            end
            return built
        end

        -- Thread start path: stub 0xB3B50 calls the manager wrapper 0xAF800 with
        -- ThreadType* in x0/x19; 0xAF800 sets TLS and waits for state=3, then at
        -- 0xAF860 executes `ldp x0, x8, [x19, #0x60]; blr x8`.  After CreateThread
        -- returns, we overwrite the user entry slots +0x60=frame and +0x68=LONGJMP
        -- before StartThread; the PIVOT_ENTRY passed to CreateThread is a placeholder.
        --
        -- longjmp (sdk+0x477EA4) sets sp=jmpbuf+0x68 and br x30=jmpbuf+0x58, so the
        -- worker frame must place its chain in the jmpbuf exactly as build_worker_frame.
        local PIVOT_ENTRY   = SDK + 0x0AF860
        local TH_FRAME_SLOT = 0x60
        local TH_PC_SLOT    = 0x68
        local thread_resources = {}
        -- v1.3.3-opt: pool of joined threads' buffers (th/stack/chain),
        -- keyed by stack_size.  Wave steps create+join 11 workers each;
        -- reallocating and re-zeroing 256 KiB per worker per step was
        -- ~0.7 s/step of pure call_deep overhead.  Buffers are allocated
        -- untracked (track_override=false), so pooling across attempts
        -- cannot dangle into a freed tracker allocation.  A buffer only
        -- enters the pool after a clean join (rc=0, alias-unmap verified
        -- when enabled); failed/leaked threads keep the old leak path.
        local thread_pool = {}
        local THREAD_POOL_CAP = 16

        local function read_thread_manager()
            local _gs = string.rep("\0", 0x100)
            _G._rt_tm = _gs
            local _sa = N.str_addr(_gs) + 0x18
            N.call_deep(SDK + 0x489890, _sa, SDK + 0xB0C158, 8, 0, 0)
            local _mp = 0
            for _i = 7, 0, -1 do _mp = _mp * 256 + (_gs:byte(_i + 1) or 0) end
            if _mp == 0 or _mp < 0x10000 or _mp >= 281474976710656 then return 0 end
            return _mp + 0x68
        end
        local _cached_mgr = nil

        local function release_thread_resources(th)
            local rec = thread_resources[th]
            if not rec then return end
            thread_resources[th] = nil
            local pool = thread_pool[rec.stack_size]
            if not pool then pool = {}; thread_pool[rec.stack_size] = pool end
            if #pool < THREAD_POOL_CAP then
                pool[#pool + 1] = rec
            else
                rt.free_raw(rec.chain)
                rt.free_raw(rec.stack)
                rt.free_raw(rec.th)
            end
        end

        -- Create a native thread whose overwritten user entry runs `longjmp(frame)`,
        -- then returns the ThreadType* on success (0 on failure).
        function rt.create_thread_with_frame(frame, stack_size)
            stack_size = stack_size or 0x20000
            if not _cached_mgr or _cached_mgr == 0 then
                _cached_mgr = read_thread_manager()
            end
            local mgr = _cached_mgr
            if not mgr or mgr == 0 then return 0 end
            if not frame or frame == 0 then return 0 end
            local th, thread_stack, chain
            local pool = thread_pool[stack_size]
            if pool and #pool > 0 then
                local rec = pool[#pool]
                pool[#pool] = nil
                th, thread_stack, chain = rec.th, rec.stack, rec.chain
            else
                th = rt.alloc_page(0x2000, false)
                thread_stack = rt.alloc_page(stack_size, false)
                chain = rt.alloc_page(0x20000, false)
            end
            if th == 0 or thread_stack == 0 or chain == 0 then
                if chain ~= 0 then rt.free_raw(chain) end
                if thread_stack ~= 0 then rt.free_raw(thread_stack) end
                if th ~= 0 then rt.free_raw(th) end
                return 0
            end
            rt.memset(th, 0, 0x2000)
            local G_LOAD_X0 = MAIN + 0x076780
            local G_X5_CALL = SDK + 0x1A4708
            N.run_chain(function(E)
                local start = E.cursor
                E:call_native(SDK + 0x0AD440, th, PIVOT_ENTRY, 0, thread_stack, stack_size)
                for j = 1, #E.words do
                    if E.words[j][1] == start + 0x68 then E.words[j][2] = G_X5_CALL end
                end
                E.words[#E.words + 1] = {start + 0x120, 0}
                E.words[#E.words + 1] = {start + 0x130, 0}
                E.words[#E.words + 1] = {start + 0x138, 0}
                E.words[#E.words + 1] = {start + 0x140, 0}
                E.words[#E.words + 1] = {start + 0x148, 0}
                E.words[#E.words + 1] = {start + 0x150, 0}
                E.words[#E.words + 1] = {start + 0x158, G_LOAD_X0}
                E.cursor = start + 0x160
            end, chain + 0x1E000, chain + 0x20000)
            -- stash frame/pc in the ThreadType AFTER CreateThread finishes so the
            -- impl cannot clobber them before the thread is started
            rt.wr_u64(th + TH_FRAME_SLOT, frame)
            rt.wr_u64(th + TH_PC_SLOT, SDK + M.OFFSETS.SDK.LONGJMP)
            local desired_prio = tonumber(_G.S2_THREAD_PRIORITY or 0) or 0
            local observed_prio = 0
            if desired_prio ~= 0 then
                local old_prio = N.call_deep(SDK + M.OFFSETS.SDK.OS_CHANGE_PRIO,
                    th, desired_prio, 0, 0, 0)
                observed_prio = M.signed_ret(N.call_deep(
                    SDK + M.OFFSETS.SDK.THREAD_IMPL_GET_PRIORITY, 0, th, 0, 0, 0))
                rt.last_thread_priority_requested = desired_prio
                rt.last_thread_priority_observed = observed_prio
                if observed_prio ~= desired_prio then
                    rt.priority_mismatch_count = rt.priority_mismatch_count + 1
                end
                if N.log and (old_prio ~= 0 or observed_prio ~= desired_prio) then
                    N.log(string.format("[thread] prio old=%s observed=%s wanted=%d",
                        tostring(old_prio), tostring(observed_prio), desired_prio))
                end
            else
                rt.last_thread_priority_requested = 0
                rt.last_thread_priority_observed = 0
            end
            local start_ret = N.call_deep(SDK + 0xAF900, mgr, th, 0, 0, 0)
            local state = rt.rd_u8(th + 0x40)
            if state ~= 3 then
                -- A failed start is unrecoverable in this boot.  The kernel may
                -- still own th/alias stack, so never return those buffers to the
                -- host allocator here; fail closed and let the caller restart.
                _G.N2_LAST_THREAD_START_FAILURE = {
                    th = th,
                    state = state,
                    startRet = start_ret or 0,
                    frame = frame,
                }
                if N.log then
                    N.log(string.format("[thread] start failed state=%d th=0x%X start_ret=%s",
                        state, th, tostring(start_ret)))
                end
                return 0
            end
            if N.log and not _G.S2_QUIET_THREAD_LOG then
                N.log(string.format("[thread] start_ret=0x%X state=%d th=0x%X prio=%d",
                    start_ret or 0, state, th, observed_prio))
            end
            thread_resources[th] = {
                th = th,
                stack = thread_stack,
                chain = chain,
                stack_size = stack_size,
                priority = desired_prio,
                priorityObserved = observed_prio,
            }
            return th
        end

        -- Wait and destroy a thread that we created; returns 0=ok, 1=join failed,
        -- 2=alias stack remained mapped (only when verification is enabled).
        -- WaitThread/DestroyThread are void-style manager calls, so validate
        -- the ThreadType state instead of trusting their tail-call x0 value.
        function rt.join_thread(th)
            if not _cached_mgr or _cached_mgr == 0 then
                _cached_mgr = read_thread_manager()
            end
            if not th or th == 0 or not _cached_mgr or _cached_mgr == 0 then return 1 end
            local alias_active = rt.rd_u8(th + 0x41)
            local alias_va = rt.rd_u64(th + 0x50)
            N.call_deep(SDK + 0xAF960, _cached_mgr, th, 0, 0, 0)
            local alias_leaked = false
            if _G.S2_VERIFY_THREAD_UNMAP == true and alias_active ~= 0 and alias_va ~= 0 then
                local mapped, q = rt.memory_is_mapped(alias_va)
                if mapped then
                    alias_leaked = true
                    _G.N2_LAST_ALIAS_LEAK = {
                        address = alias_va,
                        base = q.base,
                        size = q.size,
                        memType = q.mem_type,
                        perm = q.perm,
                    }
                    if N.log then
                        N.log(string.format("[thread] alias-unmap failed addr=0x%X base=0x%X size=0x%X type=%d perm=0x%X",
                            alias_va, q.base, q.size, q.mem_type, q.perm))
                    end
                end
            end
            N.call_deep(SDK + 0xAF9C0, _cached_mgr, th, 0, 0, 0)
            if rt.rd_u8(th + 0x40) ~= 0 then return 1 end
            if alias_leaked then return 2 end
            release_thread_resources(th)
            return 0
        end

        -- Minimal smoke-test helper: creates a thread that runs `longjmp(frame)` of a
        -- prebuilt worker frame, joins it, and returns {th, joined}. Used by the
        -- single-worker test (never runs 13 threads here).
        function rt.create_thread_probe(frame, stack_size)
            local th = rt.create_thread_with_frame(frame, stack_size)
            if not th or th == 0 then return { th = 0, joined = 1 } end
            return { th = th, joined = rt.join_thread(th) }
        end

        return rt
    end
end

function R.bind_kh_api_workers(P, M, env)
    local rt            = env.rt
    local fs            = env.fs
    local ctx           = env.ctx
    local slots         = env.slots
    local kh_log        = env.kh_log
    local arena_alloc   = env.arena_alloc
    local track         = env.track
    local open_sd_card  = env.open_sd_card
    local sd_read_file  = env.sd_read_file
    local read_fs       = env.read_fs
    local export_handle = env.export_handle

    -- Bind 7 FS API worker threads
    local groups = {}
    for _, node in ipairs(ctx.threadRing) do
        if node.state == 3 and node.size == 0xC000 and node.argument == 0 then
            local k = tostring(node.entry)
            groups[k] = groups[k] or {}
            groups[k][#groups[k] + 1] = node
        end
    end
    local matched = nil
    for _, list in pairs(groups) do
        if #list == 7 then matched = list; break end
    end
    assert(matched, "KH: 7-thread API worker group not found")

    local out_id = arena_alloc(0x40)
    local GET_TID = rt.SDK + P.OFFSETS.SDK.SVC_GET_THREAD_ID
    local CANCEL  = rt.SDK + P.OFFSETS.SDK.SVC_CANCEL_SYNC
    local workers = {}
    local seen_handles = {}
    local export_error = nil
    local node_dump = {}
    for _, node in ipairs(matched) do
        node_dump[#node_dump + 1] = string.format("0x%x/0x%x",
            node.handle1b0 or 0, node.handle or 0)
    end
    kh_log("API worker nodes (1b0/1b8): " .. table.concat(node_dump, " "))
    for _, node in ipairs(matched) do
        local row = {
            address = node.address,
            entry   = node.entry,
        }
        if not export_error then
            -- Round 16: the FS process's own ThreadType layout differs from
            -- the game SDK's. Try +0x1B0 first (Civ-Autoloader's FS worker
            -- handle offset, working on this console), then +0x1B8 (game SDK
            -- offset; here it held small thread ids 0x49..0x4f whose export
            -- failed). Each candidate must export AND pass svcGetThreadId.
            local candidates = {}
            if node.handle1b0 and node.handle1b0 > 0 and node.handle1b0 < 0xFFFF8000 then
                candidates[#candidates + 1] = { off = "0x1b0", value = node.handle1b0 }
            end
            if node.handle and node.handle > 0 and node.handle < 0xFFFF8000
                and node.handle ~= node.handle1b0 then
                candidates[#candidates + 1] = { off = "0x1b8", value = node.handle }
            end
            local last_error = "API worker kernel handle invalid"
            local exported = false
            for _, cand in ipairs(candidates) do
                if not exported then
                    local ok_e, exp = pcall(export_handle, cand.value,
                        string.format("api-worker-%s-0x%x", cand.off, node.address))
                    if not ok_e then
                        last_error = cand.off .. ": " .. tostring(exp)
                    elseif not exp.handle or exp.handle <= 0 then
                        last_error = cand.off .. ": empty export handle"
                    elseif seen_handles[exp.handle] then
                        pcall(rt.close_handle, exp.handle)
                        last_error = cand.off .. ": duplicate export handle"
                    else
                        rt.wr_u64(out_id, 0)
                        local rc = P.u32_norm(rt.N.call_deep(GET_TID, out_id, exp.handle, 0, 0, 0))
                        local tid = rt.rd_u64(out_id)
                        if rc ~= 0 or tid == 0 then
                            pcall(rt.close_handle, exp.handle)
                            last_error = string.format("%s: GetThreadId rc=0x%x tid=0x%x", cand.off, rc, tid)
                        else
                            seen_handles[exp.handle] = true
                            row.id = tid
                            row.handle = exp.handle
                            row.sourceHandle = cand.value
                            row.handleOffset = cand.off
                            exported = true
                        end
                    end
                end
            end
            if not exported then export_error = last_error end
        end
        workers[#workers + 1] = row
    end
    if export_error then
        for _, row in ipairs(workers) do
            if row.handle and row.handle ~= 0 then
                pcall(rt.close_handle, row.handle)
                row.handle = nil
            end
        end
        ctx.apiWorkerHandleFree = true
        kh_log("7 API workers bound handle-free: " .. export_error)
    else
        for _, row in ipairs(workers) do
            local crc = P.u32_norm(rt.N.call_deep(CANCEL, row.handle, 0, 0, 0, 0))
            assert(crc == 0, "KH: API worker cancel rejected rc=" .. tostring(crc))
        end
        ctx.apiWorkerHandleFree = false
        kh_log(string.format("7 API workers bound with KThread handles (+%s, handle[1]=0x%x tid[1]=0x%x)",
            tostring(workers[1] and workers[1].handleOffset),
            workers[1] and workers[1].handle or 0,
            workers[1] and workers[1].id or 0))
    end
    ctx.apiWorkers = workers
    return ctx.apiWorkers, export_error
end

function R.prepare_kh_workers_and_donor(P, M, env)
    local rt            = env.rt
    local fs            = env.fs
    local ctx           = env.ctx
    local slots         = env.slots
    local kh_log        = env.kh_log
    local arena_alloc   = env.arena_alloc
    local track         = env.track
    local open_sd_card  = env.open_sd_card
    local sd_read_file  = env.sd_read_file
    local read_fs       = env.read_fs

    R.bind_kh_api_workers(P, M, env)

    -- Capture `main.npdm` from CodeFS & stage `/main` + `/main.npdm` into donor `save:`
    local function send_with_context(obj_id, opts)
        local cpkt = P.build_context_packet({
            cmd    = opts.cmd,
            object = obj_id,
            token  = opts.token or 0x00200001,
            input  = opts.input or "",
            x      = opts.x,
            b      = opts.b,
        })
        local paddr = opts.pkt or slots.pkt
        rt.memset(paddr, 0, 0x200)
        rt.wr(paddr, cpkt)
        local trc = rt.send_ipc(ctx.inspectionDomain.handle, paddr)
        local r64b = rt.rd(paddr, 64)
        local res, added, sfco_idx = -1, 0, -1
        if trc == 0 then
            for w = 0, 14 do
                if P.u32(r64b, w * 4) == P.SFCO_MAGIC then
                    sfco_idx = w
                    res      = P.u32(r64b, (w + 1) * 4)
                    local a  = P.u32(r64b, (w + 4) * 4)
                    if a > 0 and a <= 0x4000 then added = a end
                    break
                end
            end
        end
        return {transport = trc, result = res, added = added, sfcoIdx = sfco_idx, raw = r64b}
    end

    local code_obj = ctx.instantCodeFsAdded
    rt.wr_str(slots.path, "/main.npdm")
    local opened = send_with_context(code_obj, {
        cmd   = 8,
        x     = {{addr = slots.path, size = 0x301}},
        input = P.u32s(1)
    })
    assert(opened.transport == 0 and opened.result == 0 and opened.added > 0, "KH: open /main.npdm failed")
    local fobj = opened.added
    local sz_rep = send_with_context(fobj, {cmd = 4, pkt = slots.pkt2})
    assert(sz_rep.transport == 0 and sz_rep.result == 0 and sz_rep.sfcoIdx >= 0, "KH: size /main.npdm failed")
    local npdm_size = P.u64(sz_rep.raw, (sz_rep.sfcoIdx + 2) * 4)
    if npdm_size <= 0 or npdm_size > 0x100000 then
        npdm_size = P.u64(sz_rep.raw, (sz_rep.sfcoIdx + 4) * 4)
    end
    assert(npdm_size > 0 and npdm_size <= 0x100000, "KH: implausible main.npdm size")

    local rrep = send_with_context(fobj, {
        cmd   = 0,
        token = 0x00280001,
        input = P.u64s(0) .. P.u64s(0) .. P.u64s(npdm_size),
        b     = {{addr = slots.data, size = npdm_size, attr = 1}}
    })
    fs.close_domain_object_now(ctx.inspectionDomain.handle, fobj, slots.pkt2)
    assert(rrep.transport == 0 and rrep.result == 0, "KH: read /main.npdm failed")
    local npdm_str = rt.rd(slots.data, npdm_size)

    local sdh = open_sd_card()
    local ro_main = sd_read_file(sdh, M.SD_MANIFEST.ro.path, 0x100000)

    local save_m = fs.open_mount("save")
    assert(save_m and save_m.handle ~= 0, "KH: open save mount for donor failed")
    local dh = track(save_m.handle, "donor-save")

    local function save_file_matches(fh, expected_str)
        local at = 0
        local total = #expected_str
        while at < total do
            local take = math_min(0x10000, total - at)
            local r_pkt = P.packet(0, P.u64s(0) .. P.u64s(at) .. P.u64s(take), {
                b = {{addr = slots.data, size = take, mode = 1}}
            })
            local rr = fs.send_packet(fh, r_pkt, slots.pkt)
            if rr.transport ~= 0 or rr.result ~= 0 then return false end
            if rt.rd(slots.data, take) ~= str_sub(expected_str, at + 1, at + take) then
                return false
            end
            at = at + take
        end
        return true
    end

    local files_to_stage = {
        {name = "main.npdm", str = npdm_str},
        {name = "main",      str = ro_main.str}
    }
    local all_reused = true
    for _, item in ipairs(files_to_stage) do
        local path_s = "/" .. item.name
        local ex = fs.ipc_get_entry_type(dh, path_s, 0x301)
        local reused = false
        if ex.transport == 0 and ex.result == 0 then
            local fh = fs.ipc_open_file(dh, path_s, 1, 0x301)
            if fh ~= 0 then
                local fsz = fs.ipc_file_get_size(fh)
                if fsz == #item.str and save_file_matches(fh, item.str) then
                    reused = true
                end
                rt.close_handle(fh)
            end
            if not reused and _G.S2_DONOR_FAST_CACHE ~= true then
                fs.ipc_delete_file(dh, path_s)
                fs.ipc_commit(dh)
            end
        end
        if not reused then all_reused = false end
        if not reused then
            assert(fs.ipc_create_file(dh, path_s, #item.str) == 0, "KH: create donor " .. path_s .. " failed")
            local fh = fs.ipc_open_file(dh, path_s, 3, 0x301)
            assert(fh ~= 0, "KH: open donor " .. path_s .. " for write failed")
            local at = 0
            local total = #item.str
            while at < total do
                local take = math_min(0x10000, total - at)
                local chunk = str_sub(item.str, at + 1, at + take)
                rt.wr(slots.data, chunk)
                local w_pkt = P.packet(1, P.u32s(1) .. P.u32s(0) .. P.u64s(at) .. P.u64s(take), {
                    a = {{addr = slots.data, size = take, mode = 1}}
                })
                local wr_rep = fs.send_packet(fh, w_pkt, slots.pkt)
                if wr_rep.transport ~= 0 or wr_rep.result ~= 0 then
                    rt.close_handle(fh)
                    error("KH: write donor " .. path_s .. " failed")
                end
                at = at + take
            end
            local match_ok = save_file_matches(fh, item.str)
            rt.close_handle(fh)
            assert(match_ok, "KH: donor " .. path_s .. " readback differs")
        end
    end
    if _G.S2_DONOR_FAST_CACHE == true and all_reused then
        kh_log("donor cache hit: 0 writes, 0 commits (save /main + /main.npdm verified)")
    else
        assert(fs.ipc_commit(dh) == 0, "KH: commit donor failed")
    end

    local conv = fs.send_packet(dh, P.domain_control(0, ""), slots.pkt)
    assert(conv.transport == 0 and conv.result == 0, "KH: donor ConvertToDomain failed")
    local donor_root = P.u32(conv.data, 0)

    local function resolve_row(root_id, rname)
        local eaddr = ctx.layout.table + (root_id - 1) * 0x30
        local eb    = read_fs(eaddr, 0x30)
        local obj   = P.u64(eb, 0x20)
        local hdr   = read_fs(obj, 0x40)
        return {
            name      = rname,
            root      = root_id,
            entry     = eaddr,
            domain    = P.u64(eb, 0x18),
            object    = obj,
            metadata  = P.u64(eb, 0x28),
            vptr      = P.u64(hdr, 0),
            entryTail = str_sub(eb, 0x19, 0x30)
        }
    end
    ctx.codeRow  = resolve_row(code_obj, "code")
    ctx.donorRow = resolve_row(donor_root, "donor")
    assert(ctx.donorRow.metadata == ctx.codeRow.metadata and ctx.donorRow.vptr == ctx.codeRow.vptr,
        "KH: donor and CodeFS adapter types differ")
    kh_log(string.format("donor ready root=0x%x vptr=0x%x", donor_root, ctx.donorRow.vptr))
end

return R
