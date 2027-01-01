-- s2_det.lua — Phase 2.2 deterministic wave helpers: pin mini wave + class-2 burst pages
-- Target: Switch 2 (Ounce) — Nora 2 Demo (Artemis Lua 5.1 VM)
-- Port of CivSwitchFS 1.7.0:
--   src/core/helpers/class-page.mjs (openClassPageBurst / releaseClassPageBurst(s) /
--     alignClassPageBursts: cmd 400 x 128 objects charge one 0x1000 class-2 page)
--   src/core/steps/alias.mjs        (installDirectPin: 3-worker pin wave, pinStateKey,
--     PIN_FROZEN_WAVE_REPEATS)
--   src/core/config.mjs             (learnPinCost: two identical readings, then locked)
-- Every path here is gated by _G.S2_DET_WAVE == true (config.DET_WAVE) at the
-- s2_wave / s2_scan call sites; with the switch off the v1.1.0 engine is unchanged.

local P = require("s2_prim")

local math_floor = math.floor
local math_abs   = math.abs
local str_format = string.format
local tbl_concat = table.concat

local D = {}

-- Reference constants (CivSwitchFS 1.7.0 class-page.mjs / config.mjs)
D.CLASS_PAGE_OBJECTS      = 128
D.CLASS_PAGE_BYTES        = 0x1000
D.CLASS_PAGE_COMMAND      = 400
D.MAX_PIN_WAVES           = 5
D.PIN_FROZEN_WAVE_REPEATS = 2
D.MAX_PLAUSIBLE_PIN_BYTES = 0x100000

function D.attach(M)
    -- ------------------------------------------------------------------
    -- Pure helpers (offline-testable, mirror the reference functions)
    -- ------------------------------------------------------------------
    function M.learn_pin_cost(config, measured)
        local prior = config.PINNING_ALLOCATION_BYTES
        if prior == nil then prior = config.PIN_COST_PRIOR or 7440 end
        local max_plausible = config.MAX_PLAUSIBLE_PIN_BYTES or D.MAX_PLAUSIBLE_PIN_BYTES
        local plausible = type(measured) == "number" and measured == math_floor(measured)
            and measured > 0 and measured <= max_plausible
        local result = {ok = (measured == prior), learned = false, pending = false,
            measured = measured, prior = prior, reference = prior}
        if result.ok or not plausible or config.PINNING_COST_LOCKED == true then
            return result
        end
        if config.PINNING_COST_CANDIDATE == measured then
            config.PINNING_ALLOCATION_BYTES = measured
            config.PINNING_COST_LOCKED = true
            result.ok = true
            result.learned = true
            result.reference = measured
            return result
        end
        config.PINNING_COST_CANDIDATE = measured
        result.pending = true
        return result
    end

    -- Facts of one pin wave -> pinFirstWaveQualified verdict (reference:
    -- pinShapeOk && pinWindowOk && pinCostOk && restored).
    function M.evaluate_pin_wave(config, facts)
        local cost = M.learn_pin_cost(config, facts.measured_bytes)
        local expected = config.PINNING_ALLOCATION_BYTES
        local restored = false
        if facts.after6 and facts.before6 and type(expected) == "number" then
            local diff = math_abs(facts.after6 + expected - facts.before6)
            restored = (diff <= (config.HEAP_JITTER_BYTES or 192))
        end
        local qualified = (facts.pin_shape_ok == true) and (facts.pin_window_ok == true)
            and (cost.ok == true) and restored
        return {
            pinCostOk = cost.ok, pinCost = cost, expectedBytes = expected,
            restored = restored, qualified = qualified,
        }
    end

    -- Identity of the heap state a wave saw (reference pinStateKey).
    function M.pin_state_key(counter_vector)
        if not counter_vector then return "" end
        local snapshots = {counter_vector.before, counter_vector.held,
            counter_vector.pre, counter_vector.after}
        local parts = {}
        for i = 1, 4 do
            local s = snapshots[i]
            if type(s) == "table" then
                local t = {}
                for k = 1, #s do t[k] = str_format("%d", s[k]) end
                parts[i] = tbl_concat(t, ",")
            else
                parts[i] = "-"
            end
        end
        return tbl_concat(parts, "|")
    end

    function M.pin_frozen_step(qualified, current_key, previous_key, frozen)
        if qualified == true then return 0 end
        if current_key == previous_key then return (frozen or 0) + 1 end
        return 0
    end

    -- Keep exactly `target` bursts held: releases first, then opens. A failed
    -- release keeps the burst in the list (the page is still charged).
    function M.align_class_page_bursts(spec)
        local list = {}
        local held = spec.held or {}
        for i = 1, #held do list[i] = held[i] end
        local want = math_floor(tonumber(spec.target) or 0)
        if want < 0 then want = 0 end
        local opened, released = 0, 0
        while #list > want do
            local burst = list[#list]
            local outcome = spec.release(burst)
            if outcome and outcome.ok == false then
                return {ok = false, error = "release:" .. tostring(outcome.error or "failed"),
                    held = list, opened = opened, released = released}
            end
            list[#list] = nil
            released = released + 1
        end
        while #list < want do
            local burst = spec.open(#list)
            if not (burst and burst.ok == true) then
                return {ok = false, error = "open:" .. tostring(burst and burst.error or "failed"),
                    held = list, opened = opened, released = released}
            end
            list[#list + 1] = burst
            opened = opened + 1
        end
        return {ok = true, error = nil, held = list, opened = opened, released = released}
    end

    -- ------------------------------------------------------------------
    -- Class-2 burst pages (cmd 400 x 128 = one 0x1000 page)
    -- ------------------------------------------------------------------
    local function release_burst_objects(rt, fs, session_handle, root_obj, root_copy, pkt_buf)
        fs.close_domain_object_now(session_handle, root_obj, pkt_buf)
        if root_copy and root_copy ~= 0 then rt.close_handle(root_copy) end
        if session_handle and session_handle ~= 0 then rt.close_handle(session_handle) end
    end

    function M.open_class_page_burst(rt, fs, root_session, pkt_buf, label, count)
        label = label or "class-page"
        count = count or D.CLASS_PAGE_OBJECTS
        local dom = fs.open_domain_session()
        if not dom then return {ok = false, error = "open-fsp-srv"} end
        local session_handle = dom.handle
        local root_obj = dom.rootObj
        local root_copy = fs.clone_object(session_handle, root_obj)
        if root_copy == 0 then
            rt.close_handle(session_handle)
            return {ok = false, error = "copy-root"}
        end
        local before = fs.read_allocation_counters(root_session, pkt_buf)
        if not before then
            rt.close_handle(root_copy)
            rt.close_handle(session_handle)
            return {ok = false, error = "counters-unavailable-before"}
        end
        local objects, failures = {}, {}
        local cmd_pkt = P.domain_packet(root_obj, D.CLASS_PAGE_COMMAND, "")
        for index = 0, count - 1 do
            local rep = fs.send_packet(session_handle, cmd_pkt, pkt_buf, {domain = true, data_size = 0})
            local tx = rep.transport or 0
            if tx ~= 0 then
                if #failures < 4 then
                    failures[#failures + 1] = str_format("#%d:transport=0x%x", index, tx)
                end
            else
                local rc = rep.result or 0
                local obj_count = rep.obj_count or 0
                local obj_id = (rep.objects and rep.objects[1]) or 0
                if rc ~= 0 or obj_count < 1 or obj_id == 0 then
                    if #failures < 4 then
                        failures[#failures + 1] = str_format("#%d:result=0x%x objects=%d id=0x%x",
                            index, rc, obj_count, obj_id)
                    end
                else
                    objects[#objects + 1] = obj_id
                end
            end
        end
        local after = fs.read_allocation_counters(root_session, pkt_buf)
        local charged = nil
        if before and after then charged = before[6] - after[6] end
        if #objects ~= count then
            release_burst_objects(rt, fs, session_handle, root_obj, root_copy, pkt_buf)
            local suffix = (#failures > 0) and (" " .. tbl_concat(failures, ",")) or ""
            return {ok = false, error = str_format("burst-short:%d/%d", #objects, count) .. suffix}
        end
        if type(charged) ~= "number" or charged ~= math_floor(charged)
                or charged < D.CLASS_PAGE_BYTES then
            local measured = (charged == nil) and "unavailable"
                or ((charged >= 0) and str_format("0x%x", charged) or tostring(charged))
            release_burst_objects(rt, fs, session_handle, root_obj, root_copy, pkt_buf)
            return {ok = false,
                error = str_format("burst-charge:%s-expected-0x%x", measured, D.CLASS_PAGE_BYTES)}
        end
        return {ok = true, error = nil, label = label, session = session_handle,
            rootObj = root_obj, rootCopy = root_copy, objects = objects,
            charged = charged, failures = failures}
    end

    -- One owner close releases the 128 objects; the session close is unconditional.
    function M.release_class_page_burst(rt, fs, burst, pkt_buf)
        if not burst or burst.ok ~= true then
            return {ok = true, error = nil, transport = 0}
        end
        local transport = fs.close_domain_object_now(burst.session, burst.rootObj, pkt_buf)
        if burst.rootCopy and burst.rootCopy ~= 0 then rt.close_handle(burst.rootCopy) end
        if burst.session and burst.session ~= 0 then rt.close_handle(burst.session) end
        burst.ok = false
        return {ok = true, error = nil, transport = transport or 0}
    end

    -- Last opened first (reference releaseClassPageBursts).
    function M.release_class_page_bursts(rt, fs, bursts, pkt_buf)
        local transports = {}
        local released_pages = 0
        if type(bursts) ~= "table" then
            return {released = 0, transports = transports}
        end
        for index = #bursts, 1, -1 do
            local burst = bursts[index]
            local rel = M.release_class_page_burst(rt, fs, burst, pkt_buf)
            transports[#transports + 1] = rel.transport
            if type(burst.pages) == "number" and burst.pages > 0 then
                released_pages = released_pages + burst.pages
            else
                released_pages = released_pages + 1
            end
        end
        for i = #bursts, 1, -1 do bursts[i] = nil end
        return {released = released_pages, transports = transports}
    end

    -- Align held bursts to the target page count and log the reference
    -- "CLASS PAGE:" line. Returns the align table plus charged_total and ms.
    function M.align_held_class_page_bursts(rt, fs, setup, config, held, target, label_prefix, log)
        local function logl(msg) if log then log(msg) end end
        local t0 = rt.now_ms()
        local aligned = M.align_class_page_bursts({
            held = held,
            target = target or 0,
            open = function(index)
                return M.open_class_page_burst(rt, fs, setup.handles.rootSession, setup.pktBuf,
                    (label_prefix or "copy-class-page-") .. tostring(index + 1))
            end,
            release = function(burst)
                return M.release_class_page_burst(rt, fs, burst, setup.pktBuf)
            end,
        })
        aligned.ms = rt.now_ms() - t0
        aligned.charged_total = 0
        local charges = {}
        for i = 1, #aligned.held do
            local b = aligned.held[i]
            local c = b.charged
            aligned.charged_total = aligned.charged_total + (type(c) == "number" and c or 0)
            charges[#charges + 1] = (type(c) == "number") and str_format("0x%x", c) or "?"
        end
        if aligned.ok == true then
            logl(str_format("CLASS PAGE: target=%d held=%d opened=%d released=%d charged=[%s] ms=%d",
                math_floor(tonumber(target) or 0), #aligned.held, aligned.opened, aligned.released,
                tbl_concat(charges, ","), aligned.ms))
        else
            logl(str_format("CLASS PAGE: refusing the copy phase, %s · held=%d",
                tostring(aligned.error), #aligned.held))
        end
        return aligned
    end

    -- ------------------------------------------------------------------
    -- Direct pin mini wave (roles 0 commit, 6 canary, 9 release/pin)
    -- ------------------------------------------------------------------
    function M.analyze_pin_wave(rt, fs, setup, config, wave, group, state)
        local workers = setup.waveData.workers
        local role_direct = setup.waveData.roleDirect or {}
        local w0, w6, w9 = workers[1], workers[7], workers[10]
        -- v1.3.7 candidate (_G.S2_WAVE_READ_BATCH): post-join result lookups
        -- use one cached block read per worker; same values, default unchanged.
        local read_lr = M.read_logical_result
        if _G.S2_WAVE_READ_BATCH == true and type(M.new_logical_reader) == "function" then
            read_lr = M.new_logical_reader(rt)
        end
        local pin_send_rc   = read_lr(rt, w9, setup.waveData.pinLogicalIdx)
        local clear_send_rc = read_lr(rt, w9, setup.waveData.clearLogicalIdx)
        local pre_send_rc   = read_lr(rt, w9, setup.waveData.preLogicalIdx)

        local pin_reply = (pin_send_rc == 0)
            and P.parse_response(rt.rd(setup.pinPkt, 256))
            or {result = 0xFFFFFFFF, moves = {}, copies = {}}
        local pin_shape_ok = (pin_reply.result == 0) and
            (#(pin_reply.copies or {}) == 0 and #(pin_reply.moves or {}) == 1)
        if pin_shape_ok then
            state.pinHandle = pin_reply.moves[1]
            setup.handles.pinHandle = state.pinHandle
        else
            for _, h in ipairs(pin_reply.moves or {}) do rt.close_handle(h) end
            for _, h in ipairs(pin_reply.copies or {}) do rt.close_handle(h) end
            state.pinHandle = 0
            setup.handles.pinHandle = 0
        end

        local clear_reply = (clear_send_rc == 0)
            and P.parse_response(rt.rd(setup.clearPkt, 256))
            or {result = 0xFFFFFFFF}
        local pre_reply = (pre_send_rc == 0)
            and P.parse_response(rt.rd(setup.prePkt, 256))
            or {result = 0xFFFFFFFF}
        local pre_stats = nil
        if pre_reply.result == 0 and pre_reply.data and #pre_reply.data >= 128 then
            pre_stats = {}
            for i = 0, 15 do pre_stats[i + 1] = P.u64(pre_reply.data, i * 8) end
        end
        local after_stats = fs.read_allocation_counters(setup.handles.rootSession, setup.pktBuf)
        local persistent_bytes = (after_stats and group.before)
            and (group.before[6] - after_stats[6]) or nil

        -- Send codes for the three launched roles (0 commit, 6 canary, 9 release)
        local send_codes = {}
        local transport_ok = 0
        for _, rid in ipairs({0, 6, 9}) do
            local w = workers[rid + 1]
            local sc = read_lr(rt, w, w.send_li)
            send_codes[rid] = sc
            local ok = false
            if role_direct[rid + 1] then ok = (sc ~= nil) else ok = (sc == 0) end
            if ok then transport_ok = transport_ok + 1 end
        end
        local function result_at(idx1, rid)
            if send_codes[rid] ~= 0 then return 0xFFFFFFFF, nil end
            local rep = P.parse_response(rt.rd(setup.REQ[idx1], 256))
            return rep.result, rep
        end
        local commit_res
        if role_direct[1] then
            local v = send_codes[0]
            commit_res = (v == nil) and 0xFFFFFFFF or v
        else
            commit_res = result_at(1, 0)
        end
        local canary_res, canary_type = 0xFFFFFFFF, -1
        if role_direct[7] then
            local v = send_codes[6]
            canary_res = (v == nil) and 0xFFFFFFFF or v
            if canary_res == 0 and setup.saveRolePaths and setup.saveRolePaths.canary_out then
                canary_type = rt.rd_u32(setup.saveRolePaths.canary_out)
            end
        else
            local canary_rep
            canary_res, canary_rep = result_at(7, 6)
            if canary_res == 0 and canary_rep and #canary_rep.data >= 4 then
                canary_type = P.u32(canary_rep.data, 0)
            end
        end

        -- Pin window: the canary request must be in flight around the pin open.
        local canary_start = read_lr(rt, w6, w6.send_li - 1)
        local canary_end   = read_lr(rt, w6, w6.send_li + 1)
        local pin_start    = read_lr(rt, w9, setup.waveData.pinLogicalIdx - 1)
        local pin_end      = read_lr(rt, w9, setup.waveData.pinLogicalIdx + 1)
        local pin_window_ok = (canary_start ~= nil and canary_end ~= nil and
            pin_start ~= nil and pin_end ~= nil and
            canary_start < pin_start and pin_end < canary_end)

        local ev = M.evaluate_pin_wave(config, {
            pin_shape_ok = pin_shape_ok,
            pin_window_ok = pin_window_ok,
            measured_bytes = persistent_bytes,
            before6 = group.before and group.before[6],
            after6 = after_stats and after_stats[6],
        })
        state.pinFirstWaveQualified = ev.qualified

        local release_sent = (send_codes[9] == 0)
        local pre_release_used = (group.held and pre_stats)
            and (group.held[6] - pre_stats[6]) or nil
        local counter_vector = {
            before = group.before, held = group.held, pre = pre_stats, after = after_stats,
        }
        local rejections = {}
        if not pin_shape_ok then rejections[#rejections + 1] = "pin-shape" end
        if not pin_window_ok then rejections[#rejections + 1] = "pin-window" end
        if not ev.pinCostOk then
            rejections[#rejections + 1] = "pin-cost" .. (ev.pinCost.pending and "(pending)" or "")
        end
        if not ev.restored then rejections[#rejections + 1] = "heap-restore" end
        if clear_reply.result ~= 0 then rejections[#rejections + 1] = "clear" end
        if pre_reply.result ~= 0 then rejections[#rejections + 1] = "pre" end
        if commit_res ~= 0 then rejections[#rejections + 1] = "commit" end
        if canary_res ~= 0 or canary_type ~= 1 then rejections[#rejections + 1] = "canary" end

        return {
            pinHandle = state.pinHandle,
            pinFirstWaveQualified = ev.qualified,
            pinShapeOk = pin_shape_ok,
            pinWindowOk = pin_window_ok,
            pinCostOk = ev.pinCostOk,
            pinCost = ev.pinCost,
            expectedBytes = ev.expectedBytes,
            restored = ev.restored,
            persistentBytes = persistent_bytes,
            commitResult = commit_res,
            canaryResult = canary_res,
            canaryType = canary_type,
            clearResult = clear_reply.result,
            preResult = pre_reply.result,
            preReleaseUsed = pre_release_used,
            releaseWasSent = release_sent,
            transportOk = transport_ok,
            canaryStart = canary_start, canaryEnd = canary_end,
            pinStart = pin_start, pinEnd = pin_end,
            counterVector = counter_vector,
            rejections = rejections,
        }
    end

    -- Install the pin before candidate storage exists (reference installDirectPin,
    -- production settings: 3-worker mini wave, no warmup, frozen-state repeat guard).
    function M.run_pin_mini_phase(rt, fs, setup, config, state, dirty_write_buf, dirty_write_pkt, log, should_stop)
        local function logl(msg) if log then log(msg) end end
        local t_phase0 = rt.now_ms()
        local role_ids = config.PIN_WORKER_ROLES or {0, 6, 9}
        local roles = {}
        for i = 1, #role_ids do roles[i] = role_ids[i] + 1 end
        local expected = #roles
        local max_waves = config.MAX_PIN_WAVES or D.MAX_PIN_WAVES
        local frozen_limit = config.PIN_FROZEN_WAVE_REPEATS or D.PIN_FROZEN_WAVE_REPEATS
        local pin_waves, waves_joined, waves_started = 0, 0, 0
        local previous_key = ""
        local frozen = 0
        local failure = nil
        local diagnostics = nil
        local state_after = nil
        local pin_qualified = false

        while pin_waves < max_waves and not pin_qualified do
            if should_stop and should_stop() then failure = "stopped-by-user"; break end
            local wave_no = pin_waves + 1
            local t0 = rt.now_ms()
            if not fs.write_dirty_data(setup.handles.savedHandle, setup.dirtyFilePath,
                    config.DIRTY_FILE_SIZE, dirty_write_buf, dirty_write_pkt) then
                failure = "dirty-write-failed"
                break
            end
            local t1 = rt.now_ms()
            M.reset_wave_state(rt, setup)
            M.configure_payload(rt, setup, config, "")
            local t2 = rt.now_ms()
            local group = fs.open_reservation_group(setup.handles.rootSession, setup.pktBuf, 59)
            if not group.ok then
                failure = "reservation-failed"
                logl(str_format("PIN wave %d/%d FAIL reservation (%s)",
                    wave_no, max_waves, tostring(group.error)))
                break
            end
            local t3 = rt.now_ms()
            rt.wr(setup.REQ[10], P.domain_close_object(group.outer))
            rt.wr_u32(setup.gates.groupSessionSlot, group.session)
            rt.wr_u32(setup.gates.triggerHandleSlot, setup.handles.triggerHandle)
            rt.wr(setup.pinPkt, setup.pinStr200)
            local wave = M.execute_wave(rt, setup, roles)
            if wave.created < expected or wave.joined < expected then
                fs.close_reservation_group(group, true, setup.pktBuf)
                state.workerStateSafe = wave.workerStateSafe
                if wave.created < expected then
                    failure = "worker-start-failed"
                else
                    state.workerStateSafe = false
                    failure = "worker-join-failed"
                end
                logl(str_format("PIN wave %d/%d FAIL workers created=%d/%d joined=%d/%d (%s)",
                    wave_no, max_waves, wave.created, expected, wave.joined, expected, failure))
                break
            end
            waves_started = waves_started + 1
            waves_joined = waves_joined + 1
            pin_waves = pin_waves + 1
            local t4 = rt.now_ms()
            local a = M.analyze_pin_wave(rt, fs, setup, config, wave, group, state)
            local t5 = rt.now_ms()
            fs.close_reservation_group(group, not a.releaseWasSent, setup.pktBuf)
            local t6 = rt.now_ms()
            diagnostics = a
            state_after = a.counterVector.after
            pin_qualified = (a.pinFirstWaveQualified == true)
            logl(str_format("PIN wave %d/%d qual=%s shape=%s win=%s cost=%s restored=%s bytes=%s exp=%s lock=%s commit=0x%x can=%d preUsed=%s rej=[%s] ms=%d(d=%d g=%d w=%d a=%d c=%d) xs=%s",
                wave_no, max_waves, tostring(pin_qualified), tostring(a.pinShapeOk),
                tostring(a.pinWindowOk), tostring(a.pinCostOk), tostring(a.restored),
                tostring(a.persistentBytes), tostring(a.expectedBytes),
                tostring(config.PINNING_COST_LOCKED == true), a.commitResult or 0xFFFFFFFF,
                a.canaryType or -1, tostring(a.preReleaseUsed), tbl_concat(a.rejections or {}, ","),
                t6 - t0, t1 - t0, t2 - t1, t3 - t2, t4 - t3, t5 - t4, t6 - t5,
                (wave.timing and str_format("c=%d s20=%d s30=%d p=%d j=%d", wave.timing.create,
                    wave.timing.settle, wave.timing.sleep30, wave.timing.poll, wave.timing.join)) or "na"))
            if pin_qualified and a.pinCost and a.pinCost.learned == true then
                _G.S2_PIN_COST_REFERENCE = config.PINNING_ALLOCATION_BYTES
            end
            if not pin_qualified and state.pinHandle ~= 0 then
                rt.close_handle(state.pinHandle)
                state.pinHandle = 0
                setup.handles.pinHandle = 0
            end
            if a.commitResult ~= 0 then
                failure = "commit-not-confirmed"
                break
            end
            local cur_key = M.pin_state_key(a.counterVector)
            frozen = M.pin_frozen_step(pin_qualified, cur_key, previous_key, frozen)
            previous_key = cur_key
            if frozen >= frozen_limit then
                failure = "pin-state-frozen"
                logl("PIN: this wave left the heap counters of the previous one unchanged, so the next wave would repeat the same state; stopping the pin phase here.")
                break
            end
        end

        local ok = pin_qualified and (failure == nil)
        local reason = failure
        if reason == nil and not ok then reason = "pin-not-qualified" end
        if not ok and state.pinHandle ~= 0 then
            rt.close_handle(state.pinHandle)
        end
        if not ok then
            state.pinHandle = 0
            setup.handles.pinHandle = 0
        end
        state.pinFirstWaveQualified = ok
        state.pinWaves = pin_waves
        local diag = diagnostics
        logl(str_format("PIN: %s waves=%d handle=0x%x measured=%s expected=%s cost_ok=%s restored=%s locked=%s failure=%s ms=%d",
            ok and "qualified" or "FAILED", pin_waves, state.pinHandle or 0,
            tostring(diag and diag.persistentBytes), tostring(config.PINNING_ALLOCATION_BYTES),
            tostring(diag and diag.pinCostOk), tostring(diag and diag.restored),
            tostring(config.PINNING_COST_LOCKED == true),
            tostring(reason or "none"),
            rt.now_ms() - t_phase0))
        return {ok = ok, pinHandle = state.pinHandle, pinFirstWaveQualified = ok,
            wavesJoined = waves_joined, wavesStarted = waves_started,
            workerStateSafe = state.workerStateSafe, pinWaves = pin_waves,
            waves = pin_waves, diagnostics = diag, stateAfter = state_after,
            failureReason = reason}
    end

    -- ------------------------------------------------------------------
    -- Phase 2.3: alias readback across cache slots
    -- (reference helpers/cache.mjs: captureReadbackBaselines / classifyReadbackSlot /
    --  buildReadbackVerdict / aliasMissOf / inspectCandidateCacheAlias)
    -- ------------------------------------------------------------------
    local READBACK_SLOT_LIMIT = 10

    function M.readback_slot_count(config, requested)
        local value = requested
        if value == nil then value = (config and config.ALIAS_READBACK_SLOTS) or 1 end
        if type(value) ~= "number" or value ~= math_floor(value) or value < 1 then
            return 1
        end
        return math.min(value, READBACK_SLOT_LIMIT)
    end

    -- Give slots 1..slots-1 a cached block before the copy and record what each must
    -- still show afterwards. Slot 0 keeps the alias control read the caller took.
    -- baselines is 0-based (baselines[0] = alias_control_hex, baselines[slot] = hex|nil).
    function M.capture_readback_baselines(rt, fs, candidate_handle, config, alias_control_hex, buf)
        local slots = M.readback_slot_count(config)
        local baselines = {}
        baselines[0] = (type(alias_control_hex) == "string" and alias_control_hex ~= "")
            and alias_control_hex or nil
        local ok, error = true, nil
        local alias_off = config and config.ALIAS_OFFSET or 0
        local control_size = config and config.CONTROL_SIZE or 0x4000
        if candidate_handle and candidate_handle ~= 0 and slots >= 2 then
            for slot = 1, slots - 1 do
                local off = alias_off + slot * control_size
                rt.memset(buf, 0xA5, 16)
                local rr = fs.ipc_storage_read(candidate_handle, off, 16, buf)
                if rr and rr.error == 0 then
                    baselines[slot] = P.hex(rt.rd(buf, 16))
                else
                    ok = false
                    error = (rr and rr.error) or -1
                    -- a failed prime leaves its slot uncompared
                end
            end
        end
        return {ok = ok, slots = slots, aliasControlHex = baselines[0], baselines = baselines,
            error = error}
    end

    function M.classify_readback_slot(slot, hex, ctx)
        if hex == ctx.primeHex then
            return (slot == 0) and "aliased" or "prime"
        end
        if slot == 0 then
            return (hex == ctx.aliasControlHex) and "original" or "unexpected"
        end
        local baselines = ctx.baselines
        local base = type(baselines) == "table" and baselines[slot] or nil
        if type(base) == "string" then
            return (hex == base) and "intact" or "moved"
        end
        return "uncompared"
    end

    function M.alias_miss_of(result)
        local state = result and result.state
        if state == "aliased" then return "hit" end
        if state == "displaced" then return "band" end
        if state == "original" then
            local slots = result.slots or {}
            for i = 1, #slots do
                local e = slots[i]
                if e.slot > 0 and (e.state == "moved" or e.state == "prime") then
                    return "band"
                end
            end
            return "total"
        end
        return "state"
    end

    -- Read the alias back through the cache descriptors (read-only).
    -- ctx = {aliasControlHex, primeHex, baselines, slots (optional override), buf}
    function M.inspect_candidate_cache_alias(rt, fs, candidate_handle, config, ctx)
        local function finish(r)
            r.miss = M.alias_miss_of(r)
            return r
        end
        local baseline = ctx.aliasControlHex
        local prime = ctx.primeHex
        if type(baseline) ~= "string" or baseline == "" or type(prime) ~= "string"
                or prime == "" or baseline == prime then
            return finish({state = "unavailable", slot = nil, detail = "distinct baseline missing",
                slots = {}})
        end
        local resolve = {
            primeHex = prime, aliasControlHex = baseline, baselines = ctx.baselines,
        }
        local slots = M.readback_slot_count(config, ctx.slots)
        local alias_off = config.ALIAS_OFFSET or 0
        local control_size = config.CONTROL_SIZE or 0x4000
        local results = {}
        local first_moved, prime_slot, alias_hex = nil, nil, nil
        for slot = 0, slots - 1 do
            local off = alias_off + slot * control_size
            rt.memset(ctx.buf, 0xA5, 16)
            local rr = fs.ipc_storage_read(candidate_handle, off, 16, ctx.buf)
            if not rr or rr.error ~= 0 then
                local err = (rr and rr.error) or -1
                if slot == 0 then
                    return finish({state = "unavailable", slot = 0, error = err,
                        detail = "candidate alias read failed", slots = results})
                end
                results[#results + 1] = {slot = slot, state = "error", hex = nil}
            else
                local hex = P.hex(rt.rd(ctx.buf, 16))
                local st = M.classify_readback_slot(slot, hex, resolve)
                results[#results + 1] = {slot = slot, state = st, hex = hex}
                if slot == 0 and st == "aliased" then alias_hex = hex end
                if st == "moved" and first_moved == nil then first_moved = slot end
                if st == "prime" and prime_slot == nil then prime_slot = slot end
            end
        end
        if alias_hex ~= nil then
            return finish({state = "aliased", slot = 0, primeSlot = prime_slot, error = 0,
                readbackHex = alias_hex, slots = results})
        end
        local function entry_at(slot)
            for i = 1, #results do
                if results[i].slot == slot then return results[i] end
            end
            return nil
        end
        local slot0 = entry_at(0)
        if first_moved ~= nil or prime_slot ~= nil then
            local slot = first_moved
            if slot == nil then slot = prime_slot end
            local landing = entry_at(slot)
            return finish({state = "displaced", slot = slot, primeSlot = prime_slot,
                error = 0, readbackHex = landing and landing.hex or nil, slots = results})
        end
        if slot0 and slot0.state == "original" then
            return finish({state = "original", slot = nil, primeSlot = nil, error = 0,
                readbackHex = slot0.hex, slots = results})
        end
        return finish({state = (slot0 and slot0.state) or "unavailable", slot = nil,
            primeSlot = nil, error = 0, readbackHex = slot0 and slot0.hex or nil,
            slots = results})
    end

    -- One-line description of a readback verdict for logs.
    function M.format_readback(r)
        if type(r) ~= "table" then return "na" end
        local parts = {}
        for i = 1, #(r.slots or {}) do
            local e = r.slots[i]
            parts[#parts + 1] = str_format("%d:%s", e.slot, tostring(e.state))
        end
        return str_format("state=%s miss=%s slot=%s primeSlot=%s [%s]",
            tostring(r.state), tostring(r.miss), tostring(r.slot), tostring(r.primeSlot),
            tbl_concat(parts, ","))
    end

    -- ------------------------------------------------------------------
    -- Phase 2.4: readback-driven shot loop (reference core.js runAttemptLoop)
    -- Gated by _G.S2_DET_WAVE == true and _G.S2_SHOT_LOOP == true; default off.
    -- ------------------------------------------------------------------
    -- Counter drop across align_held_class_page_bursts (burst pages + the burst
    -- session's own allocation), used to shift the pre-burst pending group snapshot.
    function M.burst_charge_delta(before_counters, after_counters, fallback)
        if type(before_counters) == "table" and type(after_counters) == "table"
                and type(before_counters[6]) == "number" and type(after_counters[6]) == "number" then
            local delta = before_counters[6] - after_counters[6]
            if delta < 0 then return 0 end
            return delta
        end
        local fb = tonumber(fallback) or 0
        if fb < 0 then fb = 0 end
        return fb
    end

    local function get_aim()
        local ok, mod = pcall(require, "s2_aim")
        if ok and type(mod) == "table" then return mod end
        return nil
    end

    -- Build the run-level shot loop state (nil when the gate is off). The loop
    -- owns configAttempt/replaysLeft/replayArmed/attemptLimit; the shot plan
    -- (lane ladder) lives in state.plan.
    function M.shot_loop_init(opts)
        opts = opts or {}
        if _G.S2_DET_WAVE ~= true or _G.S2_SHOT_LOOP ~= true then
            return nil
        end
        local aim = get_aim()
        if not aim or type(aim.build_shot_plan) ~= "function"
                or type(aim.decide_next_shot) ~= "function" then
            return nil
        end
        local start_rung = tonumber(aim.LADDER_START_RUNG) or 0
        local requested_rung = tonumber(_G.S2_SHOT_RUNG)
        if requested_rung ~= nil and requested_rung == math_floor(requested_rung) then
            start_rung = requested_rung
        end
        if start_rung < 0 then start_rung = 0 end
        local confirmations = tonumber(_G.S2_SHOT_CONFIRMATIONS)
        if confirmations == nil then confirmations = aim.LADDER_CONFIRM_SHORTS end
        local replay_limit = tonumber(_G.S2_HIT_REPLAY_ATTEMPTS)
        if replay_limit == nil then replay_limit = aim.HIT_REPLAY_ATTEMPTS end
        replay_limit = math_floor(replay_limit or 0)
        if replay_limit < 0 then replay_limit = 0 end
        local plan = aim.build_shot_plan({startRung = start_rung, confirmations = confirmations})
        if type(plan) ~= "table" or type(plan.shots) ~= "table" or #plan.shots == 0 then
            return nil
        end
        local max_attempts = math_floor(tonumber(opts.maxAttempts) or 1)
        if max_attempts < 1 then max_attempts = 1 end
        return {
            plan              = plan,
            aim               = aim,
            configAttempt     = 1,
            replaysLeft       = 0,
            replayArmed       = false,
            hitReplayAttempts = replay_limit,
            attemptLimit      = max_attempts,
        }
    end

    -- Per-attempt create_config options (reference configAttempt drives the
    -- per-attempt schedules: burst pages, alias bucket rotation, marker).
    function M.shot_loop_create_opts(state)
        if type(state) ~= "table" or type(state.plan) ~= "table" then return nil end
        local plan = state.plan
        local shot = plan.shots[plan.index]
        if type(shot) ~= "table" then return nil end
        return {
            config_attempt = state.configAttempt,
            shot_loop      = true,
            shot           = shot,
            shot_rung      = plan.index - 1,
            shots          = plan.shots,
        }
    end

    -- Announce the rung this attempt fires (reference formatShotRung milestone).
    function M.shot_loop_announce(state, attempt, log)
        if type(state) ~= "table" or type(state.plan) ~= "table" then return nil end
        local plan = state.plan
        local shot = plan.shots[plan.index]
        if type(shot) ~= "table" then return nil end
        local text
        if type(state.aim.format_shot_rung) == "function" then
            text = state.aim.format_shot_rung(shot, plan)
        else
            text = str_format("Safe shot %d/%d: run %d · %d guards · aim 0x%x",
                plan.index, #plan.shots, shot.runPages or 0, shot.guardCount or 0, shot.aim or 0)
        end
        local line = str_format("SHOT CONFIG: attempt=%d config=%d — %s",
            attempt or 0, state.configAttempt, text)
        if log then log(line) end
        return line
    end

    -- Map one finished attempt onto the reference result fields the shot loop
    -- reads (aliasReadbackState, copy-steps, dose/canary counters, address).
    function M.build_shot_outcome(alias_res, rel_res, prom_res, promoted_ok)
        local rb = (type(alias_res) == "table") and alias_res.shotReadback or nil
        local function num(v)
            local n = tonumber(v)
            if n == nil then return 0 end
            return n
        end
        local alias_installed = (type(alias_res) == "table") and (alias_res.aliasInstalled == true)
        local search_blind = alias_installed and (type(rel_res) ~= "table" or rel_res.ok ~= true
            or #(rel_res.pointerCandidates or {}) == 0)
        local address_attempted = type(prom_res) == "table"
        local address_qualified = address_attempted and prom_res.ok == true
            and prom_res.promotionRetained == true
        return {
            promoted             = promoted_ok == true,
            readbackState        = (type(rb) == "table") and rb.state or nil,
            readbackMiss         = (type(rb) == "table") and rb.miss or nil,
            readback             = rb,
            copyStepsCompleted   = num(alias_res and alias_res.copyStepsCompleted),
            copyStepsExpected    = num(alias_res and alias_res.copyStepsExpected),
            doseWaves            = num(alias_res and alias_res.doseWaves),
            doseFullWaves        = num(alias_res and alias_res.doseFullWaves),
            canaryFlipWaves      = num(alias_res and alias_res.canaryFlipWaves),
            canaryTypeFlipWaves  = num(alias_res and alias_res.canaryTypeFlipWaves),
            canaryReadFailWaves  = num(alias_res and alias_res.canaryReadFailWaves),
            searchBlind          = search_blind,
            addressAttempted     = address_attempted,
            addressQualified     = address_qualified,
            addressFailureReason = address_attempted and prom_res.failureReason or nil,
        }
    end

    -- The reference runAttemptLoop tail after a safe, non-promoted attempt:
    -- classify -> planNextAttemptConfig (hold / replay / advance) -> decideNextShot.
    -- Returns {continue = bool, attemptLimit = n, action = "...", reason = "..."}.
    function M.shot_loop_after_attempt(state, outcome, attempt, log)
        local function logl(msg) if log then log(msg) end end
        if type(state) ~= "table" or type(state.plan) ~= "table" then
            return {continue = true, attemptLimit = state and state.attemptLimit or 1}
        end
        outcome = outcome or {}
        if outcome.promoted == true then
            return {continue = false, attemptLimit = state.attemptLimit,
                action = "promoted", reason = "promoted"}
        end
        local aim = state.aim
        local plan = state.plan
        local readback_state = outcome.readbackState
        local verdict
        if readback_state ~= nil then
            if type(outcome.verdict) == "string" then
                verdict = outcome.verdict
            elseif type(outcome.readback) == "table" then
                verdict = aim.classify_shot_verdict(outcome.readback)
            else
                verdict = aim.classify_shot_verdict({state = readback_state, miss = outcome.readbackMiss})
            end
        else
            verdict = "unreadable"
        end
        local steps_completed = tonumber(outcome.copyStepsCompleted) or 0
        local steps_expected = tonumber(outcome.copyStepsExpected) or 0
        local copy_complete = steps_expected > 0 and steps_completed == steps_expected
        local dose_proof = (tonumber(outcome.doseFullWaves) or 0) > 0
        local hit_needs_replay = verdict == "hit" and (
            outcome.searchBlind == true or
            (outcome.addressAttempted == true and outcome.addressQualified ~= true))
        local replay_plan = aim.plan_next_attempt_config({
            configAttempt = state.configAttempt,
            replaysLeft = state.replaysLeft,
            hitNeedsReplay = hit_needs_replay,
            replayLimit = state.replayArmed and 0 or state.hitReplayAttempts,
            verdict = verdict,
            copyComplete = copy_complete,
            doseProof = dose_proof,
        })
        if replay_plan.armed then
            local reason = ""
            if outcome.addressFailureReason then
                local s = tostring(outcome.addressFailureReason)
                local out = {}
                for i = 1, #s do
                    local c = string.sub(s, i, i)
                    out[#out + 1] = (c == "-") and " " or c
                end
                reason = " (" .. tbl_concat(out) .. ")"
            end
            state.attemptLimit = state.attemptLimit + state.hitReplayAttempts
            state.replayArmed = true
            logl("Safe shot hit, but the address stage was not qualified" .. reason ..
                ": the shot proved the geometry, so the next " .. tostring(state.hitReplayAttempts) ..
                " attempts replay the same configuration instead of moving to the next one.")
        elseif replay_plan.configAttempt == state.configAttempt then
            if type(aim.explain_config_hold) == "function" then
                logl(aim.explain_config_hold({
                    configAttempt = state.configAttempt,
                    verdict = verdict,
                    copyStepsCompleted = steps_completed,
                    copyStepsExpected = steps_expected,
                    doseProof = dose_proof,
                    doseWaves = outcome.doseWaves,
                }))
            end
        end
        state.configAttempt = replay_plan.configAttempt
        state.replaysLeft = replay_plan.replaysLeft

        local canary_damage = (tonumber(outcome.canaryFlipWaves) or 0) > 0
            or (tonumber(outcome.canaryTypeFlipWaves) or 0) > 0
            or (tonumber(outcome.canaryReadFailWaves) or 0) > 0
        local shot_decision = nil
        if readback_state ~= nil then
            shot_decision = aim.decide_next_shot({
                plan = plan,
                verdict = verdict,
                canaryDamage = canary_damage,
                addressAttempted = outcome.addressAttempted == true,
                searchBlind = outcome.searchBlind == true,
            })
        end
        if shot_decision and (shot_decision.action == "abort" or shot_decision.action == "stop") then
            logl(shot_decision.message)
            return {continue = false, attemptLimit = state.attemptLimit,
                action = shot_decision.action, reason = verdict}
        end
        if shot_decision and shot_decision.action == "advance" and (attempt or 0) >= state.attemptLimit then
            logl("Safe shot read back short on the run's last attempt: the array is intact, " ..
                "but the attempt budget ends here, so no longer aim is fired.")
        elseif shot_decision and (shot_decision.action == "advance" or shot_decision.action == "hold") then
            logl(shot_decision.message)
        end
        if readback_state == "displaced" and aim.STOP_ON_DISPLACED_READBACK == true then
            logl("The readback found the marker inside the descriptor array: this aim was longer than the distance, so the copy already rewrote the array. Stopping instead of shooting the same shot again.")
            logl("State is safe to restart, but the heap is no longer the calibrated one: reboot the console hard (hold power 15 seconds) before the next run.")
            return {continue = false, attemptLimit = state.attemptLimit,
                action = "displaced", reason = "displaced"}
        end
        if (attempt or 0) >= state.attemptLimit then
            return {continue = false, attemptLimit = state.attemptLimit,
                action = "exhausted", reason = "max-attempts"}
        end
        return {continue = true, attemptLimit = state.attemptLimit,
            action = shot_decision and shot_decision.action or "continue"}
    end

    -- ------------------------------------------------------------------
    -- Phase 2.5: regime gate (reference steps/regime.mjs runRegimeGate +
    -- log-format.mjs formatRegimeLine / logHeapBaseline)
    -- Log-only: reads cmd 1009 counter[3] (buffer-manager level) once per run
    -- before any attempt on its own root fsp session, logs the band verdict,
    -- closes the session. Never drains, never writes to the save.
    -- Gated by _G.S2_REGIME_GATE == true; default off = no IPC, no log lines.
    -- ------------------------------------------------------------------
    -- Unlike the reference (which stops the run on gate setup failures because
    -- the drain depends on the reading), the log-only gate never blocks the
    -- run: a failed open/read is logged and the attempts proceed unchanged.
    function M.regime_gate_run(rt, fs, log)
        if _G.S2_REGIME_GATE ~= true then
            return {ok = true, skipped = "off", logOnly = true}
        end
        local aim = get_aim()
        local target = (aim and tonumber(aim.REGIME_TARGET_C3)) or 0x40000
        local function emit(lines)
            if not log then return end
            for i = 1, #(lines or {}) do log(lines[i]) end
        end
        local function fail(error_name)
            if aim and type(aim.format_regime_gate_lines) == "function" then
                emit(aim.format_regime_gate_lines(nil, target, {logOnly = true, error = error_name}))
            else
                emit({"REGIME GATE: setup failure (" .. tostring(error_name) .. "); log-only, continuing."})
            end
            return {ok = true, logOnly = true, error = error_name, target = target,
                inBand = false, level = nil}
        end
        if not aim or type(aim.format_regime_gate_lines) ~= "function"
                or type(aim.regime_gate_eval) ~= "function" then
            if log then log("REGIME GATE: setup failure (s2_aim-unavailable); log-only, continuing.") end
            return {ok = true, logOnly = true, error = "s2_aim-unavailable", target = target}
        end
        local session = fs.open_fsp_session()
        if not session or session == 0 then
            return fail("fsp-session-open-failed")
        end
        local pkt_buf = rt.alloc_page(0x2000, false)
        if not pkt_buf or pkt_buf == 0 then
            rt.close_handle(session)
            return fail("gate-packet-buffer")
        end
        local counters = fs.read_allocation_counters(session, pkt_buf)
        rt.close_handle(session)
        if type(rt.free_raw) == "function" then rt.free_raw(pkt_buf) end
        local level = (type(counters) == "table") and counters[4] or nil
        if type(level) ~= "number" then
            return fail("counters-unavailable")
        end
        emit(aim.format_regime_gate_lines(level, target, {logOnly = true}))
        local eval = aim.regime_gate_eval(level, target)
        -- Optional freshness gate (Civ-Autoloader regime precondition, default
        -- off): refuse attempts when starting counter[3] is above the verified
        -- band instead of burning 3 short waves on a dirty heap.
        if _G.S2_REGIME_GATE_ENFORCE == true then
            local high = tonumber(_G.S2_REGIME_BAND_HIGH_C3) or tonumber(aim.REGIME_BAND_HIGH_C3) or 0x4c000
            if level > high then
                emit({string.format("REGIME GATE ENFORCE: level=0x%x > band high 0x%x", level, high),
                    "Hard power off 15s before retrying; no attempts started on a non-fresh heap."})
                return {ok = false, enforceBlocked = true, logOnly = false,
                    level = level, target = target, inBand = false}
            end
        end
        return {ok = true, logOnly = true, level = level, target = target,
            inBand = eval.inBand == true, pagesAbove = eval.pagesAbove}
    end

    -- Build the reference per-attempt REGIME: line from the vectors captured
    -- during the attempt (reference formatRegimeLine). Pure formatting: the
    -- 1-based counter vectors are converted to the reference 0-based layout;
    -- no IPC. Returns nil when s2_aim is absent.
    function M.format_regime_attempt_line(setup, campaign_state, alias_res)
        local aim = get_aim()
        if not aim or type(aim.format_regime_line) ~= "function"
                or type(aim.regime_vector_from_1based) ~= "function" then
            return nil
        end
        local function v(counters)
            return aim.regime_vector_from_1based(counters)
        end
        local function open_pair(pair)
            if type(pair) ~= "table" then return nil end
            return {before = v(pair.before), after = v(pair.after)}
        end
        local has_state = type(campaign_state) == "table"
        local rb = has_state and campaign_state.shotReadback or nil
        local pin_phase = has_state and campaign_state.pinPhase or nil
        local state = {
            baselineVector        = (type(setup) == "table") and v(setup.heapBaseline) or nil,
            aliasEntryState       = has_state and v(campaign_state.regimeAliasEntry) or nil,
            copyEndState          = has_state and v(campaign_state.regimeCopyEnd) or nil,
            pinStateAfter         = (type(pin_phase) == "table") and v(pin_phase.stateAfter) or nil,
            candidateOpenCounters = has_state and open_pair(campaign_state.regimeCandidateOpen) or nil,
            baselinesOpenCounters = has_state and open_pair(campaign_state.regimeBaselinesOpen) or nil,
            aliasReadbackState    = (type(rb) == "table") and rb.state or nil,
            aliasReadbackMiss     = (type(rb) == "table") and rb.miss or nil,
        }
        return aim.format_regime_line(state)
    end
end

return D
