-- s2_kh_ro.lua — API Workers, Donor Stage, Gate Controller, RO Launch & Bootstrap NRO
-- Target: Switch 2 (Ounce) — Nora 2 Demo (Artemis Lua 5.1 VM)
-- Split from s2_kaihen.lua to stay under the 32,768-byte http.lua PUT /save upload cap.

local P = require("s2_prim")

local str_byte   = string.byte
local str_char   = string.char
local str_sub    = string.sub
local str_rep    = string.rep
local str_format = string.format

local R = {}

-- Bootstrap monitor state machine (pure; covered by test_bootstrap_monitor.lua).
-- Complete(10) is written after HEN's _launchOne, again after each plugin's
-- _launchOne, and finally after _launchFinishStartup (which marks
-- GameConfig..GameStart = 12..15). Only a 10 observed after the 12..15 block
-- is the final completion. Any of 12..15 marks the block so a missed 15 does
-- not force the monitor to wait for its deadline.
local function bootstrap_monitor_observe(state, op, res)
    if op == 12 or op == 13 or op == 14 or op == 15 then
        state.seenGameStart = true
    end
    if res ~= 0 then return true end
    if op ~= 10 then
        state.op10Since = nil
        return false
    end
    if state.seenGameStart then return true end
    -- Round 9: round 8 missed the 12..15 block (a slow diag sample at op=7
    -- let it pass between two polls) and then spun to the 180 s deadline
    -- because op=10 never ended the monitor. output.process_id is published
    -- at op=8 (StartProcess); a 10 that carries a pid and stays quiet for
    -- state.quietMs is accepted as the final completion. state.now is the
    -- caller's millisecond clock; old callers without pid/now are unchanged.
    if (state.pid or 0) ~= 0 then
        local now = state.now or 0
        state.op10Since = state.op10Since or now
        if now - state.op10Since >= (state.quietMs or 3000) then
            state.quietFinal = true
            return true
        end
    end
    return false
end
R.bootstrap_monitor_observe = bootstrap_monitor_observe

-- Gate read helpers (exported for test_kh_read_fast.lua).  The gate's
-- selections live at waiters[1]+0x10 (7 slots, 0x110 apart) and the session
-- row at row_address.  _G.S2_KH_READ_FAST (default off) reads both from one
-- storage window when the row falls inside the same 0x4000 bucket window
-- after the selections, and reads the request header as one 0x100-byte block
-- that is reused as the captured request.  The default path is unchanged.
local function gate_parse_selections(b)
    local sel = {}
    for i = 0, 6 do sel[i + 1] = P.u64(b, i * 0x110) end
    return sel
end

local function gate_parse_inspect(b)
    return {
        parent        = P.u64(b, 0x28),
        state         = P.u32(b, 0x40),
        receiveResult = P.u32(b, 0x44)
    }
end

local function gate_read_state(read_fs, row_address, waiters)
    local sel_base = waiters[1] + 0x10
    local sel_len  = 6 * 0x110 + 8
    local row_off  = row_address - sel_base
    if _G.S2_KH_READ_FAST == true and row_off >= sel_len and (row_off + 0x88) <= 0x4000 then
        local b = read_fs(sel_base, row_off + 0x88)
        return gate_parse_selections(b), gate_parse_inspect(str_sub(b, row_off + 1, row_off + 0x88))
    end
    return gate_parse_selections(read_fs(sel_base, sel_len)), gate_parse_inspect(read_fs(row_address, 0x88))
end
R._gate_read_state = gate_read_state

local function gate_read_request(read_fs, request_addr)
    if _G.S2_KH_READ_FAST == true then
        local b = read_fs(request_addr, 0x100)
        return P.u32(b, 0), b
    end
    return P.u32(read_fs(request_addr, 4), 0), nil
end
R._gate_read_request = gate_read_request

function R.run_ro_and_bootstrap(M, env)
    local rt                    = env.rt
    local fs                    = env.fs
    local ctx                   = env.ctx
    local slots                 = env.slots
    local ep                    = env.ep
    local kh_log                = env.kh_log
    local arena_alloc           = env.arena_alloc
    local track                 = env.track
    local open_sd_card          = env.open_sd_card
    local open_save_filesystem  = env.open_save_filesystem
    local sd_read_file          = env.sd_read_file
    local read_fs               = env.read_fs
    local write_fs_unverified   = env.write_fs_unverified
    local compare_write_fs      = env.compare_write_fs
    local export_handle         = env.export_handle
    local verify_and_relocate_sd = env.verify_and_relocate_sd
    local arm_endpoint          = env.arm_endpoint
    local derive_layout_and_loader = env.derive_layout_and_loader
    local open_notifier         = env.open_notifier
    local open_pm_sessions      = env.open_pm_sessions
    local copy_loader_and_open_codefs = env.copy_loader_and_open_codefs
    local set_retained_pointer_fn     = env.set_retained_pointer_fn

    local function cancel_api_workers()
        if ctx.apiWorkerHandleFree then return false end
        local CANCEL = rt.SDK + P.OFFSETS.SDK.SVC_CANCEL_SYNC
        for _, w in ipairs(ctx.apiWorkers) do
            assert(w.handle and w.handle ~= 0, "KH: API worker handle missing without fallback")
            local rc = P.u32_norm(rt.N.call_deep(CANCEL, w.handle, 0, 0, 0, 0))
            assert(rc == 0, "KH: API worker cancel rejected rc=" .. tostring(rc))
        end
        return true
    end

    -- Phase-0 timing: one chronological milestone line per Stage C step (T2C).
    local t2c0 = rt.now_ms()
    local t2c_last = t2c0
    local function t2c(tag, extra)
        local now = rt.now_ms()
        kh_log(str_format("T2C %s +%dms total=%dms%s", tag, now - t2c_last, now - t2c0,
            extra and (" " .. tostring(extra)) or ""))
        t2c_last = now
    end

    local function prepare_workers_and_donor()
        require("s2_rt").prepare_kh_workers_and_donor(P, M, env)
    end

    -- Bind server sessions & prepare gate event
    local function bind_sessions_and_gate_event()
        local sbytes = read_fs(ctx.layout.slots, 0x10000)
        local hv_s   = P.u64s(ctx.layout.holderVptr)
        local d1     = ctx.loaderCopy.ownDomain
        local d2     = ctx.loaderRoot.domain
        local rows   = {}
        for off = 0, #sbytes - 0x88, 0x88 do
            if str_sub(sbytes, off + 1, off + 8) == hv_s then
                local dom = P.u64(sbytes, off + 0x70)
                if dom == d1 or dom == d2 then
                    rows[#rows + 1] = {
                        address       = ctx.layout.slots + off,
                        vptr          = ctx.layout.holderVptr,
                        domain        = dom,
                        parent        = P.u64(sbytes, off + 0x28),
                        wait          = P.u32(sbytes, off + 0x30),
                        state         = P.u32(sbytes, off + 0x40),
                        receiveResult = P.u32(sbytes, off + 0x44),
                        receive       = P.u32(sbytes, off + 0x48),
                        request       = P.u64(sbytes, off + 0x60),
                        metadata      = P.u64(sbytes, off + 0x78),
                        raw           = P.hex(str_sub(sbytes, off + 1, off + 0x88))
                    }
                end
            end
        end
        assert(#rows == 2, "KH: server session bindings not unique")
        ctx.bound = {rows = rows, waiters = ctx.layout.waiters}

        local nb = read_fs(ctx.notifier.B + 0x20, 16)
        local write_ev_fs = P.u32(nb, 8)
        local exp_ev = export_handle(write_ev_fs, "notifier-write-event")
        ctx.gateEvent = {
            sourceHandle = ctx.notifier.eventHandle,
            read         = ctx.notifier.readEvent,
            write        = exp_ev.handle
        }
    end

    -- Gate controller on Loader server session
    local wait_zero_buf = arena_alloc(0x40)
    local function wait_zero(h)
        rt.wr_u64(wait_zero_buf, 0)
        rt.wr_u64(wait_zero_buf + 8, h)
        local rc = P.u32_norm(rt.N.call_deep(
            rt.SDK + P.OFFSETS.SDK.SVC_WAIT_SYNC, wait_zero_buf, wait_zero_buf + 8,
            1, 10000000, 0))
        return rc == 0
    end

    local function wake_gate_event(g, reason)
        assert(P.OFFSETS.SDK.SVC_SIGNAL_EVENT ~= nil and P.OFFSETS.SDK.SVC_CLEAR_EVENT ~= nil,
            "KH: handle-based event wrappers missing")
        local signal_rc = P.u32_norm(rt.N.call_deep(
            rt.SDK + P.OFFSETS.SDK.SVC_SIGNAL_EVENT, g.event.write, 0, 0, 0, 0))
        assert(signal_rc == 0,
            string.format("KH: SignalEvent failed (%s) rc=0x%x", tostring(reason), signal_rc))
        local gate_hold = tonumber(_G.S2_KH_WAKE_GATE_HOLD_MS) or 25
        if gate_hold < 1 then gate_hold = 1 end
        if gate_hold > 100 then gate_hold = 100 end
        rt.wait_ms(gate_hold)
        local clear_rc = P.u32_norm(rt.N.call_deep(
            rt.SDK + P.OFFSETS.SDK.SVC_CLEAR_EVENT, g.event.read, 0, 0, 0, 0))
        assert(clear_rc == 0,
            string.format("KH: ClearEvent failed (%s) rc=0x%x", tostring(reason), clear_rc))
        g.wakeCount = (g.wakeCount or 0) + 1
        return true
    end

    local function retire_workers(g, reason)
        if cancel_api_workers() then return true end
        wake_gate_event(g, reason or "retire")
        return false
    end

    local function new_gate(row, server_copy, gate_ev)
        local g = {
            row        = row,
            serverCopy = server_copy,
            event      = gate_ev,
            park       = gate_ev.sourceHandle,
            waiters    = ctx.layout.waiters,
            parked     = false,
        }
        local waiter_set = {}
        for _, w in ipairs(g.waiters) do waiter_set[w] = true end

        function g.inspect()
            local b = read_fs(g.row.address, 0x88)
            return {
                parent        = P.u64(b, 0x28),
                state         = P.u32(b, 0x40),
                receiveResult = P.u32(b, 0x44)
            }
        end

        function g.selections()
            local b = read_fs(g.waiters[1] + 0x10, 6 * 0x110 + 8)
            local sel = {}
            for i = 0, 6 do sel[i + 1] = P.u64(b, i * 0x110) end
            return sel
        end

        function g.pending()
            return wait_zero(g.serverCopy)
        end

        function g.step(empty_mode)
            local orig4 = read_fs(g.row.request, 4)
            local ffff4 = str_char(0xFF, 0xFF, 0xFF, 0xFF)
            compare_write_fs(g.row.request, orig4, ffff4)
            local last_inj = nil
            for _ = 1, 30 do
                local sel, ses = gate_read_state(read_fs, g.row.address, g.waiters)
                local hdr, req100 = gate_read_request(read_fs, g.row.request)
                local row_selected = false
                for _, sv in ipairs(sel) do if sv == g.row.address then row_selected = true end end

                if empty_mode and last_inj and not row_selected and hdr == 0xFFFFFFFF and
                   ses.state == 1 and ses.receiveResult == 3 and waiter_set[ses.parent] then
                    -- On Seedsow the waiter parent/epoch can stay the same after cancellation (gate.cjs:253)
                    compare_write_fs(g.row.request, ffff4, orig4)
                    return {rebuilt = true}
                end
                if hdr ~= 0xFFFFFFFF and ses.state == 1 and waiter_set[ses.parent] then
                    local req_bytes = req100 or read_fs(g.row.request, 0x100)
                    return {request = req_bytes}
                end
                if hdr ~= 0xFFFFFFFF or row_selected or ses.state ~= 1 or not waiter_set[ses.parent] then
                    retire_workers(g, "step-retire")
                else
                    -- Wait 25 ms before injecting on non-empty step so a newly arriving Loader request lands cleanly (gate.cjs:282)
                    if not empty_mode then
                        rt.wait_ms(25)
                        if P.u32(read_fs(g.row.request, 4), 0) ~= 0xFFFFFFFF then
                            -- Request landed during settle window; next loop iteration will return it
                        else
                            local w18 = read_fs(ses.parent + 0x10, 0x18)
                            if P.u64(w18, 0) == 0 then
                                write_fs_unverified(ses.parent + 0x10, P.u64s(g.row.address))
                                retire_workers(g, "step-inject-nonempty")
                                last_inj = {parent = ses.parent, epoch = P.u64(w18, 8)}
                            end
                        end
                    else
                        local w18 = read_fs(ses.parent + 0x10, 0x18)
                        if P.u64(w18, 0) == 0 then
                            write_fs_unverified(ses.parent + 0x10, P.u64s(g.row.address))
                            retire_workers(g, "step-inject-empty")
                            last_inj = {parent = ses.parent, epoch = P.u64(w18, 8)}
                        end
                    end
                end
            end
            error("KH: gate step did not settle")
        end

        function g.park_session()
            compare_write_fs(g.row.address + 0x30, P.u32s(g.row.wait), P.u32s(g.park))
            g.parked = true
            local native_workers = retire_workers(g, "park")
            if not native_workers then
                local deadline = rt.now_ms() + 1000
                local rounds = 0
                local settled = false
                while rt.now_ms() < deadline do
                    settled = true
                    for _, selected in ipairs(g.selections()) do
                        if selected == g.row.address then settled = false; break end
                    end
                    if settled then break end
                    rounds = rounds + 1
                    if rounds % 20 == 0 then wake_gate_event(g, "park-retry") end
                    rt.wait_ms(25)
                end
                g.parkSettled = settled
                g.parkSettleRounds = rounds
            end
            -- Drain any stale pre-launch request before idle rebuild (gate.cjs:178-186)
            if g.pending() and P.u32(read_fs(g.row.request, 4), 0) ~= 0xFFFFFFFF then
                pcall(g.step, false)
            end
            g.step(true)
        end

        function g.restore()
            if not g.parked then return end
            assert(P.OFFSETS.SDK.SVC_SIGNAL_EVENT ~= nil and P.OFFSETS.SDK.SVC_CLEAR_EVENT ~= nil,
                "KH: gate restore requires verified handle-based SignalEvent/ClearEvent wrappers")
            local ses = g.inspect()
            assert(ses.state == 1 and waiter_set[ses.parent], "KH: cannot restore an unsettled session")
            compare_write_fs(g.row.address + 0x30, P.u32s(g.park), P.u32s(g.row.wait))
            g.parked = false
            local epoch = P.u64(read_fs(ses.parent + 0x18, 8), 0)
            wake_gate_event(g, "restore")
            local deadline = rt.now_ms() + 3000
            while rt.now_ms() < deadline do
                local cur = g.inspect()
                if cur.state == 2 or cur.state == 3 or cur.parent ~= ses.parent then
                    g.restoreSnapshotRetired = true
                    return
                end
                local ok_epoch, cur_epoch = pcall(function()
                    return P.u64(read_fs(cur.parent + 0x18, 8), 0)
                end)
                if not ok_epoch then
                    g.restoreSnapshotRetired = false
                    g.restoreWaitRestored = true
                    return
                end
                if cur_epoch ~= epoch then
                    g.restoreSnapshotRetired = true
                    return
                end
                rt.wait_ms(10)
            end
            g.restoreSnapshotRetired = false
            g.restoreWaitRestored = true
        end

        return g
    end

    local function domain_entries(dom_addr)
        local sentinel = dom_addr + 0x20
        local rows, seen = {}, {}
        local table_addr = ctx.layout.table
        local tbytes = nil
        if _G.S2_FAST_READ == true then
            -- v1.3.6 candidate: the list nodes are entries of the 0x4000-byte
            -- domain table already validated in derive_layout; read it once
            -- (one pointer change) and follow the list in Lua.  Any node
            -- outside the table falls back to the original per-row read.
            tbytes = read_fs(table_addr, 0x4000)
        end
        local at = P.u64(read_fs(sentinel, 8), 0)
        while at ~= sentinel do
            assert(not seen[at] and #rows < 128, "KH: domain entry list loop")
            seen[at] = true
            local b = nil
            if tbytes then
                local rel = at - table_addr
                if rel >= 0 and (rel + 0x30) <= 0x4000 then
                    b = str_sub(tbytes, rel + 1, rel + 0x30)
                end
            end
            if not b then b = read_fs(at, 0x30) end
            rows[#rows + 1] = {
                id       = ((at - table_addr) / 0x30) + 1,
                entry    = at,
                object   = P.u64(b, 0x20),
                metadata = P.u64(b, 0x28),
            }
            at = P.u64(b, 0)
        end
        return rows
    end

    local function parse_captured_request(req_str)
        local at = P.domain_data_start(req_str)
        local htype = P.u32(req_str, 0) % 0x10000
        if htype == 5 or htype == 7 then
            return {kind = "control", command = P.u32(req_str, at + 8)}
        end
        local id = P.u32(req_str, at + 4)
        if str_byte(req_str, at + 1) == 2 then
            return {kind = "close", object = id}
        end
        local dlen = P.u16(req_str, at + 2)
        return {
            kind    = "request",
            object  = id,
            command = P.u32(req_str, at + 24),
            input   = str_sub(req_str, at + 33, at + 16 + dlen)
        }
    end

    -- Launch replacement RO with gated worker + swap mount 2 + activate
    local function launch_and_activate_ro()
        local loader_dom = ctx.loaderRoot.domain
        local root_id    = ((ctx.loaderRoot.entry - ctx.layout.table) / 0x30) + 1
        local donor      = ctx.donorRow
        local lrow       = nil
        for _, r in ipairs(ctx.bound.rows) do
            if r.domain == loader_dom then lrow = r; break end
        end
        assert(lrow, "KH: Loader bound row missing")

        local srv_exp = export_handle(lrow.receive, "loader-server-readiness")
        ctx.loaderServerExport = srv_exp
        local gate = new_gate(lrow, srv_exp.handle, ctx.gateEvent)

        -- Pre-build pm:shell LaunchTitle (cmd 0, flags=0x10, RO_TITLE, storageId=3)
        local pm_pkt = arena_alloc(0x1000)
        local launch_in = P.u64s(0x10) .. M.RO_TITLE_STR .. P.u64s(3)
        rt.wr(pm_pkt, P.packet(0, launch_in, {raw_words = 16}))

        local w_gate = arena_alloc(0x100)
        rt.N.call_deep(rt.SDK + P.OFFSETS.SDK.EVENT_INIT, w_gate, 0, 0, 0, 0)
        local w_frame = arena_alloc(0x10000)
        local w_built = rt.write_worker_frame(w_frame, 0x10000, {
            {fn = rt.SDK + P.OFFSETS.SDK.EVENT_WAIT, args = {w_gate, 0, 0, 0}},
            {fn = rt.SDK + P.OFFSETS.SDK.SVC_SEND_SYNC_USER, args = {pm_pkt, 0x1000, ctx.pm.shell, 0}},
        }, nil, rt.SDK + P.OFFSETS.SDK.SVC_EXIT_THREAD)
        local w_thread = rt.create_thread_with_frame(w_frame, 0x20000)
        assert(w_thread ~= 0, "KH: pm-launch worker thread start failed")

        local function worker_done()
            return rt.rd(w_frame + w_built.proof.resultOffset, 8) ~= P.SENTINEL_BYTES
        end

        local mounts = 0
        local swapped = false
        local last_target = nil
        _G.__KH.stages.launch = true
        gate.park_session()
        t2c("launch.park")
        rt.N.call_deep(rt.SDK + P.OFFSETS.SDK.EVENT_SIGNAL, w_gate, 0, 0, 0, 0)

        local loop_iters, pending_wait_ms, pending_polls = 0, 0, 0
        local t_loop0 = rt.now_ms()
        local ok_l, err_l = pcall(function()
            local deadline = rt.now_ms() + 180000
            local prev_after = nil -- v1.3.3-opt: reuse domain walk across iterations
            for _ = 1, 160 do
                loop_iters = loop_iters + 1
                local t_pw0 = rt.now_ms()
                while not gate.pending() do
                    pending_polls = pending_polls + 1
                    if worker_done() then break end
                    assert(rt.now_ms() < deadline, "KH: PM launch timed out waiting for Loader")
                    rt.wait_ms((_G.S2_KH_FAST_POLL == true) and 5 or 20)
                end
                pending_wait_ms = pending_wait_ms + (rt.now_ms() - t_pw0)
                if worker_done() then break end
                -- Reuse the previous iteration's after-walk as this
                -- before-walk (halves domain IPC reads).  Rows that appear
                -- during the pending wait land in `added` too; the mount
                -- pick below therefore accepts a unique donor-metadata
                -- match, not only the exactly-one-added case.
                local before = prev_after or domain_entries(loader_dom)
                local b_map = {}
                for _, b in ipairs(before) do b_map[b.id .. ":" .. b.object] = true end

                local st = gate.step(false)
                local info = parse_captured_request(st.request)
                local after = domain_entries(loader_dom)
                prev_after = after
                local added = {}
                for _, a in ipairs(after) do
                    if not b_map[a.id .. ":" .. a.object] then added[#added + 1] = a end
                end

                if info.kind == "request" and info.object == root_id and info.command == 0 then
                    mounts = mounts + 1
                    local fresh = nil
                    if #added == 1 and added[1].metadata == donor.metadata then
                        fresh = added[1]
                    elseif #added > 1 then
                        local match = nil
                        for _, a in ipairs(added) do
                            if a.metadata == donor.metadata then
                                if match then match = nil; break end
                                match = a
                            end
                        end
                        fresh = match
                    end
                    local code = fresh
                    if not code and last_target then
                        local live = read_fs(last_target.entry, 0x30)
                        if P.u64(live, 0x18) == loader_dom and P.u64(live, 0x20) == last_target.object then
                            code = last_target
                        end
                    end
                    if code then
                        if mounts < 2 then
                            last_target = code
                        else
                            compare_write_fs(code.entry + 0x20, P.u64s(code.object), P.u64s(donor.object))
                            compare_write_fs(donor.entry + 0x20, P.u64s(donor.object), P.u64s(code.object))
                            swapped = true
                            break
                        end
                    end
                end
            end
            if not swapped and last_target then
                local live = read_fs(last_target.entry, 0x30)
                if P.u64(live, 0x18) == loader_dom and P.u64(live, 0x20) == last_target.object then
                    compare_write_fs(last_target.entry + 0x20, P.u64s(last_target.object), P.u64s(donor.object))
                    compare_write_fs(donor.entry + 0x20, P.u64s(donor.object), P.u64s(last_target.object))
                    swapped = true
                end
            end
        end)
        t2c("launch.loop", str_format("iters=%d pendingWaitMs=%d polls=%d mounts=%d swapped=%s loopMs=%d",
            loop_iters, pending_wait_ms, pending_polls, mounts, tostring(swapped), rt.now_ms() - t_loop0))

        -- Drain remaining queued requests before restoring gate.
        -- v1.3.3-opt (Civ-Autoloader v1.7.0): drain to quiet -- require
        -- three consecutive empty pending checks before restoring, so a
        -- late-arriving Loader request cannot leave the shared session
        -- Busy and stall HEN boot.  Bounded by steps and wall time.
        local drain_n, quiet = 0, 0
        local drain_deadline = rt.now_ms() + 5000
        for _ = 1, 200 do
            local q = false
            pcall(function() q = gate.pending() end)
            if not q then
                quiet = quiet + 1
                if quiet >= 3 or rt.now_ms() >= drain_deadline then break end
                rt.wait_ms(10)
            else
                quiet = 0
                drain_n = drain_n + 1
                pcall(function() gate.step(false) end)
                if rt.now_ms() >= drain_deadline then break end
            end
        end
        t2c("launch.drain", str_format("n=%d quiet=%d", drain_n, quiet))
        local restore_ok, restore_err = pcall(function() gate.restore() end)
        if not restore_ok then error("KH: gate restore failed: " .. tostring(restore_err)) end
        t2c("launch.gate_restore")

        local worker_deadline = rt.now_ms() + 30000
        while not worker_done() do
            if rt.now_ms() >= worker_deadline then
                error("KH: PM launch worker did not finish after gate restore")
            end
            rt.wait_ms((_G.S2_KH_FAST_POLL == true) and 5 or 25)
        end
        local join_rc = rt.join_thread(w_thread)
        assert(join_rc == 0, "KH: pm-launch worker join failed rc=" .. tostring(join_rc))
        t2c("launch.worker_join")

        if ctx.loaderServerExport then
            pcall(rt.close_handle, ctx.loaderServerExport.handle)
            ctx.loaderServerExport = nil
        end
        if not ok_l then error(err_l) end
        assert(swapped, "KH: RO launch did not swap mount")

        local pm_rep = P.parse_response(rt.rd(pm_pkt, 256))
        assert(pm_rep.result == 0, "KH: PM LaunchTitle failed")
        local new_pid = P.u64(pm_rep.data, 0)
        assert(new_pid ~= ctx.pm.originalPid and new_pid > 1 and ctx.pm.originalPid > 1,
            "KH: replacement and original RO PIDs invalid")
        ctx.launch = {pid = new_pid, swapped = true}

        -- CRITICAL SEEDSOW ORDER (`NS2_STOCK_TERMINATE=pre`, runtime.cjs:88-100):
        -- Terminate stock RO via pm:shell (cmd 1) BEFORE starting replacement RO via pm:dmnt (cmd 1),
        -- otherwise duplicate `ldr:ro` service registration faults the console on start!
        local term_rep  = fs.send_packet(ctx.pm.shell, P.packet(1, P.u64s(ctx.pm.originalPid)), slots.pkt)
        assert(term_rep.transport == 0 and term_rep.result == 0, "KH: pm:shell TerminateProcess failed")
        t2c("launch.terminate_old")

        local start_pkt = arena_alloc(0x1000)
        rt.wr(start_pkt, P.packet(1, P.u64s(new_pid)))
        local start_gate = arena_alloc(0x100)
        rt.N.call_deep(rt.SDK + P.OFFSETS.SDK.EVENT_INIT, start_gate, 0, 0, 0, 0)
        local start_frame = arena_alloc(0x10000)
        local start_built = rt.write_worker_frame(start_frame, 0x10000, {
            {fn = rt.SDK + P.OFFSETS.SDK.EVENT_WAIT, args = {start_gate, 0, 0, 0}},
            {fn = rt.SDK + P.OFFSETS.SDK.SVC_SEND_SYNC_USER,
                args = {start_pkt, 0x1000, ctx.pm.monitor, 0}},
        }, nil, rt.SDK + P.OFFSETS.SDK.SVC_EXIT_THREAD)
        local start_thread = rt.create_thread_with_frame(start_frame, 0x20000)
        assert(start_thread ~= 0, "KH: pm-start worker thread start failed")
        rt.N.call_deep(rt.SDK + P.OFFSETS.SDK.EVENT_SIGNAL, start_gate, 0, 0, 0, 0)
        local start_deadline = rt.now_ms() + 180000
        while rt.rd(start_frame + start_built.proof.resultOffset, 8) == P.SENTINEL_BYTES do
            assert(rt.now_ms() < start_deadline, "KH: pm:dmnt StartProcess timed out")
            rt.wait_ms((_G.S2_KH_FAST_POLL == true) and 5 or 25)
        end
        local start_send_rc = P.u32_norm(rt.rd_u64(start_frame + start_built.proof.resultOffset))
        local start_join_rc = rt.join_thread(start_thread)
        assert(start_join_rc == 0, "KH: pm-start worker join failed rc=" .. tostring(start_join_rc))
        local start_rep = P.parse_response(rt.rd(start_pkt, 256))
        assert(start_send_rc == 0 and start_rep.result == 0,
            string.format("KH: pm:dmnt StartProcess failed send=0x%x result=0x%x",
                start_send_rc, start_rep.result or 0xFFFFFFFF))
        t2c("launch.start_new")

        -- Verify Loader session handoff back to idle receive (activate.mjs:46-65).
        -- Optional brief settle (Civ-Autoloader 1.7.5 LoaderGate handoff settle):
        -- a few-ms in-flight transition previously tripped a hard assert here
        -- (unsafe Stage C stop), whereas polling up to 1500 ms is read-only.
        local handoff_ok, hb = false, nil
        local handoff_deadline = rt.now_ms() + tonumber(_G.S2_KH_HANDOFF_WAIT_MS or 1500)
        while true do
            hb = read_fs(lrow.address, 0x88)
            if P.u32(hb, 0x30) == lrow.receive and P.u32(hb, 0x48) == lrow.receive and P.u32(hb, 0x40) == 1 then
                handoff_ok = true
                break
            end
            if rt.now_ms() >= handoff_deadline then break end
            rt.wait_ms(5)
        end
        assert(handoff_ok, "KH: Loader session handoff not idle")
        t2c("launch.handoff")
        kh_log(str_format("original RO terminated (old=%d); replacement RO started (pid=%d)", ctx.pm.originalPid, new_pid))
    end

    -- Connect to replacement `ldr:ro`, build NRO & 432-byte BootstrapArgs, and run bootstrap
    -- Round 9: read what the previous HEN left on SD before this run touches
    -- anything.  LayeredFS writes status.txt at Ready or on failure; the
    -- first-R-launch capture path writes main.npdm/exefs.nsp.  Logged once so
    -- the host trace shows the round-8 outcome before a new HEN overwrites it.
    local function sd_evidence_snapshot()
        local ok, err = pcall(function()
            local sdh = open_sd_card()
            local function slurp(path, maxlen)
                local fh, oerr = fs.ipc_open_file(sdh, path, 1, 0x301)
                if fh == 0 then
                    return nil, P.u32_norm(oerr or 0xFFFFFFFF), "open"
                end
                local fsize = fs.ipc_file_get_size(fh)
                if not fsize or fsize < 0 then
                    rt.close_handle(fh)
                    return nil, 0x7FF30001, "size"
                end
                local take = fsize
                if take > maxlen then take = maxlen end
                local body = ""
                if take > 0 then
                    -- Round 10: IFile Read takes option, offset, size (3 u64).
                    -- Round 9 sent only 2 and FS answered transport=0xf601
                    -- result=0xffffffff, which was misreported as "absent".
                    local rpkt = P.packet(0, P.u64s(0) .. P.u64s(0) .. P.u64s(take), {
                        b = {{addr = slots.data, size = take, mode = 1}}
                    })
                    local rrep = fs.send_packet(fh, rpkt, slots.pkt)
                    if rrep.transport ~= 0 or rrep.result ~= 0 then
                        rt.close_handle(fh)
                        local detail = str_format("read transport=0x%x result=0x%x",
                            rrep.transport or 0, rrep.result or 0xFFFFFFFF)
                        local rc = rrep.result or 0xFFFFFFFF
                        if rrep.transport ~= 0 then rc = rrep.transport end
                        return nil, rc, detail
                    end
                    body = rt.rd(slots.data, take)
                end
                rt.close_handle(fh)
                return body, fsize
            end
            local function clean(s)
                s = string.gsub(s, "\r", "")
                s = string.gsub(s, "\n", " | ")
                s = string.gsub(s, "[^\32-\126]", " ")
                return s
            end
            local txt, rc, fail = slurp("/kaihen/layeredfs/status.txt", 512)
            if txt then
                kh_log(str_format("KH: sd-evidence layeredfs/status.txt (%d): %s", rc, clean(txt)))
            elseif fail then
                kh_log(str_format("KH: sd-evidence layeredfs/status.txt %s rc=0x%x", fail, P.u32_norm(rc)))
            else
                kh_log(str_format("KH: sd-evidence layeredfs/status.txt missing rc=0x%x", P.u32_norm(rc)))
            end
            for _, p in ipairs({ "/kaihen/bin/game/main.npdm", "/kaihen/bin/game/exefs.nsp",
                                 "/kaihen/plugin-status.txt", "/kaihen/config/kaihen.ini" }) do
                local b, r, f = slurp(p, 256)
                if b then
                    local extra = ""
                    if str_sub(p, -4) ~= ".nsp" and str_sub(p, -4) ~= ".npdm" then
                        extra = " text=" .. clean(str_sub(b, 1, 160))
                    end
                    kh_log(str_format("KH: sd-evidence %s EXISTS size=%d head=%s%s",
                        p, r, P.hex(str_sub(b, 1, 8)), extra))
                elseif f then
                    kh_log(str_format("KH: sd-evidence %s %s rc=0x%x", p, f, P.u32_norm(r)))
                else
                    kh_log(str_format("KH: sd-evidence %s absent rc=0x%x", p, P.u32_norm(r)))
                end
            end
        end)
        if not ok then kh_log("KH: sd-evidence snapshot error: " .. tostring(err)) end
    end

    local function run_bootstrap_nro()
        local ro_h = 0
        local ro_deadline = rt.now_ms() + 20000
        repeat
            ro_h = rt.get_service_sm("ldr:ro")
            if ro_h == 0 and rt.now_ms() < ro_deadline then rt.wait_ms(100) end
        until ro_h ~= 0 or rt.now_ms() >= ro_deadline
        assert(ro_h ~= 0, "KH: GetService('ldr:ro') failed")
        track(ro_h, "ldr:ro")
        local init_rep = fs.send_packet(ro_h, P.packet(4, P.u64s(0), {pid = true, copies = {0xFFFF8001}}), slots.pkt)
        assert(init_rep.transport == 0 and init_rep.result == 0, "KH: ldr:ro Initialize failed")
        ctx.ro = {handle = ro_h, initialized = true}
        t2c("bs.ro_init")

        ctx.fsProcess = export_handle(0xFFFF8001, "fs-process")
        t2c("bs.fs_process")

        -- Probe which root session opens SD card via cmd 18
        local probe_rep = fs.send_packet(ctx.fsRootPlain, P.packet(18, ""), slots.pkt)
        if probe_rep.transport == 0 and probe_rep.result == 0 and #probe_rep.moves == 1 then
            rt.close_handle(probe_rep.moves[1])
            ctx.bootstrapFsRoot = ctx.fsRootPlain
        else
            ctx.bootstrapFsRoot = ctx.fsRootDedicated
        end
        t2c("bs.root_probe")

        local sdh = open_sd_card()
        local bs_file = sd_read_file(sdh, M.SD_MANIFEST.bootstrap.path, 0x100000)
        t2c("bs.sd_read")
        local nro_img = M.build_nro_image(bs_file.str)
        t2c("bs.build_nro")

        local loader_dom = ctx.loaderRoot.domain
        local lrow = nil
        for _, r in ipairs(ctx.bound.rows) do
            if r.domain == loader_dom then lrow = r; break end
        end
        local bs_readiness = export_handle(lrow.receive, "bootstrap-gate-readiness")
        ctx.bootstrapReadiness = bs_readiness
        t2c("bs.readiness")

        local bootstrapWorkers = ctx.apiWorkers
        if ctx.apiWorkerHandleFree then
            local rep = fs.send_packet(ctx.fsRootPlain, P.packet(510, ""), slots.pkt)
            assert(rep.transport == 0 and rep.result == 0 and #rep.moves == 1,
                "KH: bootstrap cancel-notifier open failed")
            local cancelNotifier = track(rep.moves[1], "bootstrap-cancel-notifier")
            local erep = fs.send_packet(cancelNotifier, P.packet(0, ""), slots.pkt2)
            assert(erep.transport == 0 and erep.result == 0 and #erep.copies == 1,
                "KH: bootstrap cancel-event export failed")
            local cancelEvent = track(erep.copies[1], "bootstrap-cancel-event")
            local handles, threads = {}, {}
            for workerIndex = 1, 7 do
                local waitOut = arena_alloc(0x40)
                local waitHandle = arena_alloc(0x40)
                rt.wr_u32(waitHandle, cancelEvent)
                local frame = arena_alloc(0x20000)
                local calls = {}
                for slot = 1, 256 do
                    calls[slot] = {
                        fn = rt.SDK + P.OFFSETS.SDK.SVC_WAIT_SYNC,
                        args = {waitOut, waitHandle, 1, 60000000000},
                    }
                end
                rt.write_worker_frame(frame, 0x20000, calls,
                    nil, rt.SDK + P.OFFSETS.SDK.SVC_EXIT_THREAD)
                local th = rt.create_thread_with_frame(frame, 0x10000)
                assert(th ~= 0, "KH: bootstrap cancel-worker create failed")
                local kernelHandle = rt.rd_u32(th + 0x1B8)
                assert(kernelHandle > 0 and kernelHandle < 0xFFFF8000,
                    "KH: bootstrap cancel-worker handle invalid")
                handles[workerIndex] = kernelHandle
                threads[workerIndex] = th
            end
            rt.wait_ms(100)
            ctx.bootstrapCancelWorkers = {
                handles = handles,
                threads = threads,
                event = cancelEvent,
                notifier = cancelNotifier,
            }
            bootstrapWorkers = {}
            for workerIndex = 1, 7 do
                bootstrapWorkers[workerIndex] = { handle = handles[workerIndex] }
            end
            kh_log(str_format("bootstrap cancel workers ready: 0x%x,0x%x,0x%x,0x%x,0x%x,0x%x,0x%x",
                handles[1], handles[2], handles[3], handles[4],
                handles[5], handles[6], handles[7]))
        end

        -- Map NRO via ldr:ro cmd 0 (LoadNRO)
        t2c("bs.workers")
        local nro_src = arena_alloc(#nro_img + 0x1000)
        rt.wr(nro_src, nro_img)
        local nro_bss = nro_src + #nro_img
        local load_in = P.u64s(0)
            .. P.u64s(nro_src)
            .. P.u64s(#nro_img)
            .. P.u64s(nro_bss)
            .. P.u64s(0x1000)
        local load_rep = fs.send_packet(ro_h, P.packet(0, load_in, {pid = true, raw_words = 18}), slots.pkt)
        assert(load_rep.transport == 0 and load_rep.result == 0, "KH: LoadNRO failed")
        local mapped_base = P.u64(load_rep.data, 0)
        local mapped_entry = mapped_base + 0x80
        ctx.mappedBase = mapped_base
        t2c("bs.load_nro")

        local args_str = M.build_bootstrap_args({
            candidateHandle  = ctx.candidateHandle,
            dataOffset       = ep.dataOffset,
            dataEntryOffset  = ep.dataEntryOffset,
            row              = lrow,
            rowVptr          = lrow.vptr,
            waiters          = ctx.layout.waiters,
            apiWorkers       = bootstrapWorkers,
            event            = ctx.gateEvent,
            exportedHandle   = bs_readiness.handle,
            table            = ctx.layout.table,
            loaderDomain     = loader_dom,
            loaderEntryIndex = ((ctx.loaderRoot.entry - ctx.layout.table) / 0x30) + 1,
            donor            = ctx.donorRow,
            pm               = ctx.pm,
            flags            = 0x14,
            storageId        = 3,
            pthreadCreate    = rt.SDK + P.OFFSETS.SDK.PTHREAD_CREATE,
            pthreadTryWait   = 0,
            -- Round 8: round 7 proved the gate exchange succeeded (op=7
            -- result=0x0) and the 0x1759 came only from the !pm.completed
            -- check, because the OS_TICK stub returned from pthread_join
            -- immediately while the PM launch worker was still running.  The
            -- 05:58 run with the real SDK pthread_join sat at op=7 instead, so
            -- the worker had not finished after the gate restore.  Use the
            -- real join again (upstream Seedsow does the same); the host never
            -- joins this thread and its op=7 watchdog bounds the monitor loop.
            pthreadJoin      = rt.SDK + P.OFFSETS.SDK.PTHREAD_JOIN,
            roHandle         = ro_h,
            fsRoot           = ctx.bootstrapFsRoot,
            packagePath      = "@Sdcard:/kaihen/bin/hen/exefs.nsp",
            fsProcessHandle  = ctx.fsProcess.handle,
            notifierHandle   = ctx.notifier.handle,
            loaderCopyHandle = ctx.loaderCopy.handle,
        })

        local args_addr = arena_alloc(512)
        rt.wr(args_addr, args_str)
        t2c("bs.args")

        -- ------------------------------------------------------------------
        -- Round-6 diagnostics: read-only host client on ro:dmnt (its own
        -- session, separate from the bootstrap's reader). RO 0x524f0016
        -- reads FS memory through RO's process mapping; it never touches the
        -- shared retained endpoint, so it is safe while op is 2/4. The
        -- results tell us which DomainMount::exchange precondition or read
        -- produced 0x1759. Every call is pcall-guarded and read-only; the
        -- wake policy below is unchanged.
        -- ------------------------------------------------------------------
        local diag = {
            ro = 0, fsPid = nil, enabled = false, setupOk = false,
            errors = 0, reads = 0, okReads = 0, buf = 0, baseline = nil,
            vptr = {}, leaveN = 0, fails = {}, heapRead = false,
        }
        local function diag_log(fmt, ...)
            kh_log(str_format(fmt, ...))
        end
        -- Raw RO process read. cmd 0x524f0016 = OuncehenRoProcessReadCodeCommand
        -- (checkCodeBlock: CodeStatic/CodeMutable only), cmd 0x524f001b =
        -- OuncehenRoReadFsHeapCommand (checkHeapBlock: MemType_Heap, Perm_Rw).
        -- Takes an explicit pid so diag_ensure can probe candidates first.
        local function diag_raw_read(pid, addr, size, buf, cmd)
            local pkt = P.packet(cmd or 0x524f0016,
                P.u64s(pid) .. P.u64s(addr) .. P.u64s(size) .. P.u64s(0),
                {copies = {ctx.fsProcess.handle}, b = {{addr = buf, size = size, mode = 1}}})
            local rep = fs.send_packet_tls(diag.ro, pkt)
            if rep.transport ~= 0 then
                return nil, 0x7FF10000 + (rep.transport % 0x10000)
            end
            if not rep.sfco then return nil, 0x7FF20000 end
            if rep.result ~= 0 then return nil, rep.result end
            return rt.rd(buf, size), 0
        end
        local function diag_ro_read(addr, size)
            if diag.ro == 0 or not diag.enabled then return nil, 0x7FF00001 end
            if size <= 0 or size > 0x4000 then return nil, 0x7FF00002 end
            local ok, res, rrc = pcall(diag_raw_read, diag.fsPid, addr, size, diag.buf)
            if not ok then
                diag.errors = diag.errors + 1
                diag_log("KH: diag read error addr=0x%x size=0x%x err=%s", addr, size, tostring(res))
                return nil, 0x7FF30000
            end
            if res == nil and rrc == 0x1759 then
                -- BadRequest from the code read: retry the same range with
                -- the heap read command before giving up.
                local hok, hres, hrc = pcall(diag_raw_read, diag.fsPid, addr, size, diag.buf, 0x524f001b)
                if hok and hres ~= nil then
                    res, rrc = hres, 0
                    if not diag.heapRead then
                        diag.heapRead = true
                        diag_log("KH: diag heap-read fallback works addr=0x%x size=0x%x", addr, size)
                    end
                elseif hok then
                    local key = str_format("0x%x", addr)
                    if not diag.fails[key] then
                        diag.fails[key] = true
                        diag_log("KH: diag read rejected addr=0x%x size=0x%x codeRc=0x%x heapRc=0x%x",
                            addr, size, rrc, hrc or 0)
                    end
                end
            elseif res == nil then
                local key = str_format("0x%x", addr)
                if not diag.fails[key] then
                    diag.fails[key] = true
                    diag_log("KH: diag read failed addr=0x%x size=0x%x rc=0x%x", addr, size, rrc or 0)
                end
            end
            diag.reads = diag.reads + 1
            if res == nil then
                diag.errors = diag.errors + 1
            else
                diag.okReads = diag.okReads + 1
            end
            return res, rrc
        end
        local function diag_ro_read_chunks(addr, size, chunk)
            chunk = chunk or 0x400
            local parts, bad, firstRc = {}, 0, nil
            local at = 0
            while at < size do
                local n = size - at
                if n > chunk then n = chunk end
                local b, rc = diag_ro_read(addr + at, n)
                if b then
                    parts[#parts + 1] = b
                else
                    parts[#parts + 1] = str_rep("\0", n)
                    bad = bad + 1
                    if firstRc == nil then firstRc = rc end
                end
                at = at + n
            end
            return table.concat(parts), bad, firstRc
        end
        -- QueryFsMemory (0x524f001a): returns the FS process MemoryInfo for an
        -- address (block base/size/type/attr/perm). Read-only; size/reserved
        -- must be zero in the request payload.
        local function diag_query_mem(tag, addr)
            if diag.ro == 0 or not diag.enabled then return end
            pcall(function()
                local pkt = P.packet(0x524f001a,
                    P.u64s(diag.fsPid) .. P.u64s(addr) .. P.u64s(0) .. P.u64s(0),
                    {copies = {ctx.fsProcess.handle}, b = {{addr = diag.buf, size = 0x28, mode = 1}}})
                local rep = fs.send_packet_tls(diag.ro, pkt)
                if rep.transport ~= 0 or not rep.sfco or rep.result ~= 0 then
                    diag_log("KH: mem[%s] addr=0x%x failed transport=0x%x sfco=%s rc=0x%x",
                        tag, addr, rep.transport or 0, tostring(rep.sfco), rep.result or 0)
                    return
                end
                local b = rt.rd(diag.buf, 0x28)
                diag_log("KH: mem[%s] addr=0x%x block=0x%x+0x%x type=%d attr=0x%x perm=0x%x ipc=%d dev=%d",
                    tag, addr, P.u64(b, 0), P.u64(b, 8), P.u32(b, 16), P.u32(b, 20),
                    P.u32(b, 24), P.u32(b, 28), P.u32(b, 32))
            end)
        end
        local function diag_memmap(tag)
            if diag.ro == 0 or not diag.enabled then return end
            diag_query_mem(tag, ctx.layout.table)
            diag_query_mem(tag, lrow.address)
            diag_query_mem(tag, lrow.request)
            diag_query_mem(tag, ctx.loaderRoot.object)
            if ctx.donorRow then
                diag_query_mem(tag, ctx.donorRow.entry)
                diag_query_mem(tag, ctx.donorRow.object)
            end
        end
        local function diag_vptr(obj, refresh)
            if not obj or obj == 0 then return {val = 0, rc = 0, ok = false} end
            if not refresh and diag.vptr[obj] then return diag.vptr[obj] end
            local b, rc = diag_ro_read(obj, 8)
            local r
            if b then r = {val = P.u64(b, 0), rc = 0, ok = true}
            else r = {val = 0, rc = rc, ok = false} end
            diag.vptr[obj] = r
            return r
        end
        local function diag_args(tag)
            local b = rt.rd(args_addr + 176, 64)
            diag_log("KH: diag args[%s] table=0x%x domain=0x%x root_id=%d donor_entry=0x%x donor_object=0x%x donor_meta=0x%x donor_vptr=0x%x title_le=%s",
                tag, P.u64(b, 0), P.u64(b, 8), P.u64(b, 16), P.u64(b, 24), P.u64(b, 32),
                P.u64(b, 40), P.u64(b, 48), P.hex(str_sub(b, 57, 64)))
        end
        local function diag_session(tag)
            local b, rc = diag_ro_read(lrow.address, 0x88)
            if not b then
                diag_log("KH: diag session[%s] read failed rc=0x%x", tag, rc)
                return
            end
            diag_log("KH: diag session[%s] parent=0x%x wait=0x%x tag=0x%x state=%d recvres=%d recv=0x%x req=0x%x cap=0x%x domain=0x%x meta=0x%x",
                tag, P.u64(b, 0x28), P.u32(b, 0x30), P.u64(b, 0x38), P.u32(b, 0x40), P.u32(b, 0x44),
                P.u32(b, 0x48), P.u64(b, 0x60), P.u64(b, 0x68), P.u64(b, 0x70), P.u64(b, 0x78))
        end
        local function diag_request(tag)
            local b, rc = diag_ro_read(lrow.request, 0x100)
            if not b then
                diag_log("KH: diag request[%s] read failed rc=0x%x", tag, rc)
                return
            end
            local o = nil
            for pos = 0, 0x100 - 4, 4 do
                if P.u32(b, pos) == P.SFCI_MAGIC then o = pos; break end
            end
            if not o then
                for pos = 1, 0x100 - 4 do
                    if pos % 4 ~= 0 and P.u32(b, pos) == P.SFCI_MAGIC then o = pos; break end
                end
            end
            local w0, w1 = P.u32(b, 0), P.u32(b, 4)
            if o and o >= 16 and o + 32 <= 0x100 then
                local dh = o - 16
                local endb = dh + 48
                if endb > 0x100 then endb = 0x100 end
                diag_log("KH: diag request[%s] w0=0x%x w1=0x%x sfci@0x%x dtype=%d dsize=%d dobj=%d cmd=%d tok=0x%x attrs=%d storage=%d prog_le=%s raw=%s",
                    tag, w0, w1, o, str_byte(b, dh + 1), P.u16(b, dh + 2), P.u32(b, dh + 4),
                    P.u32(b, o + 8), P.u32(b, o + 12), str_byte(b, o + 17), str_byte(b, o + 18),
                    P.hex(str_sub(b, o + 25, o + 32)), P.hex(str_sub(b, dh + 1, endb)))
            else
                diag_log("KH: diag request[%s] w0=0x%x w1=0x%x noSFCI raw=%s",
                    tag, w0, w1, P.hex(str_sub(b, 1, 64)))
            end
        end
        local function diag_report(tag)
            if diag.ro == 0 or not diag.enabled then return end
            pcall(function()
                local pkt = P.packet(0x524f0018, "", {b = {{addr = diag.buf, size = 0x200, mode = 1}}})
                local rep = fs.send_packet_tls(diag.ro, pkt)
                if rep.transport ~= 0 or not rep.sfco or rep.result ~= 0 then
                    diag_log("KH: diag ro[%s] failed transport=0x%x result=0x%x", tag,
                        rep.transport or 0, rep.result or 0)
                    return
                end
                local b = rt.rd(diag.buf, 272)
                diag_log("KH: diag ro[%s] acc_ldr1=%d acc_ldr2=%d acc_dmnt=%d ldrreq=%d parsed=%d rejected=%d last_port=%d last_type=%d last_cmd=0x%x last_res=0x%x dw=%d ch=%d mh=%d cleanup=%d imgrej=%d clean_res=0x%x img=0x%x bss=0x%x last_req=%s",
                    tag, P.u32(b, 0), P.u32(b, 4), P.u32(b, 8), P.u32(b, 12), P.u32(b, 16),
                    P.u32(b, 20), P.u32(b, 24), P.u32(b, 28), P.u32(b, 32), P.u32(b, 36),
                    P.u32(b, 40), P.u32(b, 44), P.u32(b, 48), P.u32(b, 52), P.u32(b, 120),
                    P.u32(b, 124), P.u64(b, 128), P.u64(b, 136), P.hex(str_sub(b, 57, 112)))
            end)
        end
        local function diag_domain(tag, refresh)
            if diag.ro == 0 or not diag.enabled then return end
            pcall(function()
                local dom = ctx.loaderRoot.domain
                local head = dom + 0x20
                local hb, hrc = diag_ro_read(head, 8)
                if not hb then
                    diag_log("KH: diag dom[%s] head read failed rc=0x%x", tag, hrc)
                    return
                end
                local nextp = P.u64(hb, 0)
                local seen, count, shown, term = {}, 0, 0, "stop"
                while true do
                    if nextp == head then term = "head"; break end
                    if nextp == 0 then term = "null"; break end
                    if count >= 128 or seen[nextp] then term = "loop"; break end
                    seen[nextp] = true
                    local eb, erc = diag_ro_read(nextp, 0x30)
                    if not eb then
                        diag_log("KH: diag dom[%s] entry read failed at=0x%x rc=0x%x after=%d",
                            tag, nextp, erc, count)
                        term = "readfail"
                        break
                    end
                    local owner = P.u64(eb, 0x18)
                    local obj = P.u64(eb, 0x20)
                    local meta = P.u64(eb, 0x28)
                    local id = 0
                    if nextp >= ctx.layout.table and ((nextp - ctx.layout.table) % 0x30) == 0 then
                        id = ((nextp - ctx.layout.table) / 0x30) + 1
                    end
                    local v = diag_vptr(obj, refresh)
                    count = count + 1
                    if shown < 40 then
                        shown = shown + 1
                        diag_log("KH: diag dom[%s] #%d id=%d at=0x%x owner=0x%x ownerOk=%s object=0x%x meta=0x%x vptr=0x%x vrc=0x%x",
                            tag, count, id, nextp, owner, tostring(owner == dom), obj, meta, v.val, v.rc or 0)
                        if obj ~= 0 and shown <= 12 then diag_query_mem(tag, obj) end
                    end
                    nextp = P.u64(eb, 0)
                end
                diag_log("KH: diag dom[%s] count=%d term=%s", tag, count, term)
            end)
        end
        local function diag_table(tag, baseline, refresh)
            if diag.ro == 0 or not diag.enabled then return nil end
            -- Round 7: single 0x4000 read first (one RO request), falling back
            -- to 16 x 0x400 chunks only if the single read is rejected.
            local tbytes, bad, frc = diag_ro_read_chunks(ctx.layout.table, 0x4000, 0x4000)
            if bad > 0 then
                diag_log("KH: diag table[%s] single bad=%d firstRc=0x%x retry chunk=0x400", tag, bad, frc or 0)
                tbytes, bad, frc = diag_ro_read_chunks(ctx.layout.table, 0x4000, 0x400)
            end
            if bad > 0 then
                diag_log("KH: diag table[%s] partial bad=%d firstRc=0x%x", tag, bad, frc or 0)
            end
            local nrows, nchanged, out, vout = 0, 0, {}, {}
            for off = 0, 0x4000 - 0x30, 0x30 do
                local owner = P.u64(tbytes, off + 0x18)
                local obj   = P.u64(tbytes, off + 0x20)
                local meta  = P.u64(tbytes, off + 0x28)
                local active = (owner ~= 0 or obj ~= 0 or meta ~= 0)
                if active then nrows = nrows + 1 end
                if baseline then
                    local changed = false
                    for i = 1, 0x30 do
                        if str_byte(tbytes, off + i) ~= str_byte(baseline, off + i) then
                            changed = true
                            break
                        end
                    end
                    if changed then
                        nchanged = nchanged + 1
                        if nchanged <= 24 then
                            out[#out + 1] = str_format("id=%d at=0x%x owner=0x%x object=0x%x meta=0x%x was(0x%x,0x%x,0x%x)",
                                (off / 0x30) + 1, ctx.layout.table + off, owner, obj, meta,
                                P.u64(baseline, off + 0x18), P.u64(baseline, off + 0x20), P.u64(baseline, off + 0x28))
                        end
                        if refresh and active and obj ~= 0 and #vout < 12 then
                            local v = diag_vptr(obj, true)
                            vout[#vout + 1] = str_format("id=%d obj=0x%x meta=0x%x vptr=0x%x vrc=0x%x",
                                (off / 0x30) + 1, obj, meta, v.val, v.rc or 0)
                        end
                    end
                elseif active and #out < 24 then
                    out[#out + 1] = str_format("id=%d at=0x%x owner=0x%x object=0x%x meta=0x%x",
                        (off / 0x30) + 1, ctx.layout.table + off, owner, obj, meta)
                end
            end
            diag_log("KH: diag table[%s] rows=%d changed=%d %s", tag, nrows, nchanged, table.concat(out, " | "))
            if #vout > 0 then
                diag_log("KH: diag tablevptr[%s] %s", tag, table.concat(vout, " | "))
            end
            return tbytes
        end
        local function diag_row_lookup(entry, tag, label, refresh)
            local rb, rc = diag_ro_read(entry, 0x30)
            if not rb then
                diag_log("KH: diag row[%s] %s at=0x%x read failed rc=0x%x", tag, label, entry, rc)
                return
            end
            local obj = P.u64(rb, 0x20)
            local v = diag_vptr(obj, refresh)
            local id = 0
            if entry >= ctx.layout.table and ((entry - ctx.layout.table) % 0x30) == 0 then
                id = ((entry - ctx.layout.table) / 0x30) + 1
            end
            diag_log("KH: diag row[%s] %s at=0x%x id=%d owner=0x%x object=0x%x meta=0x%x vptr=0x%x vrc=0x%x",
                tag, label, entry, id, P.u64(rb, 0x18), obj, P.u64(rb, 0x28), v.val, v.rc or 0)
        end
        local function diag_rowinfo(tag, refresh)
            if diag.ro == 0 or not diag.enabled then return end
            diag_row_lookup(ctx.loaderRoot.entry, tag, "loaderRoot", refresh)
            if ctx.donorRow and ctx.donorRow.entry then
                diag_row_lookup(ctx.donorRow.entry, tag, "inputDonor", refresh)
            end
        end
        local function diag_full(tag, refresh)
            if diag.ro == 0 or not diag.enabled then return end
            -- Table first: this is the only sample that still sees the exact
            -- row contents right after the op left 4/2 (before post-run cleanups).
            local tb = diag_table(tag, (tag == "base") and nil or diag.baseline, refresh)
            if tag == "base" then diag.baseline = tb end
            diag_args(tag)
            local d = rt.rd(args_addr + 200, 32)
            local d_obj = P.u64(d, 8)
            local d_vptr = P.u64(d, 24)
            if d_obj ~= 0 then
                -- NOTE: this is the Lua-side input copy at args_addr+200
                -- (ctx.donorRow, the save mount root row), NOT the package
                -- donor written by package.open into a stack copy.
                local dv = diag_vptr(d_obj, refresh)
                diag_log("KH: diag in_donor[%s] object=0x%x object_vptr=0x%x vrc=0x%x cfg_vptr=0x%x match=%s",
                    tag, d_obj, dv.val, dv.rc or 0, d_vptr, tostring(dv.ok and dv.val == d_vptr))
            end
            diag_rowinfo(tag, refresh)
            diag_domain(tag, refresh)
            diag_session(tag)
            diag_request(tag)
            diag_report(tag)
            diag_memmap(tag)
        end
        local function diag_light(tag)
            if diag.ro == 0 or not diag.enabled then return end
            diag_session(tag)
            diag_request(tag)
        end
        local function diag_ensure()
            local ok, err = pcall(function()
                diag.buf = arena_alloc(0x4000)
                assert(type(fs.send_packet_tls) == "function", "send_packet_tls missing")
                assert(ctx.fsProcess and ctx.fsProcess.handle and ctx.fsProcess.handle ~= 0,
                    "fsProcess handle missing")
                -- Own ro:dmnt session via TIPC GetService on the exported sm
                -- session (same path as the bootstrap's reader session). Open
                -- it first so the pid probe below can use it.
                rt.memset(slots.pkt, 0, 0x80)
                rt.wr(slots.pkt, P.tipc_get_service_packet("ro:dmnt"))
                local trc = rt.send_ipc(ctx.pm.sm, slots.pkt)
                local raw20 = rt.rd(slots.pkt, 20)
                local res16 = P.u32(raw20, 16)
                local h12 = P.u32(raw20, 12)
                diag_log("KH: diag ro open tipcTransport=0x%x result=0x%x handle=0x%x", trc, res16, h12)
                assert(trc == 0 and res16 == 0 and h12 > 0 and h12 < 0xFFFF8000, "ro:dmnt open failed")
                diag.ro = track(h12, "diag-ro-dmnt")

                -- FS pid. Round 6: pm:shell cmd 12 and pm:dmnt cmd 2 both
                -- returned 0x20f for the FS program id. Keep those attempts
                -- for the record, then scan pids with pm:dmnt cmd 7
                -- (GetProgramId(pid)), falling back to pm:info cmd 0.
                local FS_PROG = 0x0400000000000000
                local pid, via = nil, "none"
                local q = fs.send_packet(ctx.pm.shell, P.packet(12, P.u64s(FS_PROG)), slots.pkt2)
                if q.transport == 0 and q.sfco and q.result == 0 then
                    local v = P.u64(q.data, 0)
                    if v > 1 then pid, via = v, "shell12" end
                end
                diag_log("KH: diag pid shell12 transport=0x%x sfco=%s result=0x%x pid=%d",
                    q.transport or 0, tostring(q.sfco), q.result or 0, pid or 0)
                if not pid then
                    local q2 = fs.send_packet(ctx.pm.monitor, P.packet(2, P.u64s(FS_PROG)), slots.pkt2)
                    if q2.transport == 0 and q2.sfco and q2.result == 0 then
                        local v = P.u64(q2.data, 0)
                        if v > 1 then pid, via = v, "dmnt2" end
                    end
                    diag_log("KH: diag pid dmnt2 transport=0x%x sfco=%s result=0x%x pid=%d",
                        q2.transport or 0, tostring(q2.sfco), q2.result or 0, pid or 0)
                end
                local function scan(source, sendfn, lo, hi)
                    local hits, hist, horder, firstOther = {}, {}, {}, nil
                    for cpid = lo, hi do
                        local okq, qq = pcall(sendfn, cpid)
                        if not okq or type(qq) ~= "table" then
                            qq = {transport = 0xE02, result = 0}
                        end
                        if qq.transport == 0 and qq.sfco and qq.result == 0 then
                            local v = P.u64(qq.data, 0)
                            if v == FS_PROG then
                                if #hits < 16 then hits[#hits + 1] = str_format("%d:0x%x", cpid, v) end
                                if pid == nil then pid, via = cpid, source end
                            elseif firstOther == nil then
                                firstOther = str_format("pid=%d prog=0x%x", cpid, v)
                            end
                        else
                            local key = str_format("0x%x", (qq.result or 0) % 0x100000000)
                            if qq.transport ~= 0 then key = str_format("t0x%x", qq.transport) end
                            if not hist[key] then
                                if #horder < 8 then horder[#horder + 1] = key end
                                hist[key] = 0
                            end
                            if hist[key] then hist[key] = hist[key] + 1 end
                        end
                    end
                    local hs, os = {}, {}
                    for i = 1, #horder do hs[#hs + 1] = str_format("%s:%d", horder[i], hist[horder[i]]) end
                    for i = 1, #hits do os[#os + 1] = hits[i] end
                    diag_log("KH: diag pid scan %s range=%d..%d hits=%d [%s] other=%s hist=[%s]",
                        source, lo, hi, #os, table.concat(os, ","), tostring(firstOther), table.concat(hs, ","))
                    return #os
                end
                if not pid then
                    local n = scan("dmnt7", function(cpid)
                        return fs.send_packet(ctx.pm.monitor, P.packet(7, P.u64s(cpid)), slots.pkt2)
                    end, 1, 512)
                    if n == 0 then
                        scan("dmnt7", function(cpid)
                            return fs.send_packet(ctx.pm.monitor, P.packet(7, P.u64s(cpid)), slots.pkt2)
                        end, 513, 1024)
                    end
                end
                if not pid then
                    -- pm:info cmd 0 (pminfoGetProgramId(pid)) fallback.
                    local iok, ierr = pcall(function()
                        rt.memset(slots.pkt, 0, 0x80)
                        rt.wr(slots.pkt, P.tipc_get_service_packet("pm:info"))
                        local itrc = rt.send_ipc(ctx.pm.sm, slots.pkt)
                        local iraw = rt.rd(slots.pkt, 20)
                        local ires, ih = P.u32(iraw, 16), P.u32(iraw, 12)
                        diag_log("KH: diag pm:info open tipcTransport=0x%x result=0x%x handle=0x%x", itrc, ires, ih)
                        assert(itrc == 0 and ires == 0 and ih > 0 and ih < 0xFFFF8000, "pm:info open failed")
                        local ihh = track(ih, "diag-pm-info")
                        local n = scan("info0", function(cpid)
                            return fs.send_packet(ihh, P.packet(0, P.u64s(cpid)), slots.pkt2)
                        end, 1, 512)
                        if n == 0 then
                            scan("info0", function(cpid)
                                return fs.send_packet(ihh, P.packet(0, P.u64s(cpid)), slots.pkt2)
                            end, 513, 1024)
                        end
                    end)
                    if not iok then
                        diag_log("KH: diag pm:info scan failed: %s", tostring(ierr))
                    end
                end
                -- Round 8: round 7's probe bug (`pcall` returns ok, data, rc;
                -- it captured the data string as the rc) made every candidate
                -- look unverified while still accepting dmnt7's first bogus
                -- hit (143), so every RO read returned 0x1759.  Verify for
                -- real and brute-force the FS pid when the PM queries miss.
                local probeAddr = (ctx.donorRow and ctx.donorRow.entry) or ctx.loaderRoot.entry
                local function probe_pid(cpid, addr, want)
                    local ok1, data1, rc1 = pcall(diag_raw_read, cpid, addr, #want, diag.buf)
                    if ok1 and data1 ~= nil and rc1 == 0 and data1 == want then
                        return "cmd16"
                    end
                    local ok2, data2, rc2 = pcall(diag_raw_read, cpid, addr, #want, diag.buf, 0x524f001b)
                    if ok2 and data2 ~= nil and rc2 == 0 and data2 == want then
                        return "cmd1b"
                    end
                    return nil
                end
                local verified, pmode = nil, nil
                if pid then
                    local wantProbe = read_fs(probeAddr, 0x30)
                    pmode = probe_pid(pid, probeAddr, wantProbe)
                    diag_log("KH: diag pid test cand=%d addr=0x%x ok=%s mode=%s",
                        pid, probeAddr, tostring(pmode ~= nil), tostring(pmode))
                    if pmode then verified = pid end
                end
                if not verified then
                    local want10 = read_fs(ctx.layout.table, 0x10)
                    local t0 = rt.now_ms()
                    local nprobe = 0
                    for cpid = 1, 1024 do
                        if cpid ~= pid then
                            nprobe = nprobe + 1
                            local m = probe_pid(cpid, ctx.layout.table, want10)
                            if m then
                                verified, pmode = cpid, m
                                via = "brute-" .. m
                                break
                            end
                        end
                    end
                    diag_log("KH: diag pid brute found=%s probes=%d ms=%d mode=%s",
                        tostring(verified), nprobe, rt.now_ms() - t0, tostring(pmode))
                end
                assert(verified, "fs pid query failed")
                diag.fsPid = verified
                pid = verified

                diag.enabled = true
                diag.setupOk = true
                diag_log("KH: diag setup ok ro=0x%x fsPid=%d via=%s buf=0x%x", diag.ro, diag.fsPid, via, diag.buf)
            end)
            if not ok then
                diag.enabled = false
                diag.setupOk = false
                if diag.ro ~= 0 then pcall(rt.close_handle, diag.ro) end
                diag.ro = 0
                diag_log("KH: diag setup failed: %s", tostring(err))
                return false
            end
            return true
        end

        -- ------------------------------------------------------------------
        -- Round 8 watch: with the real pthread_join the bootstrap blocks at
        -- op=7 until its PM launch worker completes.  While it waits, sample
        -- the Loader server session, the captured request buffer, the loader
        -- domain list, the game-process thread ring and pm:dmnt(HEN) from the
        -- host main thread over the retained endpoint (safe: the bootstrap
        -- main thread is blocked in join and is not using the endpoint).
        -- All reads are read-only; nothing here joins the bootstrap thread.
        -- ------------------------------------------------------------------
        local watch = { sig = {}, lastAt = -100000, samples = 0 }
        local watch_wait_buf = arena_alloc(0x40)
        local watch_handle_buf = arena_alloc(0x40)
        local function watch_decode_request(rb)
            local w0 = P.u32(rb, 0)
            if w0 == 0xFFFFFFFF then return "marker(0xffffffff)" end
            local o = nil
            for pos = 0, 0x100 - 4, 4 do
                if P.u32(rb, pos) == P.SFCI_MAGIC then o = pos; break end
            end
            local raw = P.hex(str_sub(rb, 1, 48))
            if o and o >= 16 and o + 32 <= 0x100 then
                local dh = o - 16
                local dtype = str_byte(rb, dh + 1)
                local dobj = P.u32(rb, dh + 4)
                if dtype == 2 then
                    return str_format("close obj=0x%x raw=%s", dobj, raw)
                end
                return str_format("w0=0x%x w1=0x%x dtype=%d dsize=%d dobj=%d cmd=0x%x attrs=%d storage=%d prog_le=%s raw=%s",
                    w0, P.u32(rb, 4), dtype, P.u16(rb, dh + 2), dobj, P.u32(rb, o + 8),
                    str_byte(rb, o + 17), str_byte(rb, o + 18),
                    P.hex(str_sub(rb, o + 25, o + 32)), raw)
            end
            return str_format("w0=0x%x w1=0x%x raw=%s", w0, P.u32(rb, 4), raw)
        end
        local function watch_pm_query()
            local okq, q = pcall(fs.send_packet, ctx.pm.monitor, P.packet(2, M.HEN_TITLE_STR), slots.pkt2)
            if okq and type(q) == "table" then
                local pidv = 0
                if q.transport == 0 and q.sfco and q.result == 0 then pidv = P.u64(q.data, 0) end
                return str_format("transport=0x%x result=0x%x pid=%d", q.transport or 0, q.result or 0, pidv)
            end
            return "send err " .. tostring(q)
        end
        local function watch_sample(tag, el, op)
            -- Loader server session view + waiter selections
            local sb = read_fs(lrow.address, 0x88)
            local parent  = P.u64(sb, 0x28)
            local wait    = P.u32(sb, 0x30)
            local state   = P.u32(sb, 0x40)
            local recvres = P.u32(sb, 0x44)
            local recv    = P.u32(sb, 0x48)
            local req     = P.u64(sb, 0x60)
            local selb = read_fs(ctx.layout.waiters[1] + 0x10, 6 * 0x110 + 8)
            local sel, selmask = {}, 0
            for i = 0, 6 do
                local v = P.u64(selb, i * 0x110)
                if v ~= 0 then
                    selmask = selmask + 1
                    sel[#sel + 1] = str_format("%d:0x%x", i + 1, v)
                end
            end
            local ssig = str_format("%x:%x:%d:%d:%x:%s", parent, wait, state, recvres, req, table.concat(sel, ","))
            if ssig ~= watch.sig.sess then
                watch.sig.sess = ssig
                kh_log(str_format("KH: watch[%s t=%dms op=%d] sess parent=0x%x wait=0x%x state=%d recvres=%d recv=0x%x req=0x%x sel=[%s]",
                    tag, el, op, parent, wait, state, recvres, recv, req, table.concat(sel, " ")))
            end
            -- Captured request bytes (last request the kernel copied into the buffer)
            local rb = read_fs(lrow.request, 0x100)
            if rb ~= watch.sig.req then
                watch.sig.req = rb
                kh_log(str_format("KH: watch[%s t=%dms op=%d] req buf: %s", tag, el, op, watch_decode_request(rb)))
            end
            -- Loader domain entries
            local rows = domain_entries(ctx.loaderRoot.domain)
            local parts, rsig = {}, {}
            for i, r in ipairs(rows) do
                rsig[#rsig + 1] = str_format("%d:%x:%x", r.id, r.object, r.metadata)
                if i <= 12 then
                    parts[#parts + 1] = str_format("id=%d at=0x%x obj=0x%x meta=0x%x", r.id, r.entry, r.object, r.metadata)
                end
            end
            local dsig = table.concat(rsig, "|")
            if dsig ~= watch.sig.dom then
                watch.sig.dom = dsig
                kh_log(str_format("KH: watch[%s t=%dms op=%d] dom count=%d %s", tag, el, op, #rows, table.concat(parts, " | ")))
            end
            -- pm:dmnt GetProcessId(HEN): the monitor session is idle until op=8
            if op == 7 then
                local qs = watch_pm_query()
                if qs ~= watch.sig.pm then
                    watch.sig.pm = qs
                    kh_log(str_format("KH: watch[%s t=%dms op=%d] pm:dmnt HEN %s", tag, el, op, qs))
                end
            end
            -- Game-process thread ring (nnSdk ThreadManager ring head = rt.SDK + 0x830)
            local okr, rerr = pcall(function()
                local head = rt.SDK + 0x830
                local cur = P.u64(rt.rd(head, 8), 0)
                local seen, n, musl = {}, 0, 0
                while cur ~= head and cur ~= 0 and n < 128 and not seen[cur] do
                    if cur < 0x10000 or cur >= 0x8000000000 or (cur % 8) ~= 0 then
                        error(str_format("ring node pointer invalid 0x%x", cur))
                    end
                    seen[cur] = true
                    n = n + 1
                    local tb = rt.rd(cur, 0x220)
                    local st    = str_byte(tb, 0x41)
                    local h     = P.u32(tb, 0x1B8)
                    local entry = P.u64(tb, 0x68)
                    local arg   = P.u64(tb, 0x60)
                    local size  = P.u64(tb, 0x58)
                    local magic = P.u32(tb, 0x1C0)
                    local nextp = P.u64(tb, 0)
                    local is_musl = (magic == 0x54700101) or (arg == cur + 0x1C0)
                    if is_musl then musl = musl + 1 end
                    local exited = "na"
                    if h > 0 and h < 0xFFFF8000 then
                        rt.wr_u64(watch_wait_buf, 0)
                        rt.wr_u32(watch_handle_buf, h)
                        local src = P.u32_norm(rt.N.call_deep(rt.SDK + P.OFFSETS.SDK.SVC_WAIT_SYNC,
                            watch_wait_buf, watch_handle_buf, 1, 0, 0))
                        if src == 0 then exited = "yes"
                        elseif src == 0xea01 then exited = "no"
                        else exited = str_format("rc0x%x", src) end
                    end
                    local key = "thr_" .. str_format("%x", cur)
                    local tsig = str_format("%d:%x:%s", st, h, exited)
                    local prev = watch.sig[key]
                    if prev == nil then
                        watch.sig[key] = tsig
                        if is_musl then
                            kh_log(str_format("KH: watch[%s t=%dms op=%d] thr addr=0x%x state=%d alias=%d size=0x%x entry=0x%x arg=0x%x handle=0x%x exited=%s magic=0x%x ufunc=0x%x uarg=0x%x ret=0x%x",
                                tag, el, op, cur, st, str_byte(tb, 0x42), size, entry, arg, h, exited,
                                magic, P.u64(tb, 0x210), P.u64(tb, 0x208), P.u64(tb, 0x218)))
                        end
                    elseif prev ~= tsig then
                        watch.sig[key] = tsig
                        kh_log(str_format("KH: watch[%s t=%dms op=%d] thr addr=0x%x changed state=%d handle=0x%x exited=%s ret=0x%x",
                            tag, el, op, cur, st, h, exited, P.u64(tb, 0x218)))
                    end
                    cur = nextp
                end
                if n ~= watch.sig.ring_n then
                    watch.sig.ring_n = n
                    kh_log(str_format("KH: watch[%s t=%dms op=%d] game ring head=0x%x nodes=%d musl=%d",
                        tag, el, op, head, n, musl))
                end
            end)
            if not okr and not watch.sig.ring_err then
                watch.sig.ring_err = true
                kh_log("KH: watch ring walk failed: " .. tostring(rerr))
            end
        end

        -- Round 9: while bootstrap is between StartProcess (op=8) and the
        -- Connect step (op=9) that ends with henReleaseControlPort, HEN's
        -- migration-space port "mig:usr" is still registered.  A TIPC lookup
        -- on the exported SM session returns a plain Control session to the
        -- running HEN; accepted sessions stay open after ReleaseControlPort.
        -- Read-only status probes (0/8/9/25) then report GameArm, LayeredFS,
        -- hook and launch state for the rest of this process's life.
        local henCtl = { handle = 0, tries = 0, lastRc = 0 }
        local function hen_ctl_acquire(op)
            if henCtl.handle ~= 0 then return true end
            if not (ctx.pm and ctx.pm.sm and ctx.pm.sm ~= 0) then return false end
            henCtl.tries = henCtl.tries + 1
            rt.memset(slots.pkt, 0, 0x80)
            rt.wr(slots.pkt, P.tipc_get_service_packet("mig:usr"))
            local trc = rt.send_ipc(ctx.pm.sm, slots.pkt)
            if trc ~= 0 then henCtl.lastRc = trc; return false end
            local raw20 = rt.rd(slots.pkt, 20)
            local res = P.u32(raw20, 16)
            local h = P.u32(raw20, 12)
            if res ~= 0 or h == 0 or h >= 0xFFFF8000 then
                henCtl.lastRc = res
                return false
            end
            henCtl.handle = track(h, "hen-control")
            kh_log(str_format("KH: HEN control session handle=0x%x via=mig:usr op=%d tries=%d",
                henCtl.handle, op, henCtl.tries))
            return true
        end
        local function hen_probe_once()
            local parts = {}
            local function call(cmd)
                local r = fs.send_packet(henCtl.handle, P.packet(cmd, ""), slots.pkt2)
                if r.transport == 0 and r.result == 0 and r.sfco then return r end
                return nil, r
            end
            local r0, e0 = call(0)
            if not r0 then
                return str_format("status(FAIL transport=0x%x result=0x%x)",
                    (e0 and e0.transport) or 0, (e0 and e0.result) or 0), nil
            end
            parts[#parts + 1] = str_format("status(pid=%d proto=%d init=0x%x)",
                P.u64(r0.data, 0), P.u32(r0.data, 8), P.u32(r0.data, 12))
            local r8 = call(8)
            if r8 then
                parts[#parts + 1] = str_format("game(phase=%d result=0x%x serial=%d mounts=%d pid=%d)",
                    P.u32(r8.data, 0), P.u32(r8.data, 4), P.u32(r8.data, 8),
                    P.u32(r8.data, 12), P.u64(r8.data, 16))
            else
                parts[#parts + 1] = "game(FAIL)"
            end
            local r9, e9 = call(9)
            local lfPhase = nil
            if r9 then
                lfPhase = P.u32(r9.data, 0)
                local lfRes = P.u32(r9.data, 4)
                local lfU = P.u64(r9.data, 8)
                local uname = "binding"
                if lfPhase == 13 then uname = "reason"
                elseif lfRes ~= 0 then uname = "step" end
                parts[#parts + 1] = str_format("layeredfs(phase=%d result=0x%x %s=0x%x)",
                    lfPhase, lfRes, uname, lfU)
            else
                parts[#parts + 1] = str_format("layeredfs(FAIL transport=0x%x result=0x%x)",
                    (e9 and e9.transport) or 0, (e9 and e9.result) or 0)
            end
            local r25 = call(25)
            if r25 then
                parts[#parts + 1] = str_format(
                    "launch(hook=0x%x resume=0x%x pid=%d prog=0x%x observed=%d resumed=%d stage=%d ores=0x%x files=%d published=%d route=%d)",
                    P.u32(r25.data, 0), P.u32(r25.data, 4), P.u64(r25.data, 8), P.u64(r25.data, 16),
                    P.u32(r25.data, 24), P.u32(r25.data, 28), P.u32(r25.data, 32), P.u32(r25.data, 36),
                    P.u32(r25.data, 40), P.u32(r25.data, 44), P.u32(r25.data, 48))
            else
                parts[#parts + 1] = "launch(FAIL)"
            end
            return table.concat(parts, " "), lfPhase
        end
        local function hen_status_probe(tag, maxMs)
            if henCtl.handle == 0 then
                kh_log(str_format("KH: hen-status[%s] no control session (tries=%d lastRc=0x%x)",
                    tostring(tag), henCtl.tries, henCtl.lastRc))
                return nil
            end
            local deadline = rt.now_ms() + (maxMs or 0)
            local last = nil
            local last_lf = nil -- P2 fix: lfPhase of the most recent sample
            local count = 0
            local okp, errp = pcall(function()
                while true do
                    count = count + 1
                    local line, lfPhase = hen_probe_once()
                    last_lf = lfPhase
                    if line ~= last then
                        last = line
                        kh_log(str_format("KH: hen-status[%s] n=%d %s", tag, count, line))
                    end
                    if lfPhase and lfPhase >= 10 then break end
                    if line:find("status(FAIL", 1, true) then break end
                    if rt.now_ms() >= deadline then break end
                    rt.wait_ms(250)
                end
            end)
            if not okp then kh_log("KH: hen-status probe error: " .. tostring(errp)) end
            return last, last_lf
        end
        ctx.henProbe = hen_status_probe

        -- T0 baseline snapshots (before the bootstrap thread starts).
        -- Phase 1 (faster): the RO diagnostics cost ~4.0 s on the success path
        -- (diag_ensure pid scan + diag_full base). They are now opt-in via
        -- _G.S2_KH_DIAG=true and still run automatically on bootstrap failure
        -- (late diag in the post-run block below).
        local diag_force = (_G.S2_KH_DIAG == true)
        if diag_force then
            if diag_ensure() then
                pcall(diag_full, "base", true)
            end
        end
        t2c("bs.diag_base", "enabled=" .. tostring(diag.enabled) .. " force=" .. tostring(diag_force))

        local th_slot = arena_alloc(0x40)
        local crc = P.signed_ret(rt.N.call_deep(rt.SDK + P.OFFSETS.SDK.PTHREAD_CREATE,
            th_slot, 0, mapped_entry, args_addr, 0))
        assert(crc == 0, "KH: bootstrap pthread_create failed")
        -- Nora 2 musl pthread_t == ThreadType* (verified __nnmusl_CreateThread
        -- 0x4B9EE0 passes x24 as ThreadType* to nn::os::CreateThread and writes
        -- x24 to *out). Game SDK ThreadType kernel handle is at +0x1B8.
        ctx.bootstrapPthread = rt.rd_u64(th_slot)
        ctx.bootstrapThreadLive = true
        local function bootstrap_thread_exited()
            local pt = ctx.bootstrapPthread or 0
            if pt < 0x10000 or pt >= 281474976710656 then return false end
            local kh = rt.rd_u32(pt + 0x1B8)
            if kh == 0 or kh >= 0xFFFF8000 then return false end
            return wait_zero(kh) -- SVC_WAIT_SYNC timeout=10ms, rc==0 iff exited
        end
        t2c("bs.pthread_create")

        -- Poll args_addr + 408 (BootstrapOperation output). In handle-free mode
        -- bootstrap's cancelWorkers() only cancels our dummy KThreads, so the
        -- FS API workers only re-check the injected waiter selection when the
        -- park event is signaled. gate.step() publishes its 30-observation
        -- window itself: it writes 0xFFFFFFFF (ReceiptMarker) into the request
        -- header before observing, then injects config_.server into the
        -- waiting parent's selection field (waiter + 0x10). Both go through
        -- the shared retained endpoint's pointer field (data entry + 0x20),
        -- so the host must NEVER write that field here: read_fs/set_pointer
        -- would race the bootstrap and its Lua-side pointer cache goes stale
        -- after the first write. Peek the endpoint read-only instead: read
        -- the pointer field and classify the data bucket as "marker"
        -- (pointer == request, header == 0xFFFFFFFF) or "selection"
        -- (pointer == waiter + 0x10, selection == row.address). Wake only in
        -- those states, in short pulses, and never touch the event once op
        -- leaves Park/Mount: restore() signals the same event and requires it
        -- to be clear when it arms its observer.
        local deadline = rt.now_ms() + 180000
        local lastOp = -1
        local opFirstSeen, opOrder = {}, {}
        local t_mon0 = rt.now_ms()
        local pulseCount = 0
        local mon = { seenGameStart = false }
        local wakeActive = false
        local wakeStart = 0
        local wakeUntil = 0
        local wakeHoldMs = tonumber(_G.S2_KH_WAKE_HOLD_MS or 1) or 1
        if wakeHoldMs < 0 then wakeHoldMs = 0 end
        -- Round 8: per-op dwell timer and the op=5..9 watch watchdog.  With
        -- the real pthread_join the worker thread must finish while op=7; if
        -- op stays in 5..9 for watchLimitMs the run is already stuck, so stop
        -- watching early (this loop is on the Lua main thread: never block
        -- it, and never join the bootstrap thread from here).
        local opSince = rt.now_ms()
        local watchStart = nil
        local watchTimedOut = false
        local watchLimitMs = tonumber(_G.S2_KH_WATCH_MS or 20000) or 20000
        if watchLimitMs < 1000 then watchLimitMs = 1000 end
        local function wakeSignal()
            local rc = P.u32_norm(rt.N.call_deep(
                rt.SDK + P.OFFSETS.SDK.SVC_SIGNAL_EVENT,
                ctx.gateEvent.write, 0, 0, 0, 0))
            assert(rc == 0, "KH: bootstrap wake SignalEvent failed rc=" .. tostring(rc))
        end
        local function wakeClear()
            local rc = P.u32_norm(rt.N.call_deep(
                rt.SDK + P.OFFSETS.SDK.SVC_CLEAR_EVENT,
                ctx.gateEvent.read, 0, 0, 0, 0))
            assert(rc == 0, "KH: bootstrap wake ClearEvent failed rc=" .. tostring(rc))
            wakeActive = false
            -- Measured after ClearEvent returns; wakeStart was taken before
            -- SignalEvent, so width covers both SVC calls and the hold.
            -- Every clear path (marker gone, hold expired, op left {2,4}, loop
            -- exit) logs it, including the restore-race path.
            local width = rt.now_ms() - wakeStart
            kh_log(string.format("bootstrap wake clear #%d widthMs=%d", pulseCount, width))
        end
        local probe_buf = arena_alloc(0x40)
        local waiter_sel = {}
        for i = 1, #ctx.layout.waiters do
            waiter_sel[ctx.layout.waiters[i] + 0x10] = true
        end
        local function ep_peek(off, len)
            local r = fs.ipc_storage_read(ctx.candidateHandle, off, len, probe_buf)
            assert(r.transport == 0 and r.error == 0, "KH: step probe storage read failed")
            return rt.rd(probe_buf, len)
        end
        local function step_probe()
            local entry = ep_peek(ep.dataEntryOffset, 0x30)
            assert(P.u64(entry, 0) == ep.dataOffset and P.u64(entry, 8) == 0x4000 and
                str_byte(entry, 0x11) == 1, "KH: retained data descriptor changed")
            local ptr = P.u64(entry, 0x20)
            if ptr == lrow.request then
                if P.u32(ep_peek(ep.dataOffset, 4), 0) == 0xFFFFFFFF then
                    return "marker", ptr
                end
            elseif waiter_sel[ptr] then
                if P.u64(ep_peek(ep.dataOffset, 8), 0) == lrow.address then
                    return "selection", ptr
                end
            end
            return nil, ptr
        end
        local probeKey = nil
        local function step_probe_log(op, state, ptr)
            local key = tostring(state) .. ":" .. str_format("0x%x", ptr or 0)
            if key ~= probeKey then
                probeKey = key
                kh_log(str_format("bootstrap step probe op=%d state=%s ptr=0x%x",
                    op, tostring(state), ptr or 0))
                return true
            end
            return false
        end
        while rt.now_ms() < deadline do
            local out24 = rt.rd(args_addr + 408, 24)
            local op  = P.u32(out24, 0)
            local res = P.u32(out24, 4)
            local pid = P.u64(out24, 8)
            local now = rt.now_ms()
            local opChanged = (op ~= lastOp)
            if opChanged then
                kh_log(string.format("bootstrap op=%d result=0x%x", op, res))
                lastOp = op
                opSince = now
                if not opFirstSeen[op] then opFirstSeen[op] = now; opOrder[#opOrder + 1] = op end
            end
            -- Round 8: observe BEFORE the branch, but do not break until the
            -- terminal op has been sampled (round 7 broke on op=5/0x1759
            -- before diag or the watch could look at it).
            -- Round 9: pid (output.process_id, published at op=8) and the
            -- clock let a missed 12..15 block still end the monitor.
            mon.pid = pid
            mon.now = now
            local terminal = bootstrap_monitor_observe(mon, op, res)
            if terminal and mon.quietFinal then
                mon.quietFinal = false
                kh_log(str_format("bootstrap quiet-final op=10 pid=%d quietMs=%d (12..15 missed)",
                    pid, now - (mon.op10Since or now)))
            end
            if ctx.apiWorkerHandleFree and (op == 2 or op == 4) and not terminal then
                -- Round 7/8: no diagnostic or watch sampling in this branch.
                -- The gate step() observation window is too tight for extra
                -- RO/retained-endpoint round trips; pulse timing stays
                -- identical to round 6.
                local step_state, step_ptr = step_probe()
                step_probe_log(op, step_state, step_ptr)
                if step_state ~= nil and not wakeActive then
                    wakeStart = rt.now_ms()
                    wakeSignal()
                    wakeActive = true
                    wakeUntil = wakeStart + wakeHoldMs
                    pulseCount = pulseCount + 1
                    kh_log(str_format("bootstrap step marker op=%d wake #%d holdMs=%d via=%s ptr=0x%x",
                        op, pulseCount, wakeHoldMs, step_state, step_ptr or 0))
                end
                if wakeActive then
                    if step_state == nil or rt.now_ms() >= wakeUntil then
                        wakeClear()
                    end
                end
                -- Yield once per iteration even while a pulse is active so the
                -- loop does not busy-poll the output and control-bucket reads.
                rt.wait_ms(1)
            else
                if wakeActive then wakeClear() end
                -- Round 11: HEN registers "mig:usr" right after StartProcess
                -- (op=8) and the bootstrap unregisters it at the end of
                -- Connect (op=9).  Round 10 still did a slow watch sample at
                -- op=6, so the loop never looked at the args field while op
                -- was 7..15 (tries=0).  The loop now never blocks on a slow
                -- sample for op 5..9 and spins the cheap TIPC lookup from
                -- op=5 on, so a control session is grabbed the moment HEN
                -- registers the port; any op change ends the spin at once.
                if not terminal and op >= 5 and op <= 9 and henCtl.handle == 0 then
                    for _ = 1, 16 do
                        local okc, got = pcall(hen_ctl_acquire, op)
                        if okc and got then break end
                        if P.u32(rt.rd(args_addr + 408, 8), 0) ~= op then break end
                    end
                end
                if (opChanged or terminal) and diag.enabled then
                    -- Round 9: the full RO sample takes seconds.  Round 8 ran
                    -- it at op=7 and the whole 8..15 startup block passed
                    -- while it was reading, so 12..15 were never seen and the
                    -- monitor spun to its 180 s deadline.  Intermediate ops
                    -- only log the cheap local args; full sample at terminal.
                    if terminal and (diag.leaveN or 0) < 4 then
                        diag.leaveN = (diag.leaveN or 0) + 1
                        local t_dg0 = rt.now_ms()
                        pcall(diag_full, "term_op" .. tostring(op), true)
                        t2c("bs.diag_terminal_sample", "ms=" .. tostring(rt.now_ms() - t_dg0))
                    elseif opChanged and op ~= 0 then
                        pcall(diag_args, "op" .. tostring(op))
                    end
                end
                -- Round 8 watch: op 5..9 = post-restore phase (5/6 failure
                -- or restore, 7 join waiting for the PM launch worker, 8 start
                -- process, 9 connect services).
                -- Round 10/11: no slow watch samples inside the monitor loop.
                -- Round 10's sample at op=6 hid op 7..15 (tries=0); round 9's
                -- at op=7 did the same.  The watch start log and the 5..9
                -- deadline watchdog stay; the failure path still samples.
                if op >= 5 and op <= 9 then
                    if watchStart == nil then
                        watchStart = now
                        watch.sig = {}
                        kh_log(str_format("KH: watch start op=%d res=0x%x limitMs=%d (round 11: no slow samples)",
                            op, res, watchLimitMs))
                    end
                    if now - opSince >= watchLimitMs then
                        watchTimedOut = true
                        kh_log(str_format("KH: watch deadline op=%d res=0x%x elapsed=%dms samples=%d",
                            op, res, now - opSince, watch.samples))
                        break
                    end
                else
                    watchStart = nil
                end
                if terminal then break end
                rt.wait_ms(1)
            end
        end
        if wakeActive then wakeClear() end
        do
            local parts = {}
            for _, o in ipairs(opOrder) do
                parts[#parts + 1] = str_format("%d@%d", o, opFirstSeen[o] - t_mon0)
            end
            t2c("bs.monitor", "loopMs=" .. tostring(rt.now_ms() - t_mon0) .. " ops=" .. table.concat(parts, ","))
        end
        kh_log(str_format("bootstrap wake pulses=%d watchSamples=%d watchTimedOut=%s",
            pulseCount, watch.samples, tostring(watchTimedOut)))
        -- Non-blocking thread-exit confirmation via KThread handle (SVC_WAIT_SYNC).
        -- Never call pthread_join on the Lua main thread (round 7 hung there):
        -- once svcWaitSynchronization reports the KThread signaled, bootstrapMain
        -- has already returned and can no longer touch handles/memory.
        do
            local settle_deadline = rt.now_ms() + 2000
            while rt.now_ms() < settle_deadline do
                if bootstrap_thread_exited() then
                    ctx.bootstrapThreadLive = false
                    break
                end
                rt.wait_ms(10)
            end
            if ctx.bootstrapThreadLive and bootstrap_thread_exited() then
                ctx.bootstrapThreadLive = false
            end
            kh_log(str_format("bootstrap threadLive=%s", tostring(ctx.bootstrapThreadLive == true)))
        end
        t2c("bs.settle500")

        local out24 = rt.rd(args_addr + 408, 24)
        local rec = {
            operation            = P.u32(out24, 0),
            result               = P.u32(out24, 4),
            pid                  = P.u64(out24, 8),
            gateRestoreResult    = P.u32(out24, 16),
            channelRestoreResult = P.u32(out24, 20),
        }
        kh_log(str_format("bootstrap record: op=%d result=0x%x pid=%d gateRestore=0x%x chanRestore=0x%x",
            rec.operation, rec.result, rec.pid, rec.gateRestoreResult, rec.channelRestoreResult))
        t2c("bs.record")
        -- Round 9: one quick HEN status sample if a control session was
        -- acquired during op 8/9 (read-only; the record above is already out).
        if henCtl.handle ~= 0 then
            pcall(hen_status_probe, "boot", 0)
        else
            kh_log(str_format("KH: hen-status[boot] no control session (tries=%d lastRc=0x%x)",
                henCtl.tries, henCtl.lastRc))
        end
        t2c("bs.hen_probe_boot")
        -- Round-6 post-run diagnostics. Read-only; closes the diag session
        -- before the assert below so failures still release the handle.
        local bootOk = rec.operation == 10 and rec.result == 0 and
            (rec.gateRestoreResult == 0 or rec.gateRestoreResult == 0xea01) and
            rec.channelRestoreResult == 0
        local function diag_fallback_postfail()
            pcall(function()
                kh_log("KH: diag fallback read_fs start")
                ep.pointer = 0
                local sb = read_fs(lrow.address, 0x88)
                kh_log(str_format("KH: diag fb session parent=0x%x wait=0x%x tag=0x%x state=%d recvres=%d recv=0x%x req=0x%x cap=0x%x domain=0x%x meta=0x%x",
                    P.u64(sb, 0x28), P.u32(sb, 0x30), P.u64(sb, 0x38), P.u32(sb, 0x40), P.u32(sb, 0x44),
                    P.u32(sb, 0x48), P.u64(sb, 0x60), P.u64(sb, 0x68), P.u64(sb, 0x70), P.u64(sb, 0x78)))
                local rb = read_fs(lrow.request, 0x100)
                local o = nil
                for pos = 0, 0x100 - 4, 4 do
                    if P.u32(rb, pos) == P.SFCI_MAGIC then o = pos; break end
                end
                if o and o >= 16 and o + 32 <= 0x100 then
                    local dh = o - 16
                    kh_log(str_format("KH: diag fb request w0=0x%x w1=0x%x o=0x%x dtype=%d dsize=%d dobj=%d cmd=%d attrs=%d storage=%d prog_le=%s raw=%s",
                        P.u32(rb, 0), P.u32(rb, 4), o, str_byte(rb, dh + 1), P.u16(rb, dh + 2),
                        P.u32(rb, dh + 4), P.u32(rb, o + 8), str_byte(rb, o + 17), str_byte(rb, o + 18),
                        P.hex(str_sub(rb, o + 25, o + 32)), P.hex(str_sub(rb, dh + 1, dh + 48))))
                else
                    kh_log(str_format("KH: diag fb request w0=0x%x w1=0x%x noSFCI raw=%s",
                        P.u32(rb, 0), P.u32(rb, 4), P.hex(str_sub(rb, 1, 64))))
                end
                local d = rt.rd(args_addr + 200, 32)
                kh_log(str_format("KH: diag fb args donor_entry=0x%x donor_object=0x%x donor_meta=0x%x donor_vptr=0x%x",
                    P.u64(d, 0), P.u64(d, 8), P.u64(d, 16), P.u64(d, 24)))
                local tb = read_fs(ctx.layout.table, 0x4000)
                local rows, n = {}, 0
                for off = 0, 0x4000 - 0x30, 0x30 do
                    local owner = P.u64(tb, off + 0x18)
                    local obj   = P.u64(tb, off + 0x20)
                    local meta  = P.u64(tb, off + 0x28)
                    if (owner ~= 0 or obj ~= 0 or meta ~= 0) then
                        n = n + 1
                        if #rows < 32 then
                            rows[#rows + 1] = str_format("id=%d owner=0x%x obj=0x%x meta=0x%x",
                                (off / 0x30) + 1, owner, obj, meta)
                        end
                    end
                end
                kh_log(str_format("KH: diag fb table rows=%d %s", n, table.concat(rows, " | ")))
                local dom = ctx.loaderRoot.domain
                local head = dom + 0x20
                local nextp = P.u64(read_fs(head, 8), 0)
                local seen, cnt, douts = {}, 0, {}
                while nextp ~= head and nextp ~= 0 and cnt < 128 and not seen[nextp] do
                    seen[nextp] = true
                    local eb = read_fs(nextp, 0x30)
                    cnt = cnt + 1
                    local obj = P.u64(eb, 0x20)
                    local okv, vb = pcall(read_fs, obj, 8)
                    local vptr = 0
                    if okv and vb then vptr = P.u64(vb, 0) end
                    if #douts < 32 then
                        douts[#douts + 1] = str_format("#%d at=0x%x owner=0x%x obj=0x%x meta=0x%x vptr=0x%x ok=%s",
                            cnt, nextp, P.u64(eb, 0x18), obj, P.u64(eb, 0x28), vptr, tostring(okv))
                    end
                    nextp = P.u64(eb, 0)
                end
                kh_log(str_format("KH: diag fb dom count=%d %s", cnt, table.concat(douts, " | ")))
            end)
        end
        -- Phase 1 (faster): on failure, enable the RO diagnostics late so the
        -- post-run report below still has a full sample; on success only an
        -- explicit _G.S2_KH_DIAG=true keeps them enabled.
        if not bootOk and not diag.enabled and _G.S2_KH_DIAG ~= false then
            -- 1.7.8 freeze: skip slow RO/heap diagnostics while the bootstrap
            -- thread may still be touching FS/RO state.
            if ctx.bootstrapThreadLive ~= true then
                if diag_ensure() then
                    pcall(diag_full, "post", true)
                end
            end
        end
        if diag.enabled then
            pcall(function()
                diag_log("KH: diag summary op=%d result=0x%x gateRestore=0x%x chanRestore=0x%x reads=%d errors=%d bootOk=%s",
                    rec.operation, rec.result, rec.gateRestoreResult, rec.channelRestoreResult,
                    diag.reads, diag.errors, tostring(bootOk))
                if not bootOk then
                    if diag_force then pcall(diag_full, "post", true) end
                    local d = rt.rd(args_addr + 200, 32)
                    local r1, rc1 = diag_ro_read(P.u64(d, 0) + 0x20, 8)
                    diag_log("KH: diag probe donor_entry+0x20 rc=0x%x val=0x%x",
                        rc1 or 0, r1 and P.u64(r1, 0) or 0)
                    local r2, rc2 = diag_ro_read(P.u64(d, 8), 8)
                    diag_log("KH: diag probe donor_object+0x00 rc=0x%x val=0x%x",
                        rc2 or 0, r2 and P.u64(r2, 0) or 0)
                end
            end)
            pcall(rt.close_handle, diag.ro)
            diag.ro = 0
            diag.enabled = false
        end
        if not bootOk and diag.okReads == 0 and ctx.bootstrapThreadLive ~= true then
            diag_fallback_postfail()
        end
        t2c("bs.diag_term")
        -- Round 8: one last read-only snapshot after the loop on failure (the
        -- pm:dmnt query is only issued here because the bootstrap main thread
        -- has returned or is blocked in join; the monitor session is idle).
        if not bootOk then
            pcall(watch_sample, "final", watchStart and (rt.now_ms() - watchStart) or 0, rec.operation)
            kh_log("KH: watch final pm:dmnt HEN " .. watch_pm_query())
        end
        assert(rec.operation == 10 and rec.result == 0 and
            (rec.gateRestoreResult == 0 or rec.gateRestoreResult == 0xea01) and rec.channelRestoreResult == 0,
            str_format("KH: bootstrap failed op=%d rc=0x%x", rec.operation, rec.result))
        ctx.henStartup = rec
        _G.__KH.stages.complete = true
        t2c("bs.done")
    end

    if _G.S2_KH_GATE_SMOKE == true then
        local smoke = {}
        local smoke_gate = nil
        local ok_smoke, err_smoke = pcall(function()
            arm_endpoint()
            derive_layout_and_loader()
            open_sd_card()
            open_notifier()
            copy_loader_and_open_codefs()
            require("s2_rt").bind_kh_api_workers(P, M, env)
            bind_sessions_and_gate_event()

            local loader_dom = ctx.loaderRoot.domain
            local lrow = nil
            for _, row in ipairs(ctx.bound.rows) do
                if row.domain == loader_dom then lrow = row; break end
            end
            assert(lrow, "KH: Loader bound row missing for gate smoke")
            local srv_exp = export_handle(lrow.receive, "gate-smoke-readiness")
            smoke_gate = new_gate(lrow, srv_exp.handle, ctx.gateEvent)
            smoke_gate.park_session()
            smoke.parkSettled = smoke_gate.parkSettled
            smoke.parkSettleRounds = smoke_gate.parkSettleRounds
            smoke_gate.restore()
            smoke.restoreSnapshotRetired = smoke_gate.restoreSnapshotRetired
            smoke.restoreWaitRestored = smoke_gate.restoreWaitRestored
            smoke.wakeCount = smoke_gate.wakeCount
            smoke.rows = #ctx.bound.rows
            smoke.workerHandleFree = ctx.apiWorkerHandleFree
            smoke.rowAddress = lrow.address
            smoke.wait = lrow.wait
            smoke.park = smoke_gate.park
        end)
        if not ok_smoke and smoke_gate then pcall(smoke_gate.restore) end
        for index = #ctx.handles, 1, -1 do
            pcall(rt.close_handle, ctx.handles[index].handle)
        end
        _G.__KH_TRACKED = nil
        if _G.__KH then _G.__KH.sd = nil end
        if not ok_smoke then error(err_smoke) end
        kh_log(string.format(
            "gate smoke rows=%d handleFree=%s parkSettled=%s parkRounds=%d wake=%d restoreRetired=%s",
            smoke.rows, tostring(smoke.workerHandleFree), tostring(smoke.parkSettled),
            smoke.parkSettleRounds or -1, smoke.wakeCount or 0,
            tostring(smoke.restoreSnapshotRetired)))
        return smoke
    end

    if _G.S2_KH_ALLOW_CHAIN ~= true then
        error("KH: Stage C remains fail-closed until live probes verify the Nora 2 domain/session layout and the bootstrap pthreadCreate/pthreadJoin callbacks")
    end

    -- Execute Stage C pipeline with Stage D post-HEN alias retirement in `finally`
    local ok_chain, err_chain = pcall(function()
        -- Skip the 5-file SD evidence snapshot on the happy path unless asked:
        -- it only diagnosed round-8/9 leftovers and cost several SD opens.
        if _G.S2_KH_SD_EVIDENCE == true then
            sd_evidence_snapshot()
        end
        t2c("sd_evidence")
        -- 1.7.8: commit save write-through up front so pure SD media errors can
        -- still retire cleanly later without forcing a dirty-save reboot.
        if _G.S2_KH_PRECOMMIT_SAVE == true then
            pcall(function()
                local smh = open_save_filesystem()
                if smh and smh ~= 0 then
                    local cr, tx = fs.ipc_commit(smh)
                    rt.close_handle(smh)
                    kh_log(str_format("PRE-SD save write-through committed tx=0x%x rc=0x%x", tx or 0, cr or 0))
                end
            end)
            t2c("precommit_save")
        end
        verify_and_relocate_sd()
        t2c("sd_manifest")
        arm_endpoint()
        t2c("arm_endpoint")
        derive_layout_and_loader()
        t2c("derive_layout")
        open_notifier()
        t2c("notifier")
        open_pm_sessions()
        t2c("pm_sessions")
        copy_loader_and_open_codefs()
        t2c("loader_copy")
        prepare_workers_and_donor()
        t2c("workers_donor")
        bind_sessions_and_gate_event()
        t2c("bind_sessions")
        launch_and_activate_ro()
        run_bootstrap_nro()
        t2c("bootstrap_nro")
        -- Round 9: sample HEN until LayeredFS reaches a terminal phase (or
        -- 20 s pass) so the Stage D retire does not invalidate the save cache
        -- while HEN still stages through the retained channel.
        -- v1.3.3-opt P2 fix: the probe returns (line, lfPhase); only a
        -- confirmed terminal phase (lfPhase >= 10) allows the 500 ms floor.
        -- pcall success alone (20 s timeout, status(FAIL), or lfPhase nil)
        -- keeps the full 2 s wait from v1.3.2.
        local probe_ok, probe_line, probe_lf = false, nil, nil
        if ctx.henProbe then probe_ok, probe_line, probe_lf = pcall(ctx.henProbe, "settle", 20000) end
        t2c("hen_settle")
        -- Wait for OunceHEN's GameArm::openPackage initial retained-alias read before retiring.
        -- v1.3.3-opt: when the settle probe confirmed a terminal LayeredFS
        -- phase (lfPhase >= 10), a 500 ms floor suffices; without probe
        -- confirmation keep the full 2 s.  The 0xea01 path keeps its 8 s
        -- (semantics unknown, safety first).
        local retire_wait_ms
        if ctx.henStartup and ctx.henStartup.gateRestoreResult == 0xea01 then
            retire_wait_ms = 8000
        elseif probe_ok and probe_lf and probe_lf >= 10 then
            retire_wait_ms = 500
        else
            retire_wait_ms = 2000
        end
        kh_log(str_format("=== HEN IS RUNNING === waiting %dms before retiring cache alias (settle lfPhase=%s)...",
            retire_wait_ms, tostring(probe_lf)))
        rt.wait_ms(retire_wait_ms)
        t2c("retire_wait")
    end)

    -- 1.7.8 live-thread freeze: if the bootstrap pthread never confirmed exit
    -- (or Stage C failed while it might still be running), do NOT invalidate /
    -- overwrite the cache or close donor/session handles underneath it.
    local thread_live = (ctx.bootstrapThreadLive == true)
    if thread_live then
        kh_log("FREEZE: bootstrap pthread still live (or unconfirmed); skipping retire/invalidate and handle teardown")
        kh_log("STATE IS UNSAFE - bootstrap still running; don't close game manually. Hold Power 15s, cold boot.")
        error(err_chain or "KH: bootstrap thread still live after monitor exit")
    end

    -- Stage D cleanup:
    -- Legacy mode (S2_KH_CLEAN_RETIRE ~= true): preserve historical invalidate +
    -- 16x0x42 write + save commit verbatim.
    -- Clean-retire mode (S2_KH_CLEAN_RETIRE == true, default for auto-close):
    --   - On success (henStartup present): park endpoint pointer back at the
    --     canonical array, verify owner count == 0, commit save write-through,
    --     and leave HEN's live handles and endpoint alone (Civ-Autoloader 1.7.8:
    --     "Success leaves the candidate entry clean and committed").
    --   - On failure: close handles only after thread-live check, park pointer
    --     if possible (no blind 0x42 write when pointer is unknown), then report.
    local clean_retire_ok = false
    pcall(function()
        if ctx.candidateHandle and ctx.candidateHandle ~= 0 then
            local ep_obj = (ctx.ep and ctx.ep.dataEntryOffset) and ctx.ep or nil
            if _G.S2_KH_CLEAN_RETIRE == true then
                local ok_cr, err_cr = pcall(function()
                    if ep_obj and ep_obj.armed and set_retained_pointer_fn then
                        set_retained_pointer_fn(ep.array)
                    end
                    local smh = open_save_filesystem and open_save_filesystem() or 0
                    if smh ~= 0 then
                        local cr, tx = fs.ipc_commit(smh)
                        rt.close_handle(smh)
                        kh_log(str_format("RETIRE (clean): endpoint parked at canonical array tx=0x%x rc=0x%x", tx or 0, cr or 0))
                    else
                        kh_log("RETIRE (clean): endpoint parked at canonical array (save fs unavailable for commit)")
                    end
                end)
                if ok_cr then
                    clean_retire_ok = true
                else
                    kh_log("RETIRE (clean) failed: " .. tostring(err_cr))
                end
            else
                fs.ipc_storage_invalidate(ctx.candidateHandle, 0, 0x8000)
                local rbuf = arena_alloc(0x1000)
                rt.wr(rbuf, str_rep(str_char(0x42), 16))
                fs.ipc_storage_write(ctx.candidateHandle, 0, rbuf, 16)
                local smh = 0
                if open_save_filesystem then
                    local ok_h, h = pcall(open_save_filesystem)
                    if ok_h then smh = h end
                else
                    local sm = fs.open_mount("save")
                    if sm and sm.handle ~= 0 then smh = sm.handle end
                end
                if smh ~= 0 then
                    local cr, tx = fs.ipc_commit(smh)
                    rt.close_handle(smh)
                    kh_log(str_format("RETIRE: cache invalidated + alias neutralised tx=0x%x rc=0x%x", tx or 0, cr or 0))
                end
            end
        end
    end)

    -- Round 9: one status sample after the retire (single sample, no wait).
    if ctx.henProbe and _G.S2_KH_POST_RETIRE_PROBE == true then
        pcall(ctx.henProbe, "post-retire", 0)
    end

    if not ctx.henStartup then
        for i = #ctx.handles, 1, -1 do
            pcall(rt.close_handle, ctx.handles[i].handle)
        end
        _G.__KH_TRACKED = nil
        if _G.__KH then _G.__KH.sd = nil end
    end

    if not ok_chain then error(err_chain) end
    -- Auto-close is controlled directly by S2_KH_CLEAN_EXIT (on) and
    -- S2_KH_NO_CLOSE (off). Synchronous M.run (/eval) keeps the process alive
    -- by temporarily setting S2_KH_NO_CLOSE unless S2_KH_EVAL_CLOSE == true.
    local want_exit = (_G.S2_KH_CLEAN_EXIT == true) and (_G.S2_KH_NO_CLOSE ~= true)
    -- Only the press-A frame runner closes the game automatically by default;
    -- synchronous /eval M.run keeps the process alive so boot_watch.py can
    if want_exit and ctx.apiWorkerHandleFree == true then
        want_exit = false
        kh_log("CLEAN EXIT skipped: handle-free (in-process fake worker handles) mode; close Nora 2 manually")
    end
    if want_exit and _G.S2_KH_CLEAN_RETIRE == true and not clean_retire_ok then
        want_exit = false
        kh_log("CLEAN EXIT skipped: clean endpoint/save settle not confirmed; close Nora 2 manually")
    end
    if want_exit and ctx.bootstrapThreadLive ~= false then
        want_exit = false
        kh_log("CLEAN EXIT skipped: bootstrap thread exit not confirmed")
    end

    -- Emit the canonical READY line and flush SD log BEFORE requesting Exit,
    -- so even if AM terminates us immediately there is a complete record.
    if want_exit then
        kh_log("=== READY! Auto-closing Nora 2 -> HOME; hold R on a game to launch kaiHEN ===")
    else
        kh_log("=== READY! Close Nora 2 and hold R while launching a game ===")
    end
    if ctx.henStartup then ctx.henStartup.autoCloseRequested = want_exit end

    if want_exit then
        rt.wait_ms(100) -- let the final log line flush
        -- Best-effort UnmapNro (ldr:ro cmd 1) now that the bootstrap pthread has
        -- confirmed exit (mirrors Civ-Autoloader unloadBootstrap before exit).
        if ctx.ro and ctx.ro.handle and ctx.mappedBase and ctx.bootstrapThreadLive == false then
            pcall(function()
                local u_pkt = P.u64s(0) .. P.u64s(ctx.mappedBase)
                fs.send_packet(ctx.ro.handle, P.packet(1, u_pkt, {pid = true}), slots.pkt)
            end)
        end
        local ok_ex, ex_res = M.request_clean_exit(rt, kh_log)
        if ctx.henStartup then ctx.henStartup.autoCloseRequested = false end
        if not ok_ex then
            kh_log("CLEAN EXIT not completed (" .. tostring(ex_res) .. "); close Nora 2 manually and hold R")
        end
    end
    return ctx.henStartup
end

return R
