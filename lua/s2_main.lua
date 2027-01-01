-- s2_main.lua — Semi-Untethered Nora 2 Main Orchestrator (Stage A -> B -> C -> D)
-- Target: Switch 2 (Ounce) — Nora 2 Demo (Artemis Lua 5.1 VM)

if _G.e then
    package.path = "save:/?.lua;save:/lib/?.lua"
else
    package.path = "save:/?.lua;save:/lib/?.lua;./?.lua;" .. (package.path or "")
end

local P       = require("s2_prim")
local FS      = require("s2_fs")
local RACE    = require("s2_race")
local PROMOTE = require("s2_promote")

local M = {}

local BASE_ATTEMPTS = 10
local RETRY_PAUSE_MS = 100

function M.base_attempts()
    local v = tonumber(_G.S2_BASE_ATTEMPTS)
    if v and v >= 1 and v <= 40 and v == math.floor(v) then
        return math.floor(v)
    end
    return BASE_ATTEMPTS
end

-- 1.7.8-style concise failure classification + recovery wording (s2_main).
local function classify_stage_c_failure(err_text)
    local lower = tostring(err_text or ""):lower()
    if lower:find("timeout", 1, true) or lower:find("watch deadline", 1, true) or
       lower:find("did not finish", 1, true) or lower:find("timed out", 1, true) then
        return "bootstrap-timeout", true
    end
    if lower:find("required sd files missing", 1, true) or
       lower:find("open sd file", 1, true) or lower:find("sd manifest", 1, true) or
       lower:find("bootstrap.bin", 1, true) then
        return "sd-files", false
    end
    if lower:find("bootstrap failed", 1, true) or lower:find("bootstrap pthread", 1, true) or
       lower:find("loadnro", 1, true) or lower:find("ldr:ro", 1, true) then
        return "bootstrap", true
    end
    return "stage-c", true
end
M.classify_stage_c_failure = classify_stage_c_failure

local function default_log(msg)
    local N = _G.n2h
    if N and N.log then
        N.log(tostring(msg))
    else
        print(tostring(msg))
    end
end

local function is_stop_pressed()
    -- Artemis engine `e:isDown`: 114 = MINUS, 111 = B
    if _G.e and type(_G.e.isDown) == "function" then
        local ok_m, down_m = pcall(_G.e.isDown, _G.e, 114)
        if ok_m and down_m then return true end
    end
    return _G.S2_STOP_REQUESTED == true
end

function M.run_single_attempt(rt, fs, attempt_idx, log_fn, carried_schedule, shot_loop)
    local function log(msg) if log_fn then log_fn(msg) end end
    log(string.format("======== ATTEMPT %d ========", attempt_idx))
    -- Phase 2.4: the shot loop owns configAttempt + the rung; announce it first.
    if shot_loop then
        RACE.shot_loop_announce(shot_loop, attempt_idx, log)
    end

    local tracker = rt.begin_alloc_tracking()
    if not tracker then
        log("FAIL: could not start allocation tracking")
        return {promoted = false, safeToRetry = false}
    end

    local create_opts = shot_loop and RACE.shot_loop_create_opts(shot_loop) or nil
    local config = RACE.create_config(attempt_idx, create_opts)
    if carried_schedule and carried_schedule.roleDelays and carried_schedule.guardDelays then
        config.roleDelays  = {unpack(carried_schedule.roleDelays)}
        config.guardDelays = {unpack(carried_schedule.guardDelays)}
        config.timingBaseline = {
            roleDelays  = carried_schedule.baselineRoleDelays or {unpack(config.roleDelays)},
            guardDelays = carried_schedule.baselineGuardDelays or {unpack(config.guardDelays)},
        }
    end
    local setup  = nil
    local campaign_state = nil
    local alias_res      = nil
    local rel_res        = nil
    local prom_res       = nil
    local promoted_ok    = false
    local safe_to_retry  = false
    local t_attempt0     = rt.now_ms()
    local prep_ms, race_ms, promote_ms = 0, 0, 0
    local wave_loop_ms, alias_ms = 0, 0
    local prom_prep_ms, prom_disc_ms, prom_qual_ms = 0, 0, 0

    local ok_try, err_try = pcall(function()
        local t0 = rt.now_ms()
        setup = RACE.setup_attempt(rt, fs, config, log)
        prep_ms = math.floor((rt.now_ms() - t0) + 0.5)
        if not setup.ok then
            log("SETUP FAIL: " .. tostring(setup.failureReason))
            RACE.log_attempt_summary(config, false, rt.now_ms() - t_attempt0, log)
            return
        end

        local t_r0 = rt.now_ms()
        campaign_state = RACE.run_control_wave_loop(rt, fs, setup, config, log, is_stop_pressed)
        local t_r1 = rt.now_ms()
        wave_loop_ms = math.floor((t_r1 - t_r0) + 0.5)
        if not campaign_state.canaryQualified then
            race_ms = math.floor((rt.now_ms() - t_r0) + 0.5)
            log("CAMPAIGN: canary did not flip in this attempt")
            RACE.log_attempt_summary(config, false, rt.now_ms() - t_attempt0, log)
            return
        end
        log("CAMPAIGN: qualified canary flip!")

        alias_res = RACE.prepare_and_install_alias(rt, fs, setup, config, campaign_state, log, is_stop_pressed)
        local t_r2 = rt.now_ms()
        alias_ms = math.floor((t_r2 - t_r1) + 0.5)
        race_ms = math.floor((t_r2 - t_r0) + 0.5)
        RACE.log_attempt_summary(config, alias_res.aliasInstalled, rt.now_ms() - t_attempt0, log)
        if not alias_res.aliasInstalled then
            log("ALIAS FAIL: " .. tostring(alias_res.failureReason or "copy steps incomplete"))
            return
        end

        M.last_alias = alias_res
        local t_p0 = rt.now_ms()
        PROMOTE.prepare_release_neighbors(rt, fs, setup, config, alias_res, log)
        local t_p1 = rt.now_ms()
        prom_prep_ms = math.floor((t_p1 - t_p0) + 0.5)
        local rel = PROMOTE.release_neighbors_and_find_pointers(rt, fs, setup, config, alias_res, log)
        rel_res = rel
        local t_p2 = rt.now_ms()
        prom_disc_ms = math.floor((t_p2 - t_p1) + 0.5)
        if not rel.ok or #rel.pointerCandidates == 0 then
            promote_ms = math.floor((rt.now_ms() - t_p0) + 0.5)
            log("DISCOVERY FAIL: no pointer candidates")
            return
        end

        local prom = PROMOTE.qualify_and_promote(rt, fs, setup, config, campaign_state,
            alias_res, rel.pointerCandidates, log, is_stop_pressed)
        prom_res = prom
        local t_p3 = rt.now_ms()
        prom_qual_ms = math.floor((t_p3 - t_p2) + 0.5)
        promote_ms = math.floor((t_p3 - t_p0) + 0.5)
        if prom.ok and prom.promotionRetained then
            promoted_ok = true
        else
            log("PROMOTE FAIL: " .. tostring(prom.failureReason))
        end
    end)

    if not ok_try then
        log("ATTEMPT ERROR: " .. tostring(err_try))
    end

    if setup and setup.ok then
        local clean_ok, clean_res = pcall(PROMOTE.retire_and_cleanup_attempt,
            rt, fs, setup, config, campaign_state, alias_res, promoted_ok, log)
        if clean_ok and clean_res then
            safe_to_retry = clean_res.safeToRetry
        end
    else
        safe_to_retry = true
    end

    rt.end_alloc_tracking(tracker)
    local workers_quiesced = (not campaign_state) or (campaign_state.workerStateSafe == true)
    local retained_active  = (alias_res and alias_res.retainedEndpointActive == true)
    if not promoted_ok and not retained_active and workers_quiesced then
        rt.free_tracked_allocs(tracker)
    end

    local total_attempt_ms = math.floor((rt.now_ms() - t_attempt0) + 0.5)
    log(string.format("TIMING[#%d]: Prep=%dms Race=%dms Promote=%dms AttemptTotal=%dms | waves=%dms alias=%dms | promPrep=%dms disc=%dms qual=%dms",
        attempt_idx, prep_ms, race_ms, promote_ms, total_attempt_ms,
        wave_loop_ms, alias_ms, prom_prep_ms, prom_disc_ms, prom_qual_ms))

    return {
        promoted       = promoted_ok,
        safeToRetry    = safe_to_retry,
        prepMs         = prep_ms,
        raceMs         = race_ms,
        promoteMs      = promote_ms,
        attemptMs      = total_attempt_ms,
        waveLoopMs     = wave_loop_ms,
        aliasMs        = alias_ms,
        promPrepMs     = prom_prep_ms,
        promDiscMs     = prom_disc_ms,
        promQualMs     = prom_qual_ms,
        timingSchedule = campaign_state and campaign_state.timingSchedule or carried_schedule,
        shotOutcome    = RACE.build_shot_outcome(alias_res, rel_res, prom_res, promoted_ok),
    }
end

-- Load Stage C (`s2_kaihen.lua`) from `save:/` first so HTTP uploads are never shadowed
-- by a stale SD copy, falling back to `/kaihen/s2_kaihen.lua` on microSD if needed.
local function load_kaihen_module(rt, fs, log_fn)
    local ok_req, req_mod = pcall(require, "s2_kaihen")
    if ok_req and type(req_mod) == "table" and req_mod.run_kaihen then
        return req_mod
    end
    local state = _G.fsKaihen
    if state and state.domainSession then
        local ok_sd, sd_mod = pcall(function()
            local plain = fs.clone_object(state.domainSession.handle, state.domainSession.rootObj)
            if plain == 0 then return nil end
            local rep = fs.send_packet(plain, P.packet(18, ""))
            rt.close_handle(plain)
            if rep.transport ~= 0 or rep.result ~= 0 or #rep.moves ~= 1 then return nil end
            local sdh = rep.moves[1]
            local function read_sd_lua(sdh, sd_path)
                local fh = fs.ipc_open_file(sdh, sd_path, 1, 0x301)
                if fh == 0 then return nil end
                local fsz = fs.ipc_file_get_size(fh)
                local code_str = nil
                if fsz and fsz > 0 and fsz <= 0x40000 then
                    local dbuf, draw = rt.alloc_page(fsz + 0x1000, false)
                    local rpkt = P.packet(0, P.u64s(0) .. P.u64s(0) .. P.u64s(fsz), {
                        b = {{addr = dbuf, size = fsz, mode = 1}}
                    })
                    local rrep = fs.send_packet(fh, rpkt)
                    if rrep.transport == 0 and rrep.result == 0 then
                        code_str = rt.rd(dbuf, fsz)
                    end
                    rt.free_raw(draw)
                end
                rt.close_handle(fh)
                return code_str
            end
            local ro_str = read_sd_lua(sdh, "/kaihen/s2_kh_ro.lua")
            if ro_str then
                local ro_chunk = loadstring(ro_str, "@/kaihen/s2_kh_ro.lua")
                if ro_chunk then package.loaded["s2_kh_ro"] = ro_chunk() end
            end
            local code_str = read_sd_lua(sdh, "/kaihen/s2_kaihen.lua")
            rt.close_handle(sdh)
            if code_str then
                local chunk, cerr = loadstring(code_str, "@/kaihen/s2_kaihen.lua")
                if chunk then
                    if log_fn then log_fn("STAGE C: loaded /kaihen/s2_kaihen.lua from microSD") end
                    return chunk()
                else
                    if log_fn then log_fn("WARN: SD s2_kaihen.lua syntax error: " .. tostring(cerr)) end
                end
            end
            return nil
        end)
        if ok_sd and type(sd_mod) == "table" and sd_mod.run_kaihen then
            return sd_mod
        end
    end
    return require("s2_kaihen")
end

-- v1.3.2: bound the SD diagnostic log so it never grows without limit.
-- `_G.S2_LOG_MAX_BYTES` overrides the 512 KiB default; <= 0 (or false) disables rotation.
local LOG_MAX_BYTES_DEFAULT = 524288
M.LOG_MAX_BYTES_DEFAULT = LOG_MAX_BYTES_DEFAULT

-- Pure helpers (exported on M for offline tests):
-- rotate before appending `incoming` bytes only when the existing file is
-- non-empty and the append would cross the cap. cap <= 0 disables rotation.
function M.log_should_rotate(size, incoming, cap)
    size = tonumber(size) or 0
    incoming = tonumber(incoming) or 0
    cap = tonumber(cap) or 0
    if cap <= 0 or size <= 0 then return false end
    return (size + incoming) > cap
end

function M.log_max_bytes()
    local v = _G.S2_LOG_MAX_BYTES
    if v == nil then return LOG_MAX_BYTES_DEFAULT end
    if v == false then return 0 end
    return tonumber(v) or LOG_MAX_BYTES_DEFAULT
end

-- Best-effort append of accumulated diagnostic log lines to `/kaihen/nora2_run.log` on sdmc:
local function append_sd_log(rt, fs, log_lines, sd_path)
    local state = _G.fsKaihen
    if not (state and state.domainSession and log_lines and #log_lines > 0) then
        return false
    end
    sd_path = sd_path or "/kaihen/nora2_run.log"
    local ok_write = pcall(function()
        local plain = fs.clone_object(state.domainSession.handle, state.domainSession.rootObj)
        if plain == 0 then return end
        local rep = fs.send_packet(plain, P.packet(18, ""))
        rt.close_handle(plain)
        if rep.transport ~= 0 or rep.result ~= 0 or #rep.moves ~= 1 then return end
        local sdh = rep.moves[1]
        fs.ipc_create_directory(sdh, "/kaihen")
        local ex = fs.ipc_get_entry_type(sdh, sd_path, 0x301)
        if ex.transport ~= 0 or ex.result ~= 0 then
            fs.ipc_create_file(sdh, sd_path, 0)
        end
        local text = table.concat(log_lines, "\n") .. "\n"
        -- Open with mode = 7 (Read | Write | Append)
        local fh = fs.ipc_open_file(sdh, sd_path, 7, 0x301)
        if fh ~= 0 then
            local offset = fs.ipc_file_get_size(fh) or 0
            if M.log_should_rotate(offset, #text, M.log_max_bytes()) then
                -- Rotate: close, move the current log to `<sd_path>.1` (replacing any
                -- older backup), recreate the main file and start again at offset 0.
                -- If any step fails, fall back to appending to the existing file.
                rt.close_handle(fh)
                fh = 0
                local bak_path = sd_path .. ".1"
                local bex = fs.ipc_get_entry_type(sdh, bak_path, 0x301)
                local rotated = true
                if bex.transport == 0 and bex.result == 0 then
                    local drc, dtx = fs.ipc_delete_file(sdh, bak_path)
                    rotated = (dtx == 0 and drc == 0)
                end
                if rotated then
                    local rrc, rtx = fs.ipc_rename_file(sdh, sd_path, bak_path, 0x301, 0x301)
                    rotated = (rtx == 0 and rrc == 0)
                end
                if rotated then
                    fs.ipc_create_file(sdh, sd_path, 0)
                end
                fh = fs.ipc_open_file(sdh, sd_path, 7, 0x301)
                offset = (fh ~= 0) and (fs.ipc_file_get_size(fh) or 0) or 0
            end
            if fh ~= 0 then
                local wbuf, wraw = rt.alloc_page(#text + 0x1000, false)
                if wbuf ~= 0 then
                    rt.wr(wbuf, text)
                    -- IFile::Write (cmd 1, WriteOption = 1 [Flush], offset, size)
                    local wpkt = P.packet(1, P.u32s(1) .. P.u32s(0) .. P.u64s(offset) .. P.u64s(#text), {
                        a = {{addr = wbuf, size = #text, mode = 1}}
                    })
                    fs.send_packet(fh, wpkt)
                    rt.free_raw(wraw)
                end
                rt.close_handle(fh)
            end
        end
        fs.ipc_commit(sdh)
        rt.close_handle(sdh)
    end)
    return ok_write
end

function M.run(opts)
    opts = opts or {}
    local out_log = opts.log or default_log
    local N = _G.n2h
    assert(N, "s2_main: _G.n2h is not initialized (load save:/core.lua first)")
    if M._frameRunnerActive then
        local msg = "s2_main.run refused: frame runner is already active"
        default_log("FATAL: " .. msg)
        return {ok = false, activeRunner = true, failureReason = msg, logs = {msg}}
    end

    -- Accumulate all log lines in memory during synchronous execution (zero mid-chain yields)
    local log_lines = {}
    M.last_logs = log_lines
    _G.S2_LAST_LOG = log_lines
    local live_log = opts.liveLog
    -- Screen breadcrumbs: when a live log sink is supplied (boot_watch passes
    -- _G.n2h.log), stream EVERY buffered line immediately and rotate the screen
    -- with _G.n2h_clear() so the newest lines stay visible even if the console
    -- freezes before M.run returns (the in-memory log never gets flushed then).
    local live_clear = nil
    if live_log then
        live_clear = opts.liveClear or _G.n2h_clear
    end
    local LIVE_SCREEN_LINES = 18
    local live_lines = 0
    local function buf_log(msg)
        local line = tostring(msg)
        log_lines[#log_lines + 1] = line
        if live_log then
            if live_clear and (live_lines == 0 or live_lines >= LIVE_SCREEN_LINES) then
                pcall(live_clear)
                live_lines = 0
            end
            pcall(live_log, line)
            live_lines = live_lines + 1
        end
    end
    local flushed = false
    local function flush_logs(rt, fs)
        if flushed then return end
        flushed = true
        if opts.sdLog ~= false and rt and fs then
            append_sd_log(rt, fs, log_lines, opts.sdLogPath)
        end
        if #log_lines <= 24 then
            for i = 1, #log_lines do out_log(log_lines[i]) end
        else
            for i = 1, #log_lines do
                local ln = log_lines[i]
                if not ln:find("^Wave %d") and not ln:find("^======== ATTEMPT") then
                    out_log(ln)
                end
            end
        end
    end

    buf_log("=== Nora 2 Semi-Untethered fsp-srv + kaiHEN (No PC / No RPC) ===")
    buf_log("Credits: pepsipu, kurumuz, Gezine, Slapah, ItsNerisma, aveao, alula, Malev0")

    local rt = P.bind_n2h(N)
    local fs = FS.bind_fs(rt)
    local t_run0 = rt.now_ms()
    local prep_ms, race_ms, promote_ms = 0, 0, 0

    if not (_G.fsKaihen and _G.fsKaihen.domainSession) then
        -- Phase 2.5: once-per-run regime gate (log-only; no-op unless _G.S2_REGIME_GATE).
        local gate_res = RACE.regime_gate_run(rt, fs, buf_log)
        if gate_res.ok ~= true then
            buf_log("REGIME GATE: setup failure (" .. tostring(gate_res.error) ..
                "), the run stops before any attempt.")
            flush_logs(rt, fs)
            return {ok = false, regimeGate = gate_res, logs = log_lines}
        end
        local max_attempts = opts.maxAttempts or M.base_attempts()
        -- Phase 2.4: shot loop (nil unless _G.S2_DET_WAVE and _G.S2_SHOT_LOOP).
        local shot_loop = RACE.shot_loop_init({maxAttempts = max_attempts})
        local attempt_limit = math.floor(tonumber(max_attempts) or M.base_attempts())
        local carried_schedule = nil
        local attempt = 1
        while attempt <= attempt_limit do
            if is_stop_pressed() then
                buf_log("STOP: aborted by user button")
                flush_logs(rt, fs)
                return {ok = false, stopped = true, logs = log_lines}
            end
            local res = M.run_single_attempt(rt, fs, attempt, buf_log, carried_schedule, shot_loop)
            carried_schedule = nil
            prep_ms    = res.prepMs or 0
            race_ms    = res.raceMs or 0
            promote_ms = res.promoteMs or 0
            if res.promoted then
                buf_log("STAGE B COMPLETE: fsp-srv promoted to PID=1 & endpoint retained!")
                break
            end
            if not res.safeToRetry then
                buf_log("STATE IS UNSAFE - STOP: retry unsafe! DO NOT close game; hold Power 15s to power off")
                flush_logs(rt, fs)
                return {ok = false, unsafeToRetry = true, logs = log_lines}
            end
            if shot_loop then
                local sr = RACE.shot_loop_after_attempt(shot_loop, res.shotOutcome, attempt, buf_log)
                attempt_limit = sr.attemptLimit or attempt_limit
                if sr.continue ~= true then
                    if sr.action == "exhausted" then
                        buf_log("STATE IS UNSAFE - STOP: max attempts (" .. attempt_limit .. ")! DO NOT close game; hold Power 15s to power off")
                    end
                    flush_logs(rt, fs)
                    return {ok = false, shotStopped = true, shotAction = sr.action, logs = log_lines}
                end
            end
            if attempt < attempt_limit then
                attempt = attempt + 1
                rt.wait_ms(RETRY_PAUSE_MS)
            else
                buf_log("STATE IS UNSAFE - STOP: max attempts (" .. attempt_limit .. ")! DO NOT close game; hold Power 15s to power off")
                flush_logs(rt, fs)
                return {ok = false, exhausted = true, logs = log_lines}
            end
        end
    else
        buf_log("STAGE B: reusing existing promoted _G.fsKaihen session")
    end

    if opts.skipKaihen then
        local total_ms = math.floor((rt.now_ms() - t_run0) + 0.5)
        buf_log(string.format("SUMMARY: Prep=%dms Race=%dms Promote=%dms | Total=%dms",
            prep_ms, race_ms, promote_ms, total_ms))
        flush_logs(rt, fs)
        return {ok = true, promoted = true, logs = log_lines}
    end

    if opts.stageCPreflight then
        local kaihen_mod = load_kaihen_module(rt, fs, buf_log)
        local pre = kaihen_mod.preflight(rt, fs, buf_log)
        local total_ms = math.floor((rt.now_ms() - t_run0) + 0.5)
        buf_log(string.format("SUMMARY: Prep=%dms Race=%dms Promote=%dms preflight=%s | Total=%dms",
            prep_ms, race_ms, promote_ms, tostring(pre.ok), total_ms))
        flush_logs(rt, fs)
        return {ok = pre.ok, promoted = true, preflight = pre, logs = log_lines}
    end

    local t_ro0 = rt.now_ms()
    local kaihen_mod = load_kaihen_module(rt, fs, buf_log)
    -- Synchronous M.run (/eval) must stay alive so the HTTP response can return;
    -- unless caller explicitly sets _G.S2_KH_EVAL_CLOSE == true, force NO_CLOSE here.
    local saved_no_close = _G.S2_KH_NO_CLOSE
    if _G.S2_KH_EVAL_CLOSE ~= true then _G.S2_KH_NO_CLOSE = true end
    local ok_kh, startup_or_err = pcall(kaihen_mod.run_kaihen, rt, fs, buf_log)
    _G.S2_KH_NO_CLOSE = saved_no_close
    local ro_ms = math.floor((rt.now_ms() - t_ro0) + 0.5)
    local total_ms = math.floor((rt.now_ms() - t_run0) + 0.5)
    buf_log(string.format("SUMMARY: Prep=%dms Race=%dms Promote=%dms ro_takeover=%dms | Total=%dms",
        prep_ms, race_ms, promote_ms, ro_ms, total_ms))
    if not ok_kh then
        local cat, needs_power = classify_stage_c_failure(startup_or_err)
        buf_log("KAIHEN ERROR: " .. tostring(startup_or_err))
        buf_log(string.format("DIAG: phase=kaihen kind=%s consoleBootSafety=%s",
            cat, needs_power and "unknown-freeze-if-touched" or "media-check"))
        if needs_power then
            buf_log("STATE IS UNSAFE - do not continue in this process. Console/save are safe; hold Power 15s, cold boot, retry.")
        else
            buf_log("STOP: SD kaiHEN file layout mismatch. Console/save safe; fix SD files, hard power off 15s, cold boot.")
        end
        flush_logs(rt, fs)
        error(startup_or_err)
    end
    flush_logs(rt, fs)
    return {ok = true, promoted = true, henStartup = startup_or_err, logs = log_lines}
end

-- Plain onEnterFrame state machine (no coroutines, steps sub-stages across frames
-- so SETUP, CAMPAIGN, ALIAS, PROMOTE, CLEANUP, and KAIHEN each flush to screen immediately).
function M.start_frame_runner(opts)
    opts = opts or {}
    local N = _G.n2h
    assert(N, "s2_main: _G.n2h is not initialized")
    if M._frameRunnerActive then
        error("s2_main.start_frame_runner refused: frame runner is already active")
    end
    local max_attempts = tonumber(opts.maxAttempts) or M.base_attempts()
    assert(max_attempts >= 1 and math.floor(max_attempts) == max_attempts,
        "s2_main.start_frame_runner: maxAttempts must be a positive integer")
    local skip_kaihen = opts.skipKaihen == true
    local rt = P.bind_n2h(N)
    local fs = FS.bind_fs(rt)
    local log_lines = {}
    M.last_logs = log_lines
    _G.S2_LAST_LOG = log_lines
    local printed_idx = 0
    local screen_lines = 0
    local function buf_log(msg)
        log_lines[#log_lines + 1] = tostring(msg)
    end
    local function flush_new_lines()
        while printed_idx < #log_lines do
            printed_idx = printed_idx + 1
            local ln = log_lines[printed_idx]
            if not ln:find("^Wave %d") then
                if screen_lines >= 22 and _G.n2h_clear then
                    _G.n2h_clear()
                    screen_lines = 0
                end
                default_log(ln)
                screen_lines = screen_lines + 1
            end
        end
    end
    local t_run0 = rt.now_ms()
    local prep_ms, race_ms, promote_ms = 0, 0, 0
    local attempt = 1
    local carried_schedule = nil
    -- Phase 2.4: shot loop (nil unless _G.S2_DET_WAVE and _G.S2_SHOT_LOOP).
    local shot_loop = RACE.shot_loop_init({maxAttempts = max_attempts})
    local attempt_limit = max_attempts
    local phase = (_G.fsKaihen and _G.fsKaihen.domainSession) and "kaihen"
        or ((_G.S2_REGIME_GATE == true) and "regime" or "setup")

    -- Per-attempt state across sub-stage frames
    local tracker, config, setup, campaign_state, alias_res, rel_res = nil, nil, nil, nil, nil, nil
    local prom_res = nil
    local promoted_ok, safe_to_retry, user_stopped = false, false, false
    local cleanup_finished, cleanup_ok = false, false
    local stage_c_done, stage_c_ok = false, false
    local t_attempt0, t_r0, t_p0 = 0, 0, 0
    local t_r1, t_p1, t_p2 = 0, 0, 0
    local wave_loop_ms, alias_ms, prom_prep_ms, prom_disc_ms, prom_qual_ms = 0, 0, 0, 0, 0
    local next_phase
    local sd_log_written = false

    -- A live worker means a wave may still be talking to fsp-srv; cleanup must not issue
    -- retirement waves or /hole filesystem IPC against an unknown state.
    local function any_workers_live()
        local workers = setup and setup.waveData and setup.waveData.workers
        if not workers then return false end
        for i = 1, #workers do
            local w = workers[i]
            if w and w.thread and w.thread ~= 0 and not w.joined then return true end
        end
        return false
    end

    -- Sub-stages get this instead of is_stop_pressed(); once latched it stays true.
    local function should_stop()
        if user_stopped or is_stop_pressed() then
            user_stopped = true
            return true
        end
        return false
    end

    if _G.n2h_clear then _G.n2h_clear() end
    buf_log("=== Nora 2 Semi-Untethered fsp-srv + kaiHEN (No PC / No RPC) ===")
    flush_new_lines()

    local function finish_run()
        -- Mark done first: a display or handler error must not leave this machine re-enterable.
        phase = "done"
        flush_new_lines()
        if not sd_log_written then
            sd_log_written = true
            append_sd_log(rt, fs, log_lines)
        end
        _G.e:setEventHandler{ onEnterFrame = "n2h_launcher_idle" }
        M._frameRunnerActive = false
    end

    function _G.s2_step_frame()
        if phase == "done" then return end
        local ok_step, err_step = xpcall(function()
            if phase ~= "cleanup" and phase ~= "kaihen" and should_stop() then
                buf_log("STOP: aborted by user button")
                if setup and setup.ok then
                    phase = "cleanup"
                else
                    -- Nothing was opened for this attempt; drop the previous verdict so a
                    -- throw inside finish_run() cannot describe it as already retired.
                    cleanup_finished, cleanup_ok, safe_to_retry = false, false, false
                    return finish_run()
                end
            end

            if phase == "regime" then
                -- Phase 2.5: once-per-run regime gate (log-only, reads cmd 1009 counter[3]).
                local gate_res = RACE.regime_gate_run(rt, fs, buf_log)
                if gate_res.ok ~= true then
                    buf_log("REGIME GATE: setup failure (" .. tostring(gate_res.error) ..
                        "), the run stops before any attempt.")
                    return finish_run()
                end
                flush_new_lines()
                phase = "setup"

            elseif phase == "setup" then
                -- Drop the previous attempt's state first: anything that throws in this
                -- phase must not leave the FATAL cleanup looking at a stale setup table
                -- whose handles were already closed.
                tracker, setup, campaign_state, alias_res, rel_res = nil, nil, nil, nil, nil
                prom_res = nil
                promoted_ok, safe_to_retry = false, false
                cleanup_finished, cleanup_ok = false, false
                if attempt > 1 and _G.n2h_clear then
                    _G.n2h_clear()
                    screen_lines = 0
                end
                buf_log(string.format("======== ATTEMPT %d/%d ========", attempt, attempt_limit))
                if shot_loop then
                    RACE.shot_loop_announce(shot_loop, attempt, buf_log)
                end
                tracker = rt.begin_alloc_tracking()
                if not tracker then
                    buf_log("FAIL: could not start allocation tracking")
                    return finish_run()
                end
                local create_opts = shot_loop and RACE.shot_loop_create_opts(shot_loop) or nil
                config = RACE.create_config(attempt, create_opts)
                if carried_schedule and carried_schedule.roleDelays and carried_schedule.guardDelays then
                    config.roleDelays  = {unpack(carried_schedule.roleDelays)}
                    config.guardDelays = {unpack(carried_schedule.guardDelays)}
                    config.timingBaseline = {
                        roleDelays  = carried_schedule.baselineRoleDelays or {unpack(config.roleDelays)},
                        guardDelays = carried_schedule.baselineGuardDelays or {unpack(config.guardDelays)},
                    }
                end
                t_attempt0 = rt.now_ms()
                prep_ms, race_ms, promote_ms = 0, 0, 0
                wave_loop_ms, alias_ms, prom_prep_ms, prom_disc_ms, prom_qual_ms = 0, 0, 0, 0, 0

                local t0 = rt.now_ms()
                setup = RACE.setup_attempt(rt, fs, config, buf_log)
                prep_ms = math.floor((rt.now_ms() - t0) + 0.5)
                if not setup.ok then
                    buf_log("SETUP FAIL: " .. tostring(setup.failureReason))
                    RACE.log_attempt_summary(config, false, rt.now_ms() - t_attempt0, buf_log)
                    next_phase = "cleanup"
                else
                    next_phase = "campaign"
                end
                -- Flush before the transition: if the display layer throws, FATAL still sees
                -- the phase that owns these handles and can run the real cleanup.
                flush_new_lines()
                phase = next_phase

            elseif phase == "campaign" then
                t_r0 = rt.now_ms()
                campaign_state = RACE.run_control_wave_loop(rt, fs, setup, config, buf_log, should_stop)
                t_r1 = rt.now_ms()
                wave_loop_ms = math.floor((t_r1 - t_r0) + 0.5)
                if not campaign_state.canaryQualified then
                    race_ms = math.floor((rt.now_ms() - t_r0) + 0.5)
                    buf_log("CAMPAIGN: canary did not flip in this attempt")
                    RACE.log_attempt_summary(config, false, rt.now_ms() - t_attempt0, buf_log)
                    next_phase = "cleanup"
                else
                    buf_log("CAMPAIGN: qualified canary flip! Installing cache alias...")
                    next_phase = "alias"
                end
                flush_new_lines()
                phase = next_phase

            elseif phase == "alias" then
                alias_res = RACE.prepare_and_install_alias(rt, fs, setup, config, campaign_state, buf_log, should_stop)
                alias_ms = math.floor((rt.now_ms() - t_r1) + 0.5)
                race_ms = math.floor((rt.now_ms() - t_r0) + 0.5)
                RACE.log_attempt_summary(config, alias_res.aliasInstalled, rt.now_ms() - t_attempt0, buf_log)
                if not alias_res.aliasInstalled then
                    buf_log("ALIAS FAIL: " .. tostring(alias_res.failureReason or "copy steps incomplete"))
                    next_phase = "cleanup"
                else
                    M.last_alias = alias_res
                    buf_log("ALIAS OK! Discovering pointers & promoting fsp-srv...")
                    next_phase = "discover"
                end
                flush_new_lines()
                phase = next_phase

            elseif phase == "discover" then
                t_p0 = rt.now_ms()
                PROMOTE.prepare_release_neighbors(rt, fs, setup, config, alias_res, buf_log)
                t_p1 = rt.now_ms()
                prom_prep_ms = math.floor((t_p1 - t_p0) + 0.5)
                rel_res = PROMOTE.release_neighbors_and_find_pointers(rt, fs, setup, config, alias_res, buf_log)
                t_p2 = rt.now_ms()
                prom_disc_ms = math.floor((t_p2 - t_p1) + 0.5)
                if not rel_res.ok or #rel_res.pointerCandidates == 0 then
                    promote_ms = math.floor((rt.now_ms() - t_p0) + 0.5)
                    buf_log("DISCOVERY FAIL: no pointer candidates")
                    next_phase = "cleanup"
                else
                    next_phase = "promote"
                end
                flush_new_lines()
                phase = next_phase

            elseif phase == "promote" then
                local prom = PROMOTE.qualify_and_promote(rt, fs, setup, config, campaign_state,
                    alias_res, rel_res.pointerCandidates, buf_log, should_stop)
                prom_res = prom
                prom_qual_ms = math.floor((rt.now_ms() - t_p2) + 0.5)
                promote_ms = math.floor((rt.now_ms() - t_p0) + 0.5)
                if prom.ok and prom.promotionRetained then
                    promoted_ok = true
                else
                    buf_log("PROMOTE FAIL: " .. tostring(prom.failureReason))
                end
                flush_new_lines()
                phase = "cleanup"

            elseif phase == "cleanup" then
                if setup and setup.ok then
                    local clean_ok, clean_res = pcall(PROMOTE.retire_and_cleanup_attempt,
                        rt, fs, setup, config, campaign_state, alias_res, promoted_ok, buf_log)
                    -- clean_ok/clean_res are block-scoped here; record the verdict inside.
                    cleanup_ok = clean_ok and clean_res ~= nil
                    if clean_ok and clean_res then
                        safe_to_retry = clean_res.safeToRetry
                    elseif not clean_ok then
                        -- Fail closed: an error inside cleanup leaves the state unverified.
                        buf_log("CLEANUP ERROR: " .. tostring(clean_res))
                        if promoted_ok then
                            buf_log("WARN: continuing to Stage C; the retained endpoint is kept by design")
                        end
                    end
                else
                    safe_to_retry = true
                    cleanup_ok = true      -- no setup, so nothing was opened or retired
                end
                cleanup_finished = true
                rt.end_alloc_tracking(tracker)
                local workers_quiesced = (not campaign_state) or (campaign_state.workerStateSafe == true)
                local retained_active  = (alias_res and alias_res.retainedEndpointActive == true)
                if not promoted_ok and not retained_active and workers_quiesced then
                    rt.free_tracked_allocs(tracker)
                end
                -- Settled: snapshot the shot-loop outcome before dropping the state.
                local shot_outcome = RACE.build_shot_outcome(alias_res, rel_res, prom_res, promoted_ok)
                setup, campaign_state, alias_res = nil, nil, nil
                prom_res = nil
                -- Keep proven Seedsow roleDelays fixed across attempts (probe-reserved-gap-seedsow.cjs:541)
                carried_schedule = nil
                local total_attempt_ms = math.floor((rt.now_ms() - t_attempt0) + 0.5)
                buf_log(string.format("TIMING[#%d]: Prep=%dms Race=%dms Promote=%dms Total=%dms | waves=%dms alias=%dms | promPrep=%dms disc=%dms qual=%dms",
                    attempt, prep_ms, race_ms, promote_ms, total_attempt_ms,
                    wave_loop_ms, alias_ms, prom_prep_ms, prom_disc_ms, prom_qual_ms))

                if promoted_ok then
                    flush_new_lines()
                    if _G.n2h_clear then
                        _G.n2h_clear()
                        screen_lines = 0
                    end
                    buf_log("STAGE B COMPLETE: fsp-srv promoted to PID=1 & endpoint retained!")
                    flush_new_lines()
                    if skip_kaihen then
                        local total_ms = math.floor((rt.now_ms() - t_run0) + 0.5)
                        buf_log(string.format("SUMMARY: Prep=%dms Race=%dms Promote=%dms | Total=%dms",
                            prep_ms, race_ms, promote_ms, total_ms))
                        return finish_run()
                    end
                    phase = "kaihen"
                    return
                end
                if not safe_to_retry then
                    buf_log("STATE IS UNSAFE - STOP: retry unsafe! DO NOT close game; hold Power 15s to power off")
                    return finish_run()
                end
                if user_stopped then
                    -- MINUS was pressed for this attempt: stop even though cleanup verified.
                    buf_log("STOP: user stop honoured; cleanup verified safe to restart")
                    return finish_run()
                end
                if shot_loop then
                    local sr = RACE.shot_loop_after_attempt(shot_loop, shot_outcome, attempt, buf_log)
                    attempt_limit = sr.attemptLimit or attempt_limit
                    if sr.continue ~= true then
                        if sr.action == "exhausted" then
                            buf_log("STATE IS UNSAFE - STOP: max attempts (" .. attempt_limit .. ")! DO NOT close game; hold Power 15s to power off")
                        end
                        return finish_run()
                    end
                end
                if attempt < attempt_limit then
                    attempt = attempt + 1
                    rt.wait_ms(RETRY_PAUSE_MS)
                    phase = "setup"
                    flush_new_lines()
                else
                    buf_log("STATE IS UNSAFE - STOP: max attempts (" .. attempt_limit .. ")! DO NOT close game; hold Power 15s to power off")
                    return finish_run()
                end

            elseif phase == "kaihen" then
                if skip_kaihen then
                    local total_ms = math.floor((rt.now_ms() - t_run0) + 0.5)
                    buf_log(string.format("SUMMARY: Prep=%dms Race=%dms Promote=%dms | Total=%dms",
                        prep_ms, race_ms, promote_ms, total_ms))
                    return finish_run()
                end
                if opts.stageCPreflight then
                    local kaihen_mod = load_kaihen_module(rt, fs, buf_log)
                    local pre = kaihen_mod.preflight(rt, fs, buf_log)
                    local total_ms = math.floor((rt.now_ms() - t_run0) + 0.5)
                    buf_log(string.format("SUMMARY: Prep=%dms Race=%dms Promote=%dms preflight=%s | Total=%dms",
                        prep_ms, race_ms, promote_ms, tostring(pre.ok), total_ms))
                    return finish_run()
                end
                local t_ro0 = rt.now_ms()
                local kaihen_mod = load_kaihen_module(rt, fs, buf_log)
                local ok_kh, startup_or_err = pcall(kaihen_mod.run_kaihen, rt, fs, buf_log)
                stage_c_done, stage_c_ok = true, ok_kh
                local ro_ms = math.floor((rt.now_ms() - t_ro0) + 0.5)
                local total_ms = math.floor((rt.now_ms() - t_run0) + 0.5)
                buf_log(string.format("SUMMARY: Prep=%dms Race=%dms Promote=%dms ro_takeover=%dms | Total=%dms",
                    prep_ms, race_ms, promote_ms, ro_ms, total_ms))
                if not ok_kh then
                    local cat, needs_power = classify_stage_c_failure(startup_or_err)
                    buf_log("KAIHEN ERROR: " .. tostring(startup_or_err))
                    buf_log(string.format("DIAG: phase=kaihen kind=%s", cat))
                    if needs_power then
                        buf_log("STATE IS UNSAFE - do not close game; Console/save are safe, hold Power 15s to power off.")
                    else
                        buf_log("STOP: SD kaiHEN file layout mismatch; fix SD files, then hold Power 15s before retry.")
                    end
                end
                -- Persist the frame-runner log to SD immediately before finishing.
                if ok_kh then
                    sd_log_written = true
                    pcall(append_sd_log, rt, fs, log_lines)
                    flush_new_lines()
                    if startup_or_err and startup_or_err.autoCloseRequested then
                        -- ExitApplication runs on a child thread and sleeps until
                        -- AM kills us; normally never returns to Lua.
                        phase = "done"
                        M._frameRunnerActive = false
                        _G.e:setEventHandler{ onEnterFrame = "n2h_launcher_idle" }
                        return
                    end
                end
                return finish_run()
            end
        end, function(er) return tostring(er) end)
        if not ok_step then
            buf_log("FATAL: " .. tostring(err_step))
            user_stopped = true
            if promoted_ok and not stage_c_done then
                -- Promotion succeeded but Stage C never completed: the endpoint is dirty.
                buf_log("STATE IS UNSAFE - STOP: promoted but Stage C did not complete! DO NOT close game; hold Power 15s to power off")
            elseif setup and setup.ok and phase ~= "cleanup" and phase ~= "kaihen" then
                if any_workers_live() then
                    campaign_state = campaign_state or {}
                    campaign_state.workerStateSafe = false
                    buf_log("FATAL: worker threads still live; skipping filesystem cleanup")
                end
                buf_log("CLEANUP: running after fatal error")
                local clean_ok, clean_res = pcall(PROMOTE.retire_and_cleanup_attempt,
                    rt, fs, setup, config, campaign_state, alias_res, promoted_ok, buf_log)
                -- Detach before logging: a throwing __tostring or an OOM here must not
                -- leave the machine re-enterable with this attempt's setup still set.
                setup, campaign_state, alias_res = nil, nil, nil
                phase = "done"
                if not clean_ok then
                    buf_log("CLEANUP ERROR: " .. tostring(clean_res))
                    buf_log("STATE IS UNSAFE - STOP: cleanup failed! DO NOT close game; hold Power 15s to power off")
                elseif not clean_res or not clean_res.safeToRetry then
                    buf_log("STATE IS UNSAFE - STOP: retry unsafe! DO NOT close game; hold Power 15s to power off")
                else
                    buf_log("CLEANUP: verified safe after fatal error")
                end
            elseif stage_c_done then
                if stage_c_ok then
                    buf_log("WARN: post-Stage-C error; the handoff had already completed")
                else
                    buf_log("STATE IS UNSAFE - STOP: Stage C failed! DO NOT close game; hold Power 15s to power off")
                end
            elseif cleanup_finished then
                if cleanup_ok and safe_to_retry then
                    buf_log("WARN: post-cleanup error; attempt already retired and safe to restart")
                else
                    buf_log("STATE IS UNSAFE - STOP: retry unsafe! DO NOT close game; hold Power 15s to power off")
                end
            elseif phase == "cleanup" or phase == "kaihen" then
                -- Entered cleanup or Stage C but never produced a verdict: handles may still
                -- be open, so this is never a silent skip.
                buf_log("STATE IS UNSAFE - STOP: state unverified! DO NOT close game; hold Power 15s to power off")
            else
                buf_log("CLEANUP: skipped (phase=" .. tostring(phase) .. ", no verified setup)")
            end
            -- Mark done before the remaining calls: if a flush or handler swap throws, a
            -- later frame tick must not re-enter this machine and retire these handles again.
            setup, campaign_state, alias_res = nil, nil, nil
            phase = "done"
            if tracker then
                rt.end_alloc_tracking(tracker)
                tracker = nil
            end
            finish_run()
            return
        end
    end

    M._frameRunnerActive = true
    _G.e:setEventHandler{ onEnterFrame = "s2_step_frame" }
end

if _G.S2_AUTORUN_MAIN == true and _G.n2h then
    _G.S2_AUTORUN_MAIN = false
    local ok, err = xpcall(function()
        if _G.e and type(_G.e.setEventHandler) == "function" then
            M.start_frame_runner()
        else
            M.run()
        end
    end, function(e) return tostring(e) end)
    if not ok then
        default_log("FATAL: " .. tostring(err))
    end
end

return M
