-- s2_kaihen.lua — Standalone kaiHEN Stage (SD Mount, RO Swap, Bootstrap NRO & Alias Retire)
-- Target: Switch 2 (Ounce) — Nora 2 Demo (Artemis Lua 5.1 VM)

local P = require("s2_prim")

local M = {}

local math_ceil  = math.ceil
local math_min   = math.min
local str_byte   = string.byte
local str_char   = string.char
local str_sub    = string.sub
local str_rep    = string.rep
local str_format = string.format
local tbl_concat = table.concat

-- Title IDs as 8-byte little-endian binary strings and numeric low/high
M.RO_TITLE_NUM  = 0x0400000000000037 -- Note: bit 58 is 0x0400000000000000; use 8-byte LE string!
M.RO_TITLE_STR  = str_char(0x37, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x04)
M.HEN_TITLE_STR = str_char(0x3a, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x04)

M.SD_MANIFEST = {
    bootstrap = {path = "/kaihen/bin/bootstrap.bin", optional = false},
    ro = {path = "/kaihen/bin/ro/main", optional = false},
    hen = {path = "/kaihen/bin/hen/main", optional = false},
    game = {path = "/kaihen/bin/game/main", optional = false},
    hbmenu = {path = "/hbmenu.nro", optional = true},
    programs = {path = "/switch/ounceshell/ounceshell.nro", optional = true},
    lib = {path = "/kaihen/lib/libounce.so.1", optional = true},
    sysjson = {path = "/kaihen/system.json", optional = true},
    attach = {path = "/kaihen/bin/attach/subsdk", optional = true},
    creport = {path = "/kaihen/bin/creport/rtld", optional = true},
    hpak = {path = "/switch/hpak.nro", optional = true},
}

-- Canonical first (Civ-Autoloader 1.7.8), then README legacy path, then the
-- official 1.0.0 release zip's root bootstrap.bin dropped straight on SD root.
M.BOOTSTRAP_CANDIDATES = {
    "/kaihen/bin/bootstrap.bin",
    "/kaihen/bootstrap.bin",
    "/bootstrap.bin",
}

-- Pure FNV-1a 32-bit fingerprint (matches Civ-Autoloader autoloader-donor.mjs).
-- 32-bit multiplication by 0x01000193 is done in 16-bit limbs so every partial
-- product stays well below 2^53 in Lua 5.1 doubles.
function M.fnv1a32_hex(str)
    local h = 0x811c9dc5
    local n = #str
    for i = 1, n do
        h = P.bxor32(h, str_byte(str, i))
        local lo = h % 65536
        local hi = math.floor(h / 65536)
        local new_lo = lo * 0x0193
        local carry = math.floor(new_lo / 65536)
        local new_hi = (hi * 0x0193 + lo * 0x0100 + carry) % 65536
        h = new_hi * 65536 + (new_lo % 65536)
    end
    return str_format("%08x", h)
end

-- Read-only Stage C preflight.  It never writes kernel/endpoint state and never
-- renames/moves SD files; it only validates the promoted state exported by Stage B
-- and reports the layout candidates needed before enabling the full Stage C chain.
function M.preflight(rt, fs, log_fn)
    local function log(msg) if log_fn then log_fn(msg) end end
    local state = _G.fsKaihen
    if not state then
        log("PREFLIGHT: _G.fsKaihen missing")
        return {ok = false, reason = "missing-stage-b-state"}
    end
    local need = {"domainSession", "candidateHandle", "endpoint", "domainLayout"}
    for _, key in ipairs(need) do
        if state[key] == nil then
            log("PREFLIGHT: missing field " .. key)
            return {ok = false, reason = "missing-" .. key}
        end
    end
    local layout = state.domainLayout
    log(string.format("PREFLIGHT: state domainHandle=0x%x root=0x%x candidate=0x%x",
        state.domainSession.handle or 0, state.domainSession.rootObj or 0,
        state.candidateHandle or 0))
    log(string.format("PREFLIGHT: layout manager=0x%x table=0x%x rootVptr=0x%x capture=0x%x..0x%x",
        layout.manager or 0, layout.table or 0, layout.rootVptr or 0,
        layout.captureStart or 0, layout.captureEnd or 0))
    log(string.format("PREFLIGHT: endpoint array=0x%x owner=0x%x dataOff=0x%x entryOff=0x%x",
        state.endpoint.array or 0, state.endpoint.owner or 0,
        state.endpoint.dataOffset or 0, state.endpoint.dataEntryOffset or 0))

    local mem_buf = rt.alloc_page(0x202000, false)
    rt.memset(mem_buf, 0xA5, 0x200000)
    local mem_read = fs.ipc_storage_read(state.candidateHandle, 0, 0x200000, mem_buf)
    log(string.format("PREFLIGHT: memcheck err=0x%x first=%s last=%s",
        mem_read.error or 0, P.hex(rt.rd(mem_buf, 16)), P.hex(rt.rd(mem_buf + 0x1ffff0, 16))))

    -- Read-only SD manifest check.  Try the promoted domain session with the
    -- exported root first; only fall back to one domain0 conversion if needed.
    local sdh = nil
    local ok_sd, err_sd = pcall(function()
        local function handle_from_reply(label, rep)
            if rep.transport ~= 0 or rep.result ~= 0 then
                log(string.format("PREFLIGHT: %s transport=%s result=0x%x moves=%d objects=%d",
                    label, tostring(rep.transport), rep.result or 0xFFFFFFFF,
                    #(rep.moves or {}), #(rep.objects or {})))
                return 0
            end
            if rep.moves and rep.moves[1] then
                log(string.format("PREFLIGHT: %s move=0x%x", label, rep.moves[1]))
                return rep.moves[1]
            end
            if rep.objects and rep.objects[1] then
                local h = fs.clone_object(state.domainSession.handle, rep.objects[1])
                log(string.format("PREFLIGHT: %s object=0x%x clone=0x%x",
                    label, rep.objects[1], h or 0))
                return h or 0
            end
            log(string.format("PREFLIGHT: %s no handle (moves=%d objects=%d)",
                label, #(rep.moves or {}), #(rep.objects or {})))
            return 0
        end

        local drep = fs.send_packet(state.domainSession.handle,
            P.domain_packet(state.domainSession.rootObj, 18, ""), nil,
            { domain = true, data_size = 0 })
        sdh = handle_from_reply("domain-cmd18", drep)

        if sdh == 0 then
            local dom0 = fs.send_packet(state.domainSession.handle, P.domain_control(0, ""))
            if dom0.transport ~= 0 or dom0.result ~= 0 or not dom0.data or #dom0.data < 4 then
                error(string.format("domain0 transport=%s result=0x%x",
                    tostring(dom0.transport), dom0.result or 0xFFFFFFFF))
            end
            local live_root = P.u32(dom0.data, 0)
            log(string.format("PREFLIGHT: domain0 root=0x%x exportedRoot=0x%x",
                live_root, state.domainSession.rootObj or 0))
            local plain = fs.clone_object(state.domainSession.handle, live_root)
            if plain == 0 then error("clone plain root failed") end

            local probe = fs.send_packet(plain, P.packet(1009, ""))
            log(string.format("PREFLIGHT: plain-cmd1009 transport=%s result=0x%x",
                tostring(probe.transport), probe.result or 0xFFFFFFFF))

            local prep = fs.send_packet(plain, P.packet(18, ""))
            sdh = handle_from_reply("plain-cmd18", prep)
            if sdh == 0 then
                local alt = fs.send_packet(plain, P.domain_control(18, ""))
                sdh = handle_from_reply("plain-control18", alt)
            end
            if sdh == 0 and type(fs.send_packet_tls) == "function" then
                local tls = fs.send_packet_tls(plain, P.packet(18, ""))
                sdh = handle_from_reply("plain-tls18", tls)
            end
            if plain ~= sdh then rt.close_handle(plain) end
        end
        if sdh == 0 then error("all SD-open paths failed") end
    end)
    if not ok_sd then
        log("PREFLIGHT: SD open failed: " .. tostring(err_sd))
        return {ok = false, reason = "sd-open-failed"}
    end
    local boot_candidates = M.BOOTSTRAP_CANDIDATES
    local boot_found = nil
    for _, path in ipairs(boot_candidates) do
        local e = fs.ipc_get_entry_type(sdh, path, 0x301)
        log(string.format("PREFLIGHT: bootstrap candidate %s transport=%s result=0x%x",
            path, tostring(e.transport), e.result or 0xFFFFFFFF))
        if e.transport == 0 and e.result == 0 then
            boot_found = path
            break
        end
    end
    if boot_found then
        M.SD_MANIFEST.bootstrap.path = boot_found
        log("PREFLIGHT: bootstrap path=" .. boot_found)
    end

    local missing, present = {}, {}
    local first_probe_error = nil
    for name, item in pairs(M.SD_MANIFEST) do
        local e = fs.ipc_get_entry_type(sdh, item.path, 0x301)
        local exists = (e.transport == 0 and e.result == 0)
        if exists then
            present[#present + 1] = name
        elseif not item.optional then
            missing[#missing + 1] = item.path
            if not first_probe_error then
                first_probe_error = {
                    path = item.path,
                    transport = e.transport or 0,
                    result = e.result or 0xFFFFFFFF,
                }
            end
        end
    end
    table.sort(present)
    table.sort(missing)
    if first_probe_error then
        log(string.format("PREFLIGHT: SD probe error path=%s transport=%s result=0x%x",
            first_probe_error.path, tostring(first_probe_error.transport),
            first_probe_error.result))
    end
    log(string.format("PREFLIGHT: SD present=[%s] missing=[%s]",
        table.concat(present, ","), table.concat(missing, ",")))
    rt.close_handle(sdh)
    if #missing > 0 then
        return {ok = false, reason = "sd-required-missing", missing = missing}
    end

    -- Report the exact thread-ring / layout offsets currently assumed by Stage C.
    -- These are observations only; the full chain remains fail-closed until all
    -- values are calibrated and the thread/event adapters are ported.
    log(string.format("PREFLIGHT: assumed manager+0x410 waiters, manager+0xd48 slots, rootVptr-0x7d78 holder"))
    log(string.format("PREFLIGHT: assumed sdk=captureStart+0x500000, ring sdk+0x830, sm sdk+0x12a0"))
    return {ok = true, present = present, missing = missing}
end

-- 24-byte TryWait adapter:
--   0x927df000: and x0, x0, #~7
--   0x58000070: ldr x16, .+0x10
--   0xd61f0200: br  x16
--   0xd503201f: nop
--   .quad       try_wait_addr (SDK + 0x137110)
function M.try_wait_adapter_bytes(try_wait_addr)
    return P.u32s(0x927df000)
        .. P.u32s(0x58000070)
        .. P.u32s(0xd61f0200)
        .. P.u32s(0xd503201f)
        .. P.u64s(try_wait_addr)
end

-- Build 0x12000-byte NRO0 image (matches start-hen.cjs makeBootstrapImage & ro.mjs buildNroImage)
function M.build_nro_image(text_bytes, opts)
    opts = opts or {}
    local text_str = P.bytes_to_str(text_bytes)
    if #text_str > 0xFF80 then
        error("Native bootstrap exceeds text segment")
    end
    local img = str_rep("\0", 0x12000)
    if not opts.zero_prefix then
        img = P.put_u32(img, 0x00, 0x14000020)
        img = P.put_u32(img, 0x04, 0xF0)
        img = P.put_bytes(img, 0x08, "HOMEBREW")
    end
    img = P.put_bytes(img, 0x10, "NRO0")
    img = P.put_u32(img, 0x18, 0x12000)
    img = P.put_u32(img, 0x24, 0x10000)
    img = P.put_u32(img, 0x28, 0x10000)
    img = P.put_u32(img, 0x2C, 0x1000)
    img = P.put_u32(img, 0x30, 0x11000)
    img = P.put_u32(img, 0x34, 0x1000)
    img = P.put_u32(img, 0x38, 0x1000)
    img = P.put_bytes(img, 0x80, text_str)
    return img
end

-- Build 432-byte BootstrapArgs struct (matches start-hen.cjs:112-157 & bootstrap.mjs:250-299)
function M.build_bootstrap_args(spec)
    local buf = str_rep("\0", 432)
    -- offset 0 (0x000): candidateHandle (u32)
    buf = P.put_u32(buf, 0, spec.candidateHandle or 0)
    -- offset 8 (0x008): dataOffset (u64, default 0x4000)
    buf = P.put_u64(buf, 8, spec.dataOffset or 0x4000)
    -- offset 16 (0x010): dataEntryOffset + 0x20 (u64, default 0xB0)
    buf = P.put_u64(buf, 16, spec.pointerFieldOffset or ((spec.dataEntryOffset or 0x90) + 0x20))

    -- offset 24..119 (0x018..0x077): Gate fields (row.address, rowVptr, row.domain, row.metadata, row.request, 7 waiters)
    local row = spec.row or {}
    local row_vptr = spec.rowVptr or row.vptr or (row.raw and str_sub(P.unhex(row.raw), 1, 8)) or 0
    buf = P.put_u64(buf, 24, row.address or 0)
    buf = P.put_u64(buf, 32, row_vptr)
    buf = P.put_u64(buf, 40, row.domain or 0)
    buf = P.put_u64(buf, 48, row.metadata or 0)
    buf = P.put_u64(buf, 56, row.request or 0)
    local waiters = spec.waiters or {}
    for i = 1, 7 do
        buf = P.put_u64(buf, 64 + (i - 1) * 8, waiters[i] or 0)
    end

    -- offset 120..147 (0x078..0x093): 7 API worker handles (u32 each)
    local api_workers = spec.apiWorkers or {}
    local worker_fallback = spec.event and spec.event.write or 0
    for i = 1, 7 do
        local worker = api_workers[i]
        local wh
        if type(worker) == "table" then
            wh = worker.handle or 0
        else
            wh = worker or 0
        end
        if wh == 0 then wh = worker_fallback end
        buf = P.put_u32(buf, 120 + (i - 1) * 4, wh)
    end

    -- offset 148..171 (0x094..0x0AB): [row.receive, row.wait, event.sourceHandle, exportedHandle, event.read, event.write]
    local ev = spec.event or {}
    local handles6 = {
        row.receive or 0,
        row.wait or 0,
        ev.sourceHandle or 0,
        spec.exportedHandle or 0,
        ev.read or 0,
        ev.write or 0
    }
    for i = 1, 6 do
        buf = P.put_u32(buf, 148 + (i - 1) * 4, handles6[i])
    end

    -- offset 176..239 (0x0B0..0x0EF): Mount fields
    local donor = spec.donor or {}
    local hen_title = spec.henTitle or M.HEN_TITLE_STR
    buf = P.put_u64(buf, 176, spec.table or 0)
    buf = P.put_u64(buf, 184, spec.loaderDomain or 0)
    buf = P.put_u64(buf, 192, spec.loaderEntryIndex or 0)
    buf = P.put_u64(buf, 200, donor.entry or 0)
    buf = P.put_u64(buf, 208, donor.object or 0)
    buf = P.put_u64(buf, 216, donor.metadata or 0)
    buf = P.put_u64(buf, 224, donor.vptr or 0)
    buf = P.put_u64(buf, 232, hen_title)

    -- offset 240..299: PM, flags, pthread pointers, sm, ro, fsRoot
    local pm = spec.pm or {}
    buf = P.put_u32(buf, 240, pm.shell or 0)
    buf = P.put_u32(buf, 244, pm.monitor or 0)
    buf = P.put_u64(buf, 248, hen_title)
    buf = P.put_u32(buf, 256, spec.flags or 0x14)
    buf = P.put_u8(buf,  260, spec.storageId or 3)
    buf = P.put_u64(buf, 264, spec.pthreadCreate or 0)
    buf = P.put_u64(buf, 272, spec.pthreadTryWait or 0)
    buf = P.put_u64(buf, 280, spec.pthreadJoin or 0)
    buf = P.put_u32(buf, 288, pm.sm or 0)
    buf = P.put_u32(buf, 292, spec.roHandle or 0)
    buf = P.put_u32(buf, 296, spec.fsRoot or 0)

    -- offset 300..395: packagePath ("@Sdcard:/kaihen/bin/hen/exefs.nsp")
    local pkg_path = spec.packagePath or "@Sdcard:/kaihen/bin/hen/exefs.nsp"
    buf = P.put_bytes(buf, 300, str_sub(pkg_path, 1, 95))

    -- offset 396..407: fsProcess, notifier, loaderCopy
    buf = P.put_u32(buf, 396, spec.fsProcessHandle or 0)
    buf = P.put_u32(buf, 400, spec.notifierHandle or 0)
    buf = P.put_u32(buf, 404, spec.loaderCopyHandle or 0)

    return buf
end

-- ---------------------------------------------------------------------------
-- Clean application exit (Civ-Autoloader 1.7.5+ nn::oe::ExitApplication)
-- Nora 2 SDK (base/unpacked/sdk.bin) verified offsets:
--   0x1E7010  nn::oe::ExitApplication(void): locks 0xB53F50 mutex, calls
--             nn::am::GetSelfController() (0xECD40), calls vtable+0x20 =
--             ISelfController::Exit (0xF1260); on non-zero Result calls
--             nn::diag::detail::AbortImpl, on 0 sleeps forever until AM kills us.
--   0xF1260   ISelfController::_nn_sf_sync_ExitEv: calls Process(core+8, cmd=0),
--             returns the u32 Result in w0 and NEVER calls AbortImpl on failure.
--   0xB0C410  pointer slot to nn::am::g_Interfaces ([ptr + 0x3A8] = selfController).
-- Calling 0xF1260 directly on a child thread avoids AbortImpl on failure: a
-- non-zero result comes back to Lua, which joins the child and leaves the
-- game open for manual close. On result == 0 the child sleeps forever while
-- AM cleanly terminates the game process.
-- ---------------------------------------------------------------------------
M.CLEAN_EXIT_OFFSETS = {
    exit_application = 0x1E7010,
    exit_app_sig     = "f30f1ef8fd7b01a9fd430091684b0090",
    exit_wrapper     = 0x0F1260,
    exit_wrap_sig    = "fd7bbfa9fd03009100200091",
    interfaces_slot  = 0xB0C410,
    self_offset      = 0x3A8,
}

-- Pure precheck verdict for offline tests (takes a byte-reader callback).
function M.clean_exit_precheck_pure(sdk, read_bytes, read_u64)
    if type(sdk) ~= "number" or sdk <= 0x100000 or sdk >= 281474976710656 then
        return false, "implausible sdk base"
    end
    local eo = M.CLEAN_EXIT_OFFSETS
    local b1 = read_bytes(sdk + eo.exit_application, #P.unhex(eo.exit_app_sig))
    if b1 ~= P.unhex(eo.exit_app_sig) then
        return false, "ExitApplication signature mismatch"
    end
    local b2 = read_bytes(sdk + eo.exit_wrapper, #P.unhex(eo.exit_wrap_sig))
    if b2 ~= P.unhex(eo.exit_wrap_sig) then
        return false, "ISelfController::Exit wrapper signature mismatch"
    end
    local g_int = read_u64(sdk + eo.interfaces_slot)
    if not g_int or g_int <= 0x100000 or g_int >= 281474976710656 then
        return false, "g_Interfaces pointer not initialized"
    end
    local self_ptr = read_u64(g_int + eo.self_offset)
    if not self_ptr or self_ptr <= 0x100000 or self_ptr >= 281474976710656 then
        return false, "GetSelfController cache not initialized"
    end
    local vptr = read_u64(self_ptr)
    if not vptr or vptr < sdk or vptr >= sdk + 0x2000000 then
        return false, "selfController vtable outside sdk"
    end
    local exit_slot = read_u64(vptr + 0x20)
    if exit_slot ~= (sdk + eo.exit_wrapper) then
        return false, "selfController vtable+0x20 is not Exit wrapper"
    end
    return true, self_ptr, exit_slot
end

function M.clean_exit_precheck(rt)
    local sdk = rt.SDK
    return M.clean_exit_precheck_pure(sdk, function(a, n) return rt.rd(a, n) end,
        function(a) return rt.rd_u64(a) end)
end

-- Invokes ISelfController::Exit on an nn::os child thread; returns true when
-- the Exit IPC succeeded (AM is terminating this process now). Never joins a
-- thread that may still be blocked in IPC/sleep.
function M.request_clean_exit(rt, log_fn)
    local function log(m) if log_fn then log_fn(m) end end
    local ok_pre, a, b = M.clean_exit_precheck(rt)
    if not ok_pre then
        log("CLEAN EXIT skipped by precheck: " .. tostring(a))
        return false, tostring(a)
    end
    local self_ptr, exit_fn = a, b
    log(str_format("CLEAN EXIT precheck ok self=0x%x Exit=0x%x; sending ISelfController::Exit (cmd 0)",
        self_ptr, exit_fn))
    local frame = rt.alloc_page(0x10000, false)
    if not frame or frame == 0 then
        return false, "alloc page for exit frame failed"
    end
    local built = rt.write_worker_frame(frame, 0x10000, {
        {fn = exit_fn, args = {self_ptr, 0, 0, 0}},
        -- Reached only after Exit returned (accepted or failed). Keep the
        -- child thread parked for 1 hour so AM can terminate the process
        -- without touching a torn-down stack; joined below on failure.
        {fn = rt.SDK + P.OFFSETS.SDK.SVC_SLEEP_THREAD, args = {3600000000000, 0, 0, 0}},
    }, nil, rt.SDK + P.OFFSETS.SDK.SVC_EXIT_THREAD)
    local th = rt.create_thread_with_frame(frame, 0x20000)
    if not th or th == 0 then
        rt.free_raw(frame)
        return false, "create exit thread failed"
    end
    local logical = built.proof.logicalResultIndices
    local cell0 = frame + built.proof.resultsOffset + (logical[1] or 0) * 8
    local cell1 = frame + built.proof.resultsOffset + (logical[2] or 1) * 8
    local deadline = rt.now_ms() + 3000
    local res0 = nil
    while rt.now_ms() < deadline do
        local c1 = rt.rd(cell1, 8)
        if c1 ~= P.SENTINEL_BYTES then
            res0 = P.u64(rt.rd(cell0, 8), 0)
            break
        end
        rt.wait_ms(10)
    end
    if res0 == 0 then
        -- AM accepted Exit and is closing the game. Stay in a benign loop so
        -- Lua never touches handles belonging to a dying process. Normally AM
        -- terminates the process in well under 1 s.
        local exit_deadline = rt.now_ms() + 10000
        while rt.now_ms() < exit_deadline do
            rt.wait_ms(200)
        end
        log("CLEAN EXIT: Exit accepted (Result=0) but process still alive after 10s; close Nora 2 manually")
        return false, "exit-accepted-but-process-still-alive"
    end
    -- Non-zero result or timeout: child thread is either already in the 1 h
    -- sleep (non-zero res0) or stuck in IPC. Never block main thread in join.
    if res0 ~= nil then
        log(str_format("CLEAN EXIT: ISelfController::Exit returned Result=0x%x; close Nora 2 manually", res0))
        return false, str_format("Exit returned 0x%x", res0)
    end
    log("CLEAN EXIT: no response within 3000ms (thread left parked); close Nora 2 manually")
    return false, "Exit timed out"
end

-- ---------------------------------------------------------------------------
-- 2. Stage C & D Live Execution on Promoted `_G.fsKaihen` Session
-- ---------------------------------------------------------------------------
-- Endpoint storage layer (exported for test_kh_read_fast.lua).  Owns the
-- candidate-storage descriptor/data access used by every Stage C read/write.
-- _G.S2_KH_READ_FAST (default off) merges the descriptor validation read and
-- the data read of a pointer-changing read_fs into one storage IPC (2 IPCs
-- instead of 3); the default path is unchanged.
function M._endpoint_layer(ctx, fs, rt, arena_alloc, log_fn)
    local state = ctx.state
    local ep_read_buf  = arena_alloc(0x4000)
    local ep_write_buf = arena_alloc(0x4000)
    local ep = {
        array           = state.endpoint.array,
        owner           = state.endpoint.owner,
        arrayLength     = state.endpoint.arrayLength or 0x5A0,
        dataOffset      = state.endpoint.dataOffset or 0x4000,
        dataEntryOffset = state.endpoint.dataEntryOffset or 0x90,
        pointer         = 0,
        armed           = false
    }
    local ep_combined_buf = nil
    if _G.S2_KH_READ_FAST == true and ep.dataOffset > ep.dataEntryOffset then
        ep_combined_buf = arena_alloc((ep.dataOffset - ep.dataEntryOffset) + 0x4000)
    end

    local function ep_storage_read(off, len)
        local r = fs.ipc_storage_read(ctx.candidateHandle, off, len, ep_read_buf)
        assert(r.transport == 0 and r.error == 0, "KH: ep storage read failed")
        return rt.rd(ep_read_buf, len)
    end

    local function ep_storage_write(off, data_str)
        rt.wr(ep_write_buf, data_str)
        local r = fs.ipc_storage_write(ctx.candidateHandle, off, ep_write_buf, #data_str)
        assert(r.transport == 0 and r.error == 0, "KH: ep storage write failed")
    end

    -- Phase 1 (faster): one descriptor read validates the header and the new
    -- pointer together, so a pointer-changing read costs 3 storage IPCs
    -- (pointer write, combined check, data) and a same-pointer read costs 1
    -- (data only).  Semantics are unchanged; every pointer change still
    -- re-validates the descriptor and the pointer readback.
    local function set_pointer(addr)
        if addr == ep.pointer then return end
        local t8 = P.u64s(addr)
        ep_storage_write(ep.dataEntryOffset + 0x20, t8)
        local entry_s = ep_storage_read(ep.dataEntryOffset, 0x30)
        assert(P.u64(entry_s, 0) == ep.dataOffset and P.u64(entry_s, 8) == 0x4000 and str_byte(entry_s, 0x11) == 1,
            "KH: retained data descriptor changed")
        assert(str_sub(entry_s, 0x21, 0x28) == t8, "KH: retained pointer readback differs")
        ep.pointer = addr
    end

    -- S2_KH_READ_FAST: pointer write + one storage read covering the
    -- descriptor entry (dataEntryOffset..dataOffset) and the data block, with
    -- the same descriptor/pointer readback asserts as set_pointer.  2 IPCs
    -- instead of 3.
    local function pointer_and_read(addr, len)
        local t8 = P.u64s(addr)
        local head_len = ep.dataOffset - ep.dataEntryOffset
        ep_storage_write(ep.dataEntryOffset + 0x20, t8)
        local r = fs.ipc_storage_read(ctx.candidateHandle, ep.dataEntryOffset, head_len + len, ep_combined_buf)
        assert(r.transport == 0 and r.error == 0, "KH: ep storage read failed")
        local entry_s = rt.rd(ep_combined_buf, 0x30)
        assert(P.u64(entry_s, 0) == ep.dataOffset and P.u64(entry_s, 8) == 0x4000 and str_byte(entry_s, 0x11) == 1,
            "KH: retained data descriptor changed")
        assert(str_sub(entry_s, 0x21, 0x28) == t8, "KH: retained pointer readback differs")
        ep.pointer = addr
        return rt.rd(ep_combined_buf + head_len, len)
    end

    local function read_fs(addr, len)
        local parts = {}
        local at = 0
        while at < len do
            local take = math_min(0x4000, len - at)
            if ep_combined_buf and (addr + at) ~= ep.pointer then
                parts[#parts + 1] = pointer_and_read(addr + at, take)
            else
                set_pointer(addr + at)
                parts[#parts + 1] = ep_storage_read(ep.dataOffset, take)
            end
            at = at + take
        end
        return tbl_concat(parts)
    end

    local function write_fs(addr, data_str)
        local at = 0
        while at < #data_str do
            local part = str_sub(data_str, at + 1, math_min(at + 0x4000, #data_str))
            set_pointer(addr + at)
            ep_storage_write(ep.dataOffset, part)
            assert(ep_storage_read(ep.dataOffset, #part) == part, "KH: write_fs readback differs")
            at = at + #part
        end
    end

    local function write_fs_unverified(addr, data_str)
        set_pointer(addr)
        ep_storage_write(ep.dataOffset, data_str)
    end

    local function compare_write_fs(addr, expected_str, replacement_str)
        local before = read_fs(addr, #expected_str)
        assert(before == expected_str, "KH: compare_write_fs precondition differs")
        write_fs(addr, replacement_str)
        local after = read_fs(addr, #replacement_str)
        assert(after == replacement_str, "KH: compare_write_fs readback differs")
    end

    local function arm_endpoint()
        local head  = ep_storage_read(0, 0x30)
        local entry = ep_storage_read(ep.dataEntryOffset, 0x30)
        assert(P.u64(head, 0) == 0 and P.u64(head, 8) == 0x4000, "KH: control bucket head invalid")
        assert(P.u64(entry, 0) == ep.dataOffset and P.u64(entry, 8) == 0x4000, "KH: data descriptor invalid")
        ep.pointer = P.u64(entry, 0x20)
        local ow
        if ep_combined_buf and ep.owner ~= ep.pointer then
            ow = pointer_and_read(ep.owner, 0x78)
        else
            set_pointer(ep.owner)
            ow = ep_storage_read(ep.dataOffset, 0x78)
        end
        assert(P.u64(ow, 0x48) == ep.array and P.u32(ow, 0x58) == 0, "KH: retained owner layout changed")
        set_pointer(ep.array)
        ep.armed = true
        ctx.ep = ep
        if log_fn then
            log_fn(str_format("endpoint armed array=0x%x owner=0x%x", ep.array, ep.owner))
        end
    end

    return {
        ep                  = ep,
        read_fs             = read_fs,
        write_fs            = write_fs,
        write_fs_unverified = write_fs_unverified,
        compare_write_fs    = compare_write_fs,
        arm_endpoint        = arm_endpoint,
    }
end

function M.run_kaihen(rt, fs, log_fn)
    local function kh_log(msg)
        if log_fn then log_fn("KH: " .. msg) end
    end

    local state = _G.fsKaihen
    assert(state and state.domainSession and state.candidateHandle and state.endpoint and state.domainLayout,
        "KH: _G.fsKaihen is missing; run Stage B promotion first")

    _G.__KH = _G.__KH or {stages = {}}
    if _G.__KH.stages.launch or _G.__KH.stages.complete then
        error("KH: this boot already ran a kaiHEN launch attempt — power-cycle first")
    end

    -- Reclaim any handles leaked by an earlier failed kaiHEN attempt
    if type(_G.__KH_TRACKED) == "table" and #_G.__KH_TRACKED > 0 then
        for i = #_G.__KH_TRACKED, 1, -1 do
            pcall(rt.close_handle, _G.__KH_TRACKED[i].handle)
        end
        _G.__KH_TRACKED = nil
        _G.__KH.sd = nil
    end

    local arena_base = _G.__KH_ARENA or rt.alloc_page(0x180000, false)
    assert(arena_base ~= 0, "KH: arena alloc failed")
    _G.__KH_ARENA = arena_base
    local arena_next = 0x1000
    local function arena_alloc(bytes)
        local pages = math_ceil(bytes / 0x1000)
        local addr  = arena_base + arena_next
        arena_next  = arena_next + pages * 0x1000
        assert(arena_next <= 0x180000, "KH: arena exhausted")
        rt.memset(addr, 0, pages * 0x1000)
        return addr
    end

    local slots = {
        pkt  = arena_alloc(0x2000),
        pkt2 = arena_alloc(0x2000),
        path = arena_alloc(0x1000),
        data = arena_alloc(0x10000),
        info = arena_alloc(0x2000),
    }

    local ctx = {
        state           = state,
        fspSrv          = {handle = state.domainSession.handle, rootObj = state.domainSession.rootObj},
        candidateHandle = state.candidateHandle,
        handles         = {},
        slots           = slots,
        arenaAlloc      = arena_alloc,
    }

    local function track(h, label)
        h = P.u32_norm(h)
        assert(h > 0 and h < 0xFFFF8000, "KH: invalid handle from " .. tostring(label))
        ctx.handles[#ctx.handles + 1] = {handle = h, label = label}
        _G.__KH_TRACKED = _G.__KH_TRACKED or {}
        _G.__KH_TRACKED[#_G.__KH_TRACKED + 1] = {handle = h, label = label}
        return h
    end

    -- Open plain root clone & SD card (`cmd 18` OpenSdCardFileSystem)
    local function open_sd_card()
        if _G.__KH.sd and _G.__KH.sd ~= 0 then return _G.__KH.sd end
        if not ctx.fsRootPlain then
            local plain = fs.clone_object(ctx.fspSrv.handle, ctx.fspSrv.rootObj)
            assert(plain ~= 0, "KH: plain root clone failed")
            ctx.fsRootPlain = track(plain, "fs-root-plain")
        end
        local rep = fs.send_packet(ctx.fsRootPlain, P.packet(18, ""), slots.pkt)
        assert(rep.transport == 0 and rep.result == 0 and #rep.moves == 1, "KH: OpenSdCardFileSystem failed")
        local sdh = track(rep.moves[1], "sdcard")
        _G.__KH.sd = sdh
        return sdh
    end

    local function open_save_filesystem()
        local D = require("fsdirect")
        local mount = D.find_mount(nil, nil, "save")
        assert(mount and mount.accessor and mount.accessor ~= 0,
            "KH: save mount accessor missing")
        local ab = rt.safe_read(mount.accessor, 0x30)
        assert(ab, "KH: save accessor read failed")
        local impl = P.u64(ab, 0x28)
        local ib = rt.safe_read(impl, 0x10)
        local inner = ib and P.u64(ib, 0x08) or 0
        local nb = inner ~= 0 and rt.safe_read(inner, 0x20) or nil
        local mgr = nb and P.u64(nb, 0x10) or 0
        local obj = nb and P.u32(nb, 0x18) or 0
        local mb = mgr ~= 0 and rt.safe_read(mgr, 0x50) or nil
        local head = mb and P.u64(mb, 0x40) or 0
        local hb = head ~= 0 and rt.safe_read(head, 4) or nil
        local borrowed = hb and P.u32(hb, 0) or 0
        assert(obj ~= 0 and borrowed ~= 0 and borrowed < 0xFFFF8000,
            "KH: save domain handle/object unavailable")
        local saved = fs.clone_object(borrowed, obj)
        assert(saved ~= 0, "KH: save filesystem clone failed")
        kh_log(str_format("save filesystem borrowed=0x%x object=0x%x clone=0x%x",
            borrowed, obj, saved))
        return saved
    end

    -- Stage B stays identical (s2_rt remains 42,688B), while post-promotion
    -- callers of fs.open_mount("save") transparently use the verified save
    -- domain clone instead of the Nora 2 mount handle (which is zero).
    local original_open_mount = fs.open_mount
    fs.open_mount = function(name)
        if name == nil or name == "save" then
            local handle = open_save_filesystem()
            if handle and handle ~= 0 then
                return {handle = handle, mount = {name = "save"}}
            end
        end
        return original_open_mount(name)
    end

    local function sd_read_file(sdh, path_str, max_len)
        local fh, oerr = fs.ipc_open_file(sdh, path_str, 1, 0x301)
        assert(fh ~= 0, "KH: open SD file " .. path_str .. " failed: " .. P.hex32(oerr))
        local fsize = fs.ipc_file_get_size(fh)
        if not fsize or fsize <= 0 or fsize > (max_len or 0x100000) then
            rt.close_handle(fh)
            error("KH: SD file size invalid for " .. path_str)
        end
        local parts = {}
        local at = 0
        while at < fsize do
            local take = math_min(0x10000, fsize - at)
            local rpkt = P.packet(0, P.u64s(0) .. P.u64s(at) .. P.u64s(take), {
                b = {{addr = slots.data, size = take, mode = 1}}
            })
            local rrep = fs.send_packet(fh, rpkt, slots.pkt)
            if rrep.transport ~= 0 or rrep.result ~= 0 then
                rt.close_handle(fh)
                error("KH: SD file read failed for " .. path_str)
            end
            parts[#parts + 1] = rt.rd(slots.data, take)
            at = at + take
        end
        rt.close_handle(fh)
        local full = tbl_concat(parts)
        return {str = full, size = fsize}
    end

    local function verify_and_relocate_sd()
        local sdh = open_sd_card()
        local skip_probe = fs.ipc_get_entry_type(sdh, "/kaihen/civswitchfs-skipcheck", 0x301)
        ctx.sdSkipCheck = (skip_probe.transport == 0 and skip_probe.result == 0)

        local function has_entry(p, want_type)
            local e = fs.ipc_get_entry_type(sdh, p, 0x301)
            return e.transport == 0 and e.result == 0 and (not want_type or e.type == want_type)
        end

        local function merge_tree(sdir, ddir)
            if ddir ~= "/" then fs.ipc_create_directory(sdh, ddir) end
            local lst = fs.ipc_list_directory(sdh, sdir, 3)
            for _, e in ipairs(lst.entries or {}) do
                local sp = sdir .. "/" .. e.name
                local dp = (ddir == "/" and "" or ddir) .. "/" .. e.name
                if e.type == 0 then
                    merge_tree(sp, dp)
                elseif sp ~= dp then
                    fs.ipc_delete_file(sdh, dp)
                    fs.ipc_rename_file(sdh, sp, dp, 0x301, 0x301)
                end
            end
        end

        -- Primary path first; the legacy /kaihen/bootstrap.bin satisfies it only when absent.
        local function resolve_bootstrap()
            for _, p in ipairs(M.BOOTSTRAP_CANDIDATES) do
                if has_entry(p, 1) then
                    M.SD_MANIFEST.bootstrap.path = p
                    return
                end
            end
            M.SD_MANIFEST.bootstrap.path = M.BOOTSTRAP_CANDIDATES[1]
        end

        -- Fast path: a complete layout must never enter the relocator below.
        resolve_bootstrap()
        local pre_missing = 0
        for _, item in pairs(M.SD_MANIFEST) do
            if not item.optional and not has_entry(item.path) then pre_missing = pre_missing + 1 end
        end
        local function log_version_fingerprint()
            pcall(function()
                local ver = "unknown"
                if has_entry("/kaihen/system.json", 1) then
                    local s = sd_read_file(sdh, "/kaihen/system.json", 0x10000).str
                    ver = s:match('"version"%s*:%s*"([^"]+)"') or "unparsed"
                end
                ctx.kaihenVersion = ver
                local bp = M.SD_MANIFEST.bootstrap.path
                local bs = sd_read_file(sdh, bp, 0x100000)
                kh_log(str_format("SD bootstrap=%s size=%d fnv=%s system.json=%s",
                    bp, #bs.str, M.fnv1a32_hex(bs.str), ver))
            end)
        end
        if pre_missing == 0 then log_version_fingerprint(); kh_log("SD manifest verified"); return end

        local rel_sources = {
            bootstrap = "bootstrap.bin",
            ro = "ro",
            hen = "hen",
            game = "game",
            hbmenu = "hbmenu.nro",
            programs = "programs/ounceshell.nro",
            lib = "lib",
        }
        local cand_roots = {}
        local root_list = fs.ipc_list_directory(sdh, "/", 3)
        for _, entry in ipairs(root_list.entries or {}) do
            if entry.type == 0 and entry.name:lower():sub(1, 6) == "kaihen" and entry.name:lower() ~= "kaihen" then
                cand_roots[#cand_roots + 1] = "/" .. entry.name
            end
        end
        cand_roots[#cand_roots + 1] = ""
        cand_roots[#cand_roots + 1] = "/kaihen"
        local moved = false
        for _, cand_root in ipairs(cand_roots) do
            if has_entry(cand_root .. "/bootstrap.bin", 1) or has_entry(cand_root .. "/sdcard", 0) then
                for _, d in ipairs({"/kaihen", "/kaihen/bin", "/switch", "/switch/ounceshell"}) do fs.ipc_create_directory(sdh, d) end
                local leg = cand_root .. "/sdcard/switch/ounceshell.nro"
                if has_entry(leg, 1) then
                    fs.ipc_delete_file(sdh, "/switch/ounceshell/ounceshell.nro")
                    fs.ipc_rename_file(sdh, leg, "/switch/ounceshell/ounceshell.nro", 0x301, 0x301)
                end
                if has_entry(cand_root .. "/sdcard", 0) then
                    merge_tree(cand_root .. "/sdcard", "/")
                    fs.ipc_delete_directory_recursively(sdh, cand_root .. "/sdcard")
                end
                for mname, src in pairs(rel_sources) do
                    local from_p = cand_root .. "/" .. src
                    local dst = M.SD_MANIFEST[mname].path
                    if dst and has_entry(from_p) then
                        if has_entry(from_p, 0) then
                            local d = dst:match("^(.*)/[^/]+$")
                            if from_p ~= d then
                                merge_tree(from_p, d)
                                fs.ipc_delete_directory_recursively(sdh, from_p)
                            end
                        elseif from_p ~= dst and not has_entry(dst, 1) and
                               not (mname == "bootstrap" and from_p == "/kaihen/bootstrap.bin") then
                            -- No pre-delete: if the rename cannot land, the existing file stays.
                            fs.ipc_rename_file(sdh, from_p, dst, 0x301, 0x301)
                        end
                    end
                end
                if has_entry("/switch/ounceshell/ounceshell.nro", 1) then fs.ipc_delete_file(sdh, "/switch/ounceshell.nro") end
                moved = true
            end
        end
        if moved then fs.ipc_commit(sdh) end

        resolve_bootstrap()

        local req_missing = {}
        for _, item in pairs(M.SD_MANIFEST) do
            if not item.optional and not has_entry(item.path) then
                req_missing[#req_missing + 1] = item.path
            end
        end
        if #req_missing > 0 then
            table.sort(req_missing)
            error("KH: required SD files missing: " .. tbl_concat(req_missing, ", "))
        end
        log_version_fingerprint()
        kh_log("SD manifest verified")
    end

    local epl = M._endpoint_layer(ctx, fs, rt, arena_alloc, kh_log)
    local ep = epl.ep
    local read_fs = epl.read_fs
    local write_fs = epl.write_fs
    local write_fs_unverified = epl.write_fs_unverified
    local compare_write_fs = epl.compare_write_fs
    local arm_endpoint = epl.arm_endpoint

    -- Derive layout, find Loader root & walk thread ring
    local function derive_layout_and_loader()
        local base = state.domainLayout
        local waiters = {}
        for i = 0, 6 do waiters[i + 1] = base.manager + 0x410 + i * 0x110 end
        local layout = {
            manager      = base.manager,
            table        = base.table,
            count        = 0x4000,
            rootVptr     = base.rootVptr,
            captureStart = base.captureStart,
            captureEnd   = base.captureEnd,
            sdk          = base.captureStart + 0x500000,
            holderVptr   = base.rootVptr - 0x7d78,
            slots        = base.manager + 0xd48,
            waiters      = waiters,
        }
        local mgr = read_fs(layout.manager, 0x20)
        assert(P.u32(mgr, 0x10) == 0x4000 and P.u64(mgr, 0x18) == layout.table, "KH: live domain manager changed")
        ctx.layout = layout

        -- Scan domain table for Loader root entries & verify live owner/object inside capture window
        local dv1         = layout.rootVptr + 0x28E0
        local dv2         = layout.rootVptr + 0x2938
        local rv          = layout.rootVptr + 0x1EA0
        local mgr_v       = layout.manager
        local meta_wanted = layout.rootVptr + 0x5880
        local cap_s       = layout.captureStart
        local cap_e       = layout.captureEnd
        local tbytes      = read_fs(layout.table, 0x4000)
        local accepted    = {}
        for off = 0, 0x4000 - 0x30, 0x30 do
            local owner = P.u64(tbytes, off + 0x18)
            local obj   = P.u64(tbytes, off + 0x20)
            local meta  = P.u64(tbytes, off + 0x28)
            if owner ~= 0 and obj ~= 0 and meta == meta_wanted and
               owner >= cap_s and (owner + 0x20) <= cap_e and ((owner - cap_s) % 8) == 0 then
                local db = read_fs(owner, 0x20)
                if P.u64(db, 0) == dv1 and P.u64(db, 8) == dv2 and P.u64(db, 24) == mgr_v then
                    local obj_ok = (obj < cap_s or obj >= cap_e)
                    if not obj_ok and (obj + 0x20) <= cap_e and ((obj - cap_s) % 8) == 0 then
                        obj_ok = (P.u64(read_fs(obj, 8), 0) == rv)
                    end
                    if obj_ok then
                        accepted[#accepted + 1] = {
                            index  = (off / 0x30) + 1,
                            entry  = layout.table + off,
                            owner  = owner,
                            domain = owner,
                            object = obj
                        }
                    end
                end
            end
        end
        assert(#accepted == 1, "KH: Loader root is not unique (" .. #accepted .. ")")
        ctx.loaderRoot = accepted[1]

        -- CreateThread inserts each ThreadType at manager+0x1D0.  On Nora 2
        -- the live ring head is fsp-srv's sdk+0x830 (verified read-only
        -- on-device).  layout.sdk is the fsp-srv base, not the game's rt.SDK.
        local sentinel = layout.sdk + 0x830
        local nodes, seen = {}, {}
        local cur = P.u64(read_fs(sentinel, 8), 0)
        while cur ~= sentinel do
            assert(cur ~= 0 and not seen[cur] and #nodes < 128, "KH: thread ring did not terminate")
            seen[cur] = true
            local tb = read_fs(cur, 0x1C0)
            nodes[#nodes + 1] = {
                address   = cur,
                next      = P.u64(tb, 0),
                state     = str_byte(tb, 0x41), -- ThreadType+0x40
                alias     = str_byte(tb, 0x42), -- ThreadType+0x41
                size      = P.u64(tb, 0x58),
                argument  = P.u64(tb, 0x60),
                entry     = P.u64(tb, 0x68),
                -- Round 16: these are fsp-srv threads (firmware SDK layout), not
                -- game-SDK threads. Civ-Autoloader (working on this console)
                -- reads the FS worker kernel handle at +0x1B0 and the thread id
                -- at +0x1B8; the game SDK (base/exefs/sdk) has the handle at
                -- +0x1B8. Keep both; bind_kh_api_workers exports whichever
                -- value yields a live KThread.
                handle1b0 = P.u32(tb, 0x1B0),
                handle    = P.u32(tb, 0x1B8),
            }
            cur = P.u64(tb, 0)
        end
        ctx.threadRing = nodes
        kh_log(str_format("layout verified loaderEntry=0x%x ring=0x%x threads=%d",
            ctx.loaderRoot.entry, sentinel, #nodes))
    end

    -- Notifier & handle exporter
    local function locate_by_clone(source_handle, inspect_fn)
        local crep = fs.send_packet(source_handle, P.domain_control(2, ""), slots.pkt2)
        assert(crep.transport == 0 and crep.result == 0 and #crep.moves == 1, "KH: locator clone failed")
        local clone_h = crep.moves[1]
        local loc_res = nil
        local ok, err = pcall(function()
            local conv = fs.send_packet(clone_h, P.domain_control(0, ""), slots.pkt)
            assert(conv.transport == 0 and conv.result == 0, "KH: locator ConvertToDomain failed")
            local root_id = P.u32(conv.data, 0)
            local entry_addr = ctx.layout.table + (root_id - 1) * 0x30
            local eb = read_fs(entry_addr, 0x30)
            loc_res = {
                root   = root_id,
                entry  = entry_addr,
                owner  = P.u64(eb, 0x18),
                object = P.u64(eb, 0x20),
                clone  = clone_h
            }
            if inspect_fn then inspect_fn(loc_res) end
        end)
        rt.close_handle(clone_h)
        if not ok then error(err) end
        return loc_res
    end

    local function open_notifier()
        local rep = fs.send_packet(ctx.fsRootPlain, P.packet(510, ""), slots.pkt)
        assert(rep.transport == 0 and rep.result == 0 and #rep.moves == 1, "KH: cmd 510 notifier failed")
        local nh = track(rep.moves[1], "notifier")
        local proof = nil
        locate_by_clone(nh, function(loc)
            local b = read_fs(loc.object, 0x18)
            local B = P.u64(b, 8)
            local backend = read_fs(B, 0x48)
            local ev_h = P.u32(backend, 0x24)
            proof = {object = loc.object, B = B, handleField = B + 0x24, eventHandle = ev_h}
        end)
        local erep = fs.send_packet(nh, P.packet(0, ""), slots.pkt2)
        assert(erep.transport == 0 and erep.result == 0 and #erep.copies == 1, "KH: GetEventHandle failed")
        local read_ev = track(erep.copies[1], "notifier-event")
        ctx.notifier = {
            handle      = nh,
            object      = proof.object,
            B           = proof.B,
            handleField = proof.handleField,
            eventHandle = proof.eventHandle,
            readEvent   = read_ev
        }

        local ded = fs.open_fsp_session()
        assert(ded ~= 0, "KH: dedicated fsp-srv failed")
        ctx.fsRootDedicated = track(ded, "fsp-dedicated")
        kh_log(str_format("notifier ready event=0x%x", proof.eventHandle))
    end

    local function export_handle(fs_handle, label)
        local notif = ctx.notifier
        local before4 = read_fs(notif.handleField, 4)
        assert(P.u32(before4, 0) == notif.eventHandle, "KH: notifier handleField changed before export")
        local repl4 = P.u32s(fs_handle)
        local copied_h = 0
        compare_write_fs(notif.handleField, before4, repl4)
        local ok, err = pcall(function()
            local rep = fs.send_packet(notif.handle, P.packet(0, ""), slots.pkt2)
            assert(rep.transport == 0 and rep.result == 0 and #rep.copies == 1, "KH: export GetEventHandle failed")
            copied_h = track(rep.copies[1], "export-" .. label)
        end)
        compare_write_fs(notif.handleField, repl4, before4)
        if not ok then error(err) end
        return {handle = copied_h, sourceHandle = fs_handle, label = label}
    end

    -- PM sessions (`pm:shell` & `pm:dmnt`) via exported FS `sm:` handle
    local function open_pm_sessions()
        local sm_addr = ctx.layout.sdk + 4768
        local sm_b    = read_fs(sm_addr - 4, 16)
        local sm_h    = P.u32(sm_b, 4)
        local exported_sm = export_handle(sm_h, "fs-sm")

        local function tipc_lookup(svc_name)
            rt.memset(slots.pkt, 0, 0x80)
            rt.wr(slots.pkt, P.tipc_get_service_packet(svc_name))
            local trc = rt.send_ipc(exported_sm.handle, slots.pkt)
            assert(trc == 0, "KH: TIPC sm lookup transport failed for " .. svc_name)
            local raw20 = rt.rd(slots.pkt, 20)
            assert(P.u32(raw20, 16) == 0, "KH: TIPC sm lookup failed for " .. svc_name)
            return track(P.u32(raw20, 12), svc_name)
        end

        local shell_h   = tipc_lookup("pm:shell")
        local monitor_h = tipc_lookup("pm:dmnt")
        local qrep      = fs.send_packet(shell_h, P.packet(12, M.RO_TITLE_STR), slots.pkt2)
        assert(qrep.transport == 0 and qrep.result == 0, "KH: pm:shell query RO pid failed")
        local orig_pid  = P.u64(qrep.data, 0)
        ctx.pm = {sm = exported_sm.handle, shell = shell_h, monitor = monitor_h, originalPid = orig_pid}
        kh_log(str_format("pm ready shell=0x%x dmnt=0x%x roPid=%d", shell_h, monitor_h, orig_pid))
    end

    -- Inspection domain, Loader root copy & Instant-Send CodeFS open
    local function copy_loader_and_open_codefs()
        local idom = fs.open_domain_session()
        assert(idom, "KH: inspection domain open failed")
        track(idom.handle, "inspection-domain")
        ctx.inspectionDomain = {handle = idom.handle, root = idom.rootObj}

        local own_entry = ctx.layout.table + (idom.rootObj - 1) * 0x30
        local orig_entry = read_fs(own_entry, 0x30)
        local old_pair   = str_sub(orig_entry, 0x21, 0x30)
        local borrow_pair = read_fs(ctx.loaderRoot.entry + 0x20, 0x10)

        -- 1. Copy Loader root handle into the game
        write_fs(own_entry + 0x20, borrow_pair)
        local copy_h = 0
        local ok_c, err_c = pcall(function()
            local rep = fs.send_packet(idom.handle, P.domain_control(1, P.u32s(idom.rootObj)), slots.pkt)
            assert(rep.transport == 0 and rep.result == 0 and #rep.moves == 1, "KH: Loader root copy failed")
            copy_h = track(rep.moves[1], "loader-root-copy")
        end)
        write_fs(own_entry + 0x20, old_pair)
        if not ok_c then error(err_c) end
        ctx.loaderCopy = {
            handle    = copy_h,
            ownDomain = P.u64(orig_entry, 0x18),
            ownObject = P.u64(orig_entry, 0x20),
            ownEntry  = own_entry,
            target    = ctx.loaderRoot
        }

        -- 2. Instant-send WithContext (type 6) OpenCodeFileSystem on inspectionDomain
        local is_info = arena_alloc(0x2000)
        write_fs(own_entry + 0x20, borrow_pair)
        local ok_is, err_is = pcall(function()
            local cpkt = P.build_context_packet({
                cmd    = 0,
                object = idom.rootObj,
                token  = 0x00200001,
                input  = P.u32s(0x0301) .. P.u32s(0) .. M.RO_TITLE_STR,
                b      = {{addr = is_info, size = 0x1A4, attr = 0}}
            })
            rt.memset(slots.pkt, 0, 0x200)
            rt.wr(slots.pkt, cpkt)
            local trc = rt.send_ipc(idom.handle, slots.pkt)
            if trc == 0 then
                local r64b = rt.rd(slots.pkt, 64)
                for w = 0, 14 do
                    if P.u32(r64b, w * 4) == P.SFCO_MAGIC then
                        local rc = P.u32(r64b, (w + 1) * 4)
                        local a  = P.u32(r64b, (w + 4) * 4)
                        if rc == 0 and a > 0 and a <= 0x4000 then
                            ctx.instantCodeFsAdded = a
                        end
                        break
                    end
                end
            end
        end)
        write_fs(own_entry + 0x20, old_pair)
        if not ok_is then error(err_is) end
        assert(ctx.instantCodeFsAdded, "KH: WithContext OpenCodeFileSystem did not add a CodeFS object")
        kh_log(str_format("loader copied=0x%x codefsAdded=0x%x", copy_h, ctx.instantCodeFsAdded))
    end

    local kh_env = {
        rt                          = rt,
        fs                          = fs,
        ctx                         = ctx,
        slots                       = slots,
        ep                          = ep,
        kh_log                      = kh_log,
        arena_alloc                 = arena_alloc,
        track                       = track,
        open_sd_card                = open_sd_card,
        open_save_filesystem        = open_save_filesystem,
        sd_read_file                = sd_read_file,
        read_fs                     = read_fs,
        write_fs_unverified         = write_fs_unverified,
        compare_write_fs            = compare_write_fs,
        set_retained_pointer_fn     = function(target_addr)
            local pbuf = arena_alloc(0x1000)
            rt.wr(pbuf, P.u64s(target_addr))
            local r = fs.ipc_storage_write(ctx.candidateHandle, ep.dataEntryOffset + 0x20, pbuf, 8)
            assert(r.transport == 0 and r.error == 0, "canonical pointer write failed")
            -- Read the pointer field via direct storage offset so readback does NOT
            -- move the pointer away from target_addr.
            local ok_rb, back = pcall(function()
                local rb_buf = arena_alloc(0x1000)
                local rr = fs.ipc_storage_read(ctx.candidateHandle, ep.dataEntryOffset, 0x30, rb_buf)
                assert(rr.transport == 0 and rr.error == 0, "canonical pointer read failed")
                return rt.rd(rb_buf, 0x30)
            end)
            assert(ok_rb and #back == 0x30 and P.u64(back, 0x20) == target_addr,
                "KH: canonical pointer readback differs")
            ep.pointer = target_addr
        end,
        export_handle               = export_handle,
        verify_and_relocate_sd      = verify_and_relocate_sd,
        arm_endpoint                = arm_endpoint,
        derive_layout_and_loader    = derive_layout_and_loader,
        open_notifier               = open_notifier,
        open_pm_sessions            = open_pm_sessions,
        copy_loader_and_open_codefs = copy_loader_and_open_codefs,
    }

    local dry_run = _G.S2_KH_DRY_RUN
    if dry_run == "layout" or dry_run == "notifier" or dry_run == "services" or
       dry_run == "workers" or dry_run == "event" or dry_run == "loader_copy" or
       dry_run == "donor" or dry_run == "cancelprobe" or dry_run == "notifier2" then
        arm_endpoint()
        derive_layout_and_loader()
        if dry_run ~= "layout" and dry_run ~= "loader_copy" then
            open_sd_card()
            open_notifier()
        end
        if dry_run == "services" or dry_run == "workers" then
            open_pm_sessions()
        end
        if dry_run == "loader_copy" or dry_run == "donor" then
            copy_loader_and_open_codefs()
        end
        local matchedWorkers = nil
        local workerExportError = nil
        local nativeHandleCount = 0
        local eventSignalRc, eventClearRc = nil, nil
        local cancelProbe = nil
        local notifier2 = nil
        if dry_run == "workers" then
            matchedWorkers, workerExportError =
                require("s2_rt").bind_kh_api_workers(P, M, kh_env)
            for _, worker in ipairs(matchedWorkers or {}) do
                if worker.handle then nativeHandleCount = nativeHandleCount + 1 end
            end
            kh_log(string.format("workers mode=%s exported=%d fallback=%s",
                workerExportError and "handle-free" or "native", nativeHandleCount,
                tostring(workerExportError or "")))
        end
        if dry_run == "event" then
            local nb = read_fs(ctx.notifier.B + 0x20, 16)
            local write_ev_fs = P.u32(nb, 8)
            local exp = export_handle(write_ev_fs, "dry-run-write-event")
            eventSignalRc = P.u32_norm(rt.N.call_deep(
                rt.SDK + P.OFFSETS.SDK.SVC_SIGNAL_EVENT, exp.handle, 0, 0, 0, 0))
            rt.wait_ms(25)
            eventClearRc = P.u32_norm(rt.N.call_deep(
                rt.SDK + P.OFFSETS.SDK.SVC_CLEAR_EVENT, ctx.notifier.readEvent, 0, 0, 0, 0))
            kh_log(string.format("event svc signal=0x%x clear=0x%x", eventSignalRc, eventClearRc))
        end
        if dry_run == "notifier2" then
            local rep = fs.send_packet(ctx.fsRootPlain, P.packet(510, ""), slots.pkt)
            assert(rep.transport == 0 and rep.result == 0 and #rep.moves == 1,
                "KH: second cmd510 notifier failed")
            local nh2 = track(rep.moves[1], "notifier2")
            local proof2 = {handle = nh2, object = 0, B = 0, eventField = 0}
            locate_by_clone(nh2, function(loc)
                proof2.object = loc.object
                proof2.entry = loc.entry
                proof2.B = P.u64(read_fs(loc.object, 0x18), 8)
                local backend = read_fs(proof2.B, 0x48)
                proof2.eventField = P.u32(backend, 0x24)
            end)
            local erep = fs.send_packet(nh2, P.packet(0, ""), slots.pkt2)
            assert(erep.transport == 0 and erep.result == 0 and #erep.copies == 1,
                "KH: second notifier GetEventHandle failed")
            proof2.eventHandle = track(erep.copies[1], "notifier2-event")
            proof2.sameObject = proof2.object == ctx.notifier.object
            proof2.sameBackend = proof2.B == ctx.notifier.B
            proof2.sameEventField = proof2.eventField == ctx.notifier.eventHandle
            proof2.sameEventCopy = proof2.eventHandle == ctx.notifier.readEvent
            notifier2 = proof2
            kh_log(string.format(
                "notifier2 object=0x%x B=0x%x eventField=0x%x eventHandle=0x%x sameObj=%s sameB=%s",
                proof2.object, proof2.B, proof2.eventField, proof2.eventHandle,
                tostring(proof2.sameObject), tostring(proof2.sameBackend)))
        end
        if dry_run == "cancelprobe" then
            local event_cancel_rc = P.u32_norm(rt.N.call_deep(
                rt.SDK + P.OFFSETS.SDK.SVC_CANCEL_SYNC, ctx.notifier.readEvent, 0, 0, 0, 0))
            local wait_out = arena_alloc(0x100)
            local wait_handles = arena_alloc(0x100)
            rt.wr_u32(wait_handles, ctx.notifier.readEvent)
            local probe_frame = arena_alloc(0x10000)
            local probe_calls = {}
            for _ = 1, 8 do
                probe_calls[#probe_calls + 1] = {
                    fn = rt.SDK + P.OFFSETS.SDK.SVC_WAIT_SYNC,
                    args = {wait_out, wait_handles, 1, 60000000000},
                }
            end
            local probe_built = rt.write_worker_frame(probe_frame, 0x10000, probe_calls,
                nil, rt.SDK + P.OFFSETS.SDK.SVC_EXIT_THREAD)
            local probe_th = rt.create_thread_with_frame(probe_frame, 0x20000)
            assert(probe_th ~= 0, "KH: cancelprobe thread start failed")
            rt.wait_ms(100)
            local probe_handle = rt.rd_u32(probe_th + 0x1B8)
            local cancel_rcs = {}
            local all_cancel_ok = true
            for i = 1, 8 do
                cancel_rcs[i] = P.u32_norm(rt.N.call_deep(
                    rt.SDK + P.OFFSETS.SDK.SVC_CANCEL_SYNC, probe_handle, 0, 0, 0, 0))
                if cancel_rcs[i] ~= 0 then all_cancel_ok = false end
                rt.wait_ms(30)
            end
            local probe_join = all_cancel_ok and rt.join_thread(probe_th) or nil
            cancelProbe = {
                eventCancelRc = event_cancel_rc,
                threadHandle = probe_handle,
                cancelRcs = cancel_rcs,
                joinRc = probe_join,
            }
            kh_log(string.format("cancelprobe event=0x%x thread=0x%x rcs=%d,%d,%d,%d,%d,%d,%d,%d join=%s",
                event_cancel_rc, probe_handle,
                cancel_rcs[1], cancel_rcs[2], cancel_rcs[3], cancel_rcs[4],
                cancel_rcs[5], cancel_rcs[6], cancel_rcs[7], cancel_rcs[8],
                tostring(probe_join)))
        end
        if dry_run == "donor" then
            require("s2_rt").prepare_kh_workers_and_donor(P, M, kh_env)
            matchedWorkers = ctx.apiWorkers
            workerExportError = ctx.apiWorkerHandleFree and "handle-free" or nil
            for _, worker in ipairs(matchedWorkers or {}) do
                if worker.handle then nativeHandleCount = nativeHandleCount + 1 end
            end
            kh_log(string.format("donor ready root=0x%x entry=0x%x object=0x%x",
                ctx.donorRow and ctx.donorRow.root or 0,
                ctx.donorRow and ctx.donorRow.entry or 0,
                ctx.donorRow and ctx.donorRow.object or 0))
        end
        local result = {
            ok = true,
            stage = dry_run,
            loaderEntry = ctx.loaderRoot and ctx.loaderRoot.entry,
            threadCount = ctx.threadRing and #ctx.threadRing,
            workerCount = matchedWorkers and #matchedWorkers or 0,
            workerNativeHandleCount = nativeHandleCount,
            workerExportError = workerExportError,
            eventSignalRc = eventSignalRc,
            eventClearRc = eventClearRc,
            notifierHandle = ctx.notifier and ctx.notifier.handle,
            notifierEventHandle = ctx.notifier and ctx.notifier.readEvent,
            pmShell = ctx.pm and ctx.pm.shell,
            pmMonitor = ctx.pm and ctx.pm.monitor,
            pmOriginalPid = ctx.pm and ctx.pm.originalPid,
            smHandle = ctx.pm and ctx.pm.sm,
            inspectionDomain = ctx.inspectionDomain and ctx.inspectionDomain.handle,
            loaderCopy = ctx.loaderCopy and ctx.loaderCopy.handle,
            codeFsAdded = ctx.instantCodeFsAdded,
            donorRoot = ctx.donorRow and ctx.donorRow.root,
            donorEntry = ctx.donorRow and ctx.donorRow.entry,
            donorObject = ctx.donorRow and ctx.donorRow.object,
            codeRoot = ctx.codeRow and ctx.codeRow.root,
            codeEntry = ctx.codeRow and ctx.codeRow.entry,
            cancelProbe = cancelProbe,
            notifier2 = notifier2,
        }
        for index = #ctx.handles, 1, -1 do
            pcall(rt.close_handle, ctx.handles[index].handle)
        end
        _G.__KH_TRACKED = nil
        _G.__KH.sd = nil
        return result
    end

    return require("s2_kh_ro").run_ro_and_bootstrap(M, kh_env)
end

return M
