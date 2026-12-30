-- test_s2_det.lua — offline unit tests for s2_det.lua + Phase 2.2 wiring (default-off)
-- Run: lua5.1 ../tools/test_s2_det.lua   (from the lua/ directory)

package.path = "./?.lua;" .. (package.path or "")

local P    = require("s2_prim")
local RACE = require("s2_race")  -- attaches s2_wave + s2_det to the same M

local n = 0
local function check(name, cond, detail)
    n = n + 1
    if not cond then
        io.stderr:write("FAIL: " .. name .. (detail and (" :: " .. tostring(detail)) or "") .. "\n")
        os.exit(1)
    end
end

local function counters(c6)
    local t = {}
    for i = 1, 16 do t[i] = 0 end
    t[6] = c6
    return t
end

local function contains(list, value)
    for i = 1, #(list or {}) do
        if list[i] == value then return true end
    end
    return false
end

local function new_pin_cfg(prior)
    return {
        PINNING_ALLOCATION_BYTES = prior,
        PIN_COST_PRIOR = 7440,
        MAX_PLAUSIBLE_PIN_BYTES = 0x100000,
        HEAP_JITTER_BYTES = 192,
    }
end

-- ---------------------------------------------------------------------------
-- 1. learn_pin_cost (reference config.mjs)
-- ---------------------------------------------------------------------------
do
    local cfg = new_pin_cfg(7440)
    local r = RACE.learn_pin_cost(cfg, 7440)
    check("learn: match is ok, not learned, not pending",
        r.ok == true and r.learned == false and r.pending == false and r.reference == 7440)
    check("learn: match keeps config", cfg.PINNING_ALLOCATION_BYTES == 7440
        and cfg.PINNING_COST_LOCKED == nil and cfg.PINNING_COST_CANDIDATE == nil)

    r = RACE.learn_pin_cost(cfg, 8224)
    check("learn: first mismatch is pending, not ok",
        r.ok == false and r.pending == true and r.learned == false and r.prior == 7440
        and r.reference == 7440)
    check("learn: candidate recorded, prior unchanged",
        cfg.PINNING_COST_CANDIDATE == 8224 and cfg.PINNING_ALLOCATION_BYTES == 7440
        and cfg.PINNING_COST_LOCKED == nil)

    r = RACE.learn_pin_cost(cfg, 8224)
    check("learn: second identical reading locks the new reference",
        r.ok == true and r.learned == true and r.pending == false
        and r.reference == 8224 and r.prior == 7440)
    check("learn: config updated and locked",
        cfg.PINNING_ALLOCATION_BYTES == 8224 and cfg.PINNING_COST_LOCKED == true)

    r = RACE.learn_pin_cost(cfg, 9000)
    check("learn: locked config refuses another change",
        r.ok == false and r.learned == false and r.pending == false
        and r.prior == 8224 and r.reference == 8224
        and cfg.PINNING_ALLOCATION_BYTES == 8224)

    local c2 = new_pin_cfg(7440)
    r = RACE.learn_pin_cost(c2, 0)
    check("learn: zero is implausible", r.ok == false and r.pending == false and r.learned == false)
    r = RACE.learn_pin_cost(c2, -7440)
    check("learn: negative is implausible", r.ok == false and r.pending == false)
    r = RACE.learn_pin_cost(c2, 0x100001)
    check("learn: above 0x100000 is implausible", r.ok == false and r.pending == false)
    r = RACE.learn_pin_cost(c2, 7440.5)
    check("learn: non-integer is implausible", r.ok == false and r.pending == false)
    check("learn: implausible leaves candidate alone", c2.PINNING_COST_CANDIDATE == nil)
    r = RACE.learn_pin_cost(c2, 0x100000)
    check("learn: 0x100000 boundary is plausible", r.ok == false and r.pending == true
        and c2.PINNING_COST_CANDIDATE == 0x100000)

    local c3 = {PIN_COST_PRIOR = 7000}
    r = RACE.learn_pin_cost(c3, 7000)
    check("learn: prior falls back to PIN_COST_PRIOR", r.ok == true and r.prior == 7000)
end

-- ---------------------------------------------------------------------------
-- 2. evaluate_pin_wave
-- ---------------------------------------------------------------------------
do
    local cfg = new_pin_cfg(7440)
    local ev = RACE.evaluate_pin_wave(cfg, {
        pin_shape_ok = true, pin_window_ok = true, measured_bytes = 7440,
        before6 = 100000, after6 = 100000 - 7440})
    check("eval: exact cost qualifies", ev.qualified == true and ev.pinCostOk == true
        and ev.restored == true and ev.expectedBytes == 7440)
    check("eval: match is not learned/locked", ev.pinCost.learned == false
        and cfg.PINNING_COST_LOCKED == nil)

    ev = RACE.evaluate_pin_wave(cfg, {
        pin_shape_ok = true, pin_window_ok = true, measured_bytes = 7440,
        before6 = 100000, after6 = 100000 - 7440 + 193})
    check("eval: 193 bytes drift is not restored", ev.restored == false and ev.qualified == false)

    ev = RACE.evaluate_pin_wave(cfg, {
        pin_shape_ok = true, pin_window_ok = true, measured_bytes = 7440,
        before6 = 100000, after6 = 100000 - 7440 + 192})
    check("eval: 192 bytes drift is within jitter", ev.restored == true and ev.qualified == true)

    ev = RACE.evaluate_pin_wave(cfg, {
        pin_shape_ok = false, pin_window_ok = true, measured_bytes = 7440,
        before6 = 100000, after6 = 100000 - 7440})
    check("eval: shape failure rejects", ev.qualified == false and ev.restored == true)

    ev = RACE.evaluate_pin_wave(cfg, {
        pin_shape_ok = true, pin_window_ok = false, measured_bytes = 7440,
        before6 = 100000, after6 = 100000 - 7440})
    check("eval: window failure rejects", ev.qualified == false)

    local lc = new_pin_cfg(7440)
    ev = RACE.evaluate_pin_wave(lc, {
        pin_shape_ok = true, pin_window_ok = true, measured_bytes = 8000,
        before6 = 100000, after6 = 100000 - 8000})
    check("eval: first different reading is pending and rejects",
        ev.pinCostOk == false and ev.pinCost.pending == true and ev.qualified == false
        and ev.expectedBytes == 7440 and ev.restored == false)
    ev = RACE.evaluate_pin_wave(lc, {
        pin_shape_ok = true, pin_window_ok = true, measured_bytes = 8000,
        before6 = 100000, after6 = 100000 - 8000})
    check("eval: second identical reading learns and qualifies",
        ev.pinCostOk == true and ev.pinCost.learned == true and ev.expectedBytes == 8000
        and ev.restored == true and ev.qualified == true)
    check("eval: config locked after learn", lc.PINNING_ALLOCATION_BYTES == 8000
        and lc.PINNING_COST_LOCKED == true)
end

-- ---------------------------------------------------------------------------
-- 3. pin_state_key / pin_frozen_step
-- ---------------------------------------------------------------------------
do
    local cv1 = {
        before = {1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16},
        held   = {1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16},
        pre    = {1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16},
        after  = {1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16},
    }
    local k1 = RACE.pin_state_key(cv1)
    local cv2 = {
        before = {1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16},
        held   = {1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16},
        pre    = {1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16},
        after  = {1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16},
    }
    check("key: equal vectors give equal keys", k1 == RACE.pin_state_key(cv2))
    cv2.after[6] = 7
    check("key: changed after counter changes the key", k1 ~= RACE.pin_state_key(cv2))
    check("key: nil vector gives empty key", RACE.pin_state_key(nil) == "")
    local partial = RACE.pin_state_key({before = {10, 20}, held = {30}, pre = nil, after = {40, 50}})
    check("key: partial vector uses '-' for missing snapshots",
        partial == "10,20|30|-|40,50", partial)

    check("frozen: qualified resets to 0", RACE.pin_frozen_step(true, "k", "k", 4) == 0)
    check("frozen: same unqualified state increments", RACE.pin_frozen_step(false, "k", "k", 0) == 1)
    check("frozen: second repeat reaches 2", RACE.pin_frozen_step(false, "k", "k", 1) == 2)
    check("frozen: changed state resets", RACE.pin_frozen_step(false, "k2", "k", 1) == 0)
    check("frozen: first wave with no previous key is not frozen",
        RACE.pin_frozen_step(false, "k", "", 0) == 0)
end

-- ---------------------------------------------------------------------------
-- 4. align_class_page_bursts (pure, reference alignClassPageBursts)
-- ---------------------------------------------------------------------------
do
    local events = {}
    local opened = 0
    local res = RACE.align_class_page_bursts({
        held = {}, target = 0,
        open = function() opened = opened + 1; return {ok = true, id = opened} end,
        release = function(b) return {ok = true, transport = 0} end,
    })
    check("align: target 0 from empty is a no-op",
        res.ok == true and #res.held == 0 and res.opened == 0 and res.released == 0 and opened == 0)

    opened = 0
    res = RACE.align_class_page_bursts({
        held = {}, target = 3,
        open = function(i)
            events[#events + 1] = "open:" .. tostring(i)
            opened = opened + 1
            return {ok = true, id = opened}
        end,
        release = function(b) events[#events + 1] = "release:" .. tostring(b.id); return {ok = true} end,
    })
    check("align: opens target pages in order",
        res.ok == true and #res.held == 3 and res.opened == 3 and res.released == 0
        and res.held[1].id == 1 and res.held[3].id == 3)
    check("align: open receives growing list length",
        events[1] == "open:0" and events[2] == "open:1" and events[3] == "open:2")

    events = {}
    res = RACE.align_class_page_bursts({
        held = {{id = 1, ok = true}, {id = 2, ok = true}, {id = 3, ok = true}}, target = 1,
        open = function(i) events[#events + 1] = "open:" .. tostring(i); return {ok = true, id = 9} end,
        release = function(b) events[#events + 1] = "release:" .. tostring(b.id); return {ok = true} end,
    })
    check("align: releases from the end down to target",
        res.ok == true and #res.held == 1 and res.held[1].id == 1
        and res.released == 2 and res.opened == 0)
    check("align: release order is last-first",
        events[1] == "release:3" and events[2] == "release:2")

    events = {}
    res = RACE.align_class_page_bursts({
        held = {{id = 1, ok = true}, {id = 2, ok = true}, {id = 3, ok = true}}, target = 1,
        open = function() return {ok = true} end,
        release = function(b)
            events[#events + 1] = "release:" .. tostring(b.id)
            if b.id == 3 then return {ok = false, error = "boom"} end
            return {ok = true}
        end,
    })
    check("align: failed release stops and keeps the burst held",
        res.ok == false and res.error == "release:boom" and #res.held == 3
        and res.released == 0 and res.opened == 0 and #events == 1)

    local calls = 0
    res = RACE.align_class_page_bursts({
        held = {}, target = 2,
        open = function()
            calls = calls + 1
            if calls == 1 then return {ok = true, id = 1} end
            return {ok = false, error = "burst-short:5/128"}
        end,
        release = function() return {ok = true} end,
    })
    check("align: failed open stops with the opened burst kept",
        res.ok == false and res.error == "open:burst-short:5/128" and #res.held == 1
        and res.opened == 1 and res.released == 0)

    -- shrink then grow across calls (release always runs before open inside one call
    -- because a call either shrinks or grows; verify the ordering contract)
    events = {}
    local held_now = {}
    res = RACE.align_class_page_bursts({
        held = {}, target = 2,
        open = function(i) events[#events + 1] = "open:" .. tostring(i); return {ok = true, id = i + 1} end,
        release = function(b) events[#events + 1] = "release:" .. tostring(b.id); return {ok = true} end,
    })
    held_now = res.held
    res = RACE.align_class_page_bursts({
        held = held_now, target = 3,
        open = function(i) events[#events + 1] = "open:" .. tostring(i); return {ok = true, id = i + 1} end,
        release = function(b) events[#events + 1] = "release:" .. tostring(b.id); return {ok = true} end,
    })
    check("align: grow after hold opens only the difference",
        res.ok == true and #res.held == 3 and res.opened == 1 and res.released == 0
        and events[1] == "open:0" and events[2] == "open:1" and events[3] == "open:2")
end

-- ---------------------------------------------------------------------------
-- 5. Burst runtime (open/release/align) with a fake rt/fs
-- ---------------------------------------------------------------------------
local function make_burst_env(opts)
    opts = opts or {}
    local env = {events = {}, sends = 0, now = 0, pkt_bad = 0, doms = nil, dom = nil,
        dom_index = 0, counter_queue = opts.counter_queue or {}, counter_reads = 0}
    env.rt = {
        now_ms = function() env.now = env.now + 10; return env.now end,
        close_handle = function(h)
            env.events[#env.events + 1] = string.format("close:0x%x", h)
        end,
    }
    local fs = {}
    fs.open_domain_session = function()
        if opts.no_dom then return nil end
        env.dom_index = env.dom_index + 1
        if opts.doms then env.dom = opts.doms[env.dom_index] else
            env.dom = {handle = 0x500, rootObj = 0x77}
        end
        return env.dom
    end
    fs.clone_object = function(session, obj)
        env.events[#env.events + 1] = string.format("clone:0x%x:0x%x", session, obj)
        if opts.clone_fail then return 0 end
        return (opts.root_copy or 0x600) + env.dom_index
    end
    fs.read_allocation_counters = function(root_session, pkt_buf)
        env.counter_reads = env.counter_reads + 1
        if opts.no_counters then return nil end
        if opts.counters_nil_after and env.counter_reads > opts.counters_nil_after then return nil end
        local v = table.remove(env.counter_queue, 1)
        if v == nil then return nil end
        if type(v) == "number" then return counters(v) end
        return v
    end
    fs.send_packet = function(session, pkt, pkt_buf, popts)
        env.sends = env.sends + 1
        local dom = env.dom or {handle = 0x500, rootObj = 0x77}
        if pkt ~= P.domain_packet(dom.rootObj, 400, "") then env.pkt_bad = env.pkt_bad + 1 end
        if not (popts and popts.domain == true and popts.data_size == 0) then env.pkt_bad = env.pkt_bad + 1 end
        if session ~= dom.handle then env.pkt_bad = env.pkt_bad + 1 end
        local i = env.sends
        if opts.transport_at and i == opts.transport_at then
            return {transport = 0x1234, result = 0, objects = {}, obj_count = 0}
        end
        if (opts.short_after and i > opts.short_after) or (opts.result_at and i == opts.result_at) then
            return {transport = 0, result = 0x123, objects = {}, obj_count = 0}
        end
        if opts.zero_id_at and i == opts.zero_id_at then
            return {transport = 0, result = 0, objects = {0}, obj_count = 1}
        end
        if opts.empty_at and i == opts.empty_at then
            return {transport = 0, result = 0, objects = {}, obj_count = 0}
        end
        return {transport = 0, result = 0, objects = {0x2000 + i}, obj_count = 1}
    end
    fs.close_domain_object_now = function(session, obj, pkt_buf)
        env.events[#env.events + 1] = string.format("close_obj:0x%x:0x%x", session, obj)
        return opts.close_rc or 0
    end
    env.fs = fs
    return env
end

do
    -- A: 128 objects, one page charged
    local env = make_burst_env({counter_queue = {100000, 100000 - 0x1000}})
    local burst = RACE.open_class_page_burst(env.rt, env.fs, 0x400, 0x900, "copy-class-page-1")
    check("burst: open ok", burst.ok == true and burst.error == nil)
    check("burst: 128 sends with exact cmd-400 domain packets",
        env.sends == 128 and env.pkt_bad == 0, env.pkt_bad)
    check("burst: 128 distinct objects collected",
        #burst.objects == 128 and burst.objects[1] == 0x2001 and burst.objects[128] == 0x2080)
    check("burst: charge is before-after counter 6",
        burst.charged == 0x1000 and #burst.failures == 0)
    check("burst: fields carried", burst.session == 0x500 and burst.rootObj == 0x77
        and burst.rootCopy == 0x601 and burst.label == "copy-class-page-1")

    -- release
    local rel = RACE.release_class_page_burst(env.rt, env.fs, burst, 0x900)
    check("release: ok with transport 0", rel.ok == true and rel.transport == 0 and rel.error == nil)
    check("release: owner close then rootCopy then session",
        env.events[#env.events - 2] == "close_obj:0x500:0x77"
        and env.events[#env.events - 1] == "close:0x601"
        and env.events[#env.events] == "close:0x500")
    check("release: burst marked not ok", burst.ok == false)
    local before_events = #env.events
    local rel2 = RACE.release_class_page_burst(env.rt, env.fs, burst, 0x900)
    check("release: second release is a no-op",
        rel2.ok == true and rel2.transport == 0 and #env.events == before_events)

    -- B: short burst releases partial objects
    env = make_burst_env({short_after = 49, counter_queue = {100000, 100000}})
    burst = RACE.open_class_page_burst(env.rt, env.fs, 0x400, 0x900, "b1")
    check("burst-short: error prefix and count",
        burst.ok == false and string.find(burst.error, "^burst%-short:49/128") ~= nil
        and string.find(burst.error, "#49:result=0x123") ~= nil, burst.error)
    check("burst-short: failures capped at 4",
        select(2, string.gsub(burst.error, "#%d+:", "")) == 4, burst.error)
    check("burst-short: partial burst released",
        env.events[#env.events - 2] == "close_obj:0x500:0x77"
        and env.events[#env.events - 1] == "close:0x601"
        and env.events[#env.events] == "close:0x500")

    -- C: transport failure counts as failure
    env = make_burst_env({transport_at = 3, counter_queue = {100000, 100000}})
    burst = RACE.open_class_page_burst(env.rt, env.fs, 0x400, 0x900, "b1")
    check("burst-short: transport failure counted",
        burst.ok == false and string.find(burst.error, "^burst%-short:127/128") ~= nil
        and string.find(burst.error, "#2:transport=0x1234") ~= nil, burst.error)

    -- D: zero object id counts as failure
    env = make_burst_env({zero_id_at = 1, counter_queue = {100000, 100000}})
    burst = RACE.open_class_page_burst(env.rt, env.fs, 0x400, 0x900, "b1")
    check("burst-short: zero object id counted",
        burst.ok == false and string.find(burst.error, "^burst%-short:127/128") ~= nil
        and string.find(burst.error, "#0:result=0x0 objects=1 id=0x0") ~= nil, burst.error)

    -- E: low charge rejected after full burst, released
    env = make_burst_env({counter_queue = {100000, 100000 - 0x800}})
    burst = RACE.open_class_page_burst(env.rt, env.fs, 0x400, 0x900, "b1")
    check("burst-charge: low charge error string",
        burst.ok == false and burst.error == "burst-charge:0x800-expected-0x1000", burst.error)
    check("burst-charge: released on rejection",
        env.events[#env.events - 2] == "close_obj:0x500:0x77"
        and env.events[#env.events] == "close:0x500")

    -- F: charge exactly 0x1000 accepted, missing after counters -> unavailable
    env = make_burst_env({counter_queue = {100000, 100000 - 0x1000}})
    burst = RACE.open_class_page_burst(env.rt, env.fs, 0x400, 0x900, "b1")
    check("burst-charge: 0x1000 accepted", burst.ok == true and burst.charged == 0x1000)
    env = make_burst_env({counters_nil_after = 1, counter_queue = {100000}})
    burst = RACE.open_class_page_burst(env.rt, env.fs, 0x400, 0x900, "b1")
    check("burst-charge: unavailable after reading",
        burst.ok == false and burst.error == "burst-charge:unavailable-expected-0x1000", burst.error)

    -- G: session / clone failures
    env = make_burst_env({no_dom = true})
    burst = RACE.open_class_page_burst(env.rt, env.fs, 0x400, 0x900, "b1")
    check("burst: no domain session", burst.ok == false and burst.error == "open-fsp-srv")
    env = make_burst_env({clone_fail = true})
    burst = RACE.open_class_page_burst(env.rt, env.fs, 0x400, 0x900, "b1")
    check("burst: clone failure closes session",
        burst.ok == false and burst.error == "copy-root"
        and env.events[#env.events] == "close:0x500")
    env = make_burst_env({no_counters = true})
    burst = RACE.open_class_page_burst(env.rt, env.fs, 0x400, 0x900, "b1")
    check("burst: missing before counters cleans up",
        burst.ok == false and burst.error == "counters-unavailable-before"
        and env.events[#env.events - 1] == "close:0x601"
        and env.events[#env.events] == "close:0x500")

    -- H: release_class_page_bursts reverse order, transports, clears list
    env = make_burst_env({})
    local bursts = {}
    for i = 1, 3 do
        bursts[i] = {ok = true, session = 0x500 + i, rootObj = 0x70 + i, rootCopy = 0x600 + i}
    end
    local r = RACE.release_class_page_bursts(env.rt, env.fs, bursts, 0x900)
    check("releases: reverse order (last opened first)",
        env.events[1] == "close_obj:0x503:0x73" and env.events[2] == "close:0x603"
        and env.events[3] == "close:0x503"
        and env.events[4] == "close_obj:0x502:0x72" and env.events[7] == "close_obj:0x501:0x71")
    check("releases: count, transports, list cleared",
        r.released == 3 and #r.transports == 3 and r.transports[1] == 0 and #bursts == 0)
    r = RACE.release_class_page_bursts(env.rt, env.fs, nil, 0x900)
    check("releases: nil list is a no-op", r.released == 0 and #r.transports == 0)

    -- release transport error is reported but handles still close
    env = make_burst_env({close_rc = 0x55})
    local b1 = {ok = true, session = 0x500, rootObj = 0x77, rootCopy = 0x601}
    local rel3 = RACE.release_class_page_burst(env.rt, env.fs, b1, 0x900)
    check("release: transport error surfaced",
        rel3.ok == true and rel3.transport == 0x55 and b1.ok == false
        and env.events[#env.events] == "close:0x500")
end

-- ---------------------------------------------------------------------------
-- 6. align_held_class_page_bursts (runtime + log format)
-- ---------------------------------------------------------------------------
do
    local env = make_burst_env({
        doms = {{handle = 0x500, rootObj = 0x77}, {handle = 0x501, rootObj = 0x78}},
        counter_queue = {100000, 95904, 95904, 91808},
    })
    local setup = {handles = {rootSession = 0x400}, pktBuf = 0x900}
    local logs = {}
    local aligned = RACE.align_held_class_page_bursts(env.rt, env.fs, setup, {}, {},
        2, "copy-class-page-", function(msg) logs[#logs + 1] = msg end)
    check("align-rt: ok with two held pages",
        aligned.ok == true and #aligned.held == 2 and aligned.opened == 2 and aligned.released == 0)
    check("align-rt: 256 sends, packets exact", env.sends == 256 and env.pkt_bad == 0)
    check("align-rt: charged_total = 0x2000", aligned.charged_total == 0x2000)
    check("align-rt: labels numbered from 1",
        aligned.held[1].label == "copy-class-page-1" and aligned.held[2].label == "copy-class-page-2")
    check("align-rt: log line format",
        logs[1] == "CLASS PAGE: target=2 held=2 opened=2 released=0 charged=[0x1000,0x1000] ms=10",
        logs[1])

    local rel = RACE.release_class_page_bursts(env.rt, env.fs, aligned.held, setup.pktBuf)
    check("align-rt: released last-first",
        rel.released == 2 and rel.transports[1] == 0 and rel.transports[2] == 0
        and env.events[#env.events - 5] == "close_obj:0x501:0x78"
        and env.events[#env.events - 2] == "close_obj:0x500:0x77")

    local env2 = make_burst_env({no_dom = true})
    local logs2 = {}
    local a2 = RACE.align_held_class_page_bursts(env2.rt, env2.fs, setup, {}, {},
        1, "copy-class-page-", function(msg) logs2[#logs2 + 1] = msg end)
    check("align-rt: open failure refuses copy phase",
        a2.ok == false and a2.error == "open:open-fsp-srv" and #a2.held == 0)
    check("align-rt: refusal log line",
        logs2[1] == "CLASS PAGE: refusing the copy phase, open:open-fsp-srv · held=0", logs2[1])
end

-- ---------------------------------------------------------------------------
-- 7. analyze_pin_wave (stubbed parse_response / read_logical_result)
-- ---------------------------------------------------------------------------
do
    local orig_parse = P.parse_response
    local orig_read  = RACE.read_logical_result

    local function run_analyze(env)
        P.parse_response = function(bytes, popts)
            return env.parse_map[bytes] or {result = 0xFFFFFFFF, moves = {}, copies = {}}
        end
        RACE.read_logical_result = function(rt, w, li) return w.res[li] end
        local ok, res = pcall(RACE.analyze_pin_wave, env.rt, env.fs, env.setup, env.config,
            {created = 3, joined = 3, done = 3, signalResult = 0}, env.group, env.state)
        P.parse_response = orig_parse
        RACE.read_logical_result = orig_read
        if not ok then error(res) end
        return res
    end

    local function make_env_o(opts)
        opts = opts or {}
        local env = {closed = {}, rd_map = {}, parse_map = {}}
        env.rt = {
            rd = function(addr, n) return env.rd_map[addr] or "" end,
            close_handle = function(h) env.closed[#env.closed + 1] = h end,
        }
        local workers = {}
        for i = 1, 13 do
            workers[i] = {base = 0x1000 * i, send_li = opts.send_li or 5, proof = {}, res = {}}
        end
        env.setup = {
            waveData = {workers = workers, roleDirect = opts.role_direct or {},
                pinLogicalIdx = opts.pin_li or 10, clearLogicalIdx = opts.clear_li or 14,
                preLogicalIdx = opts.pre_li or 18},
            REQ = {[1] = 1, [7] = 7},
            pinPkt = 20, clearPkt = 21, prePkt = 22,
            handles = {rootSession = 30, pinHandle = 0},
            pktBuf = 31,
        }
        env.workers = workers
        env.fs = {read_allocation_counters = function(rs, pb) return opts.after_stats end}
        env.group = {before = opts.before, held = opts.held, reserved = 59}
        env.state = {pinHandle = 0}
        env.config = opts.config or new_pin_cfg(7440)
        return env
    end

    local function wire_defaults(env, o)
        o = o or {}
        env.rd_map[20] = "pin_tok"
        env.rd_map[21] = "clear_tok"
        env.rd_map[22] = "pre_tok"
        env.rd_map[1] = "req1_tok"
        env.rd_map[7] = "req7_tok"
        local pre_vals = {}
        for i = 1, 16 do pre_vals[i] = 0 end
        pre_vals[6] = o.pre6 or 0
        local parts = {}
        for i = 1, 16 do parts[i] = P.u64s(pre_vals[i]) end
        local pre_data = table.concat(parts)
        env.parse_map["pin_tok"] = o.pin_reply or {result = 0, moves = {0xABC}, copies = {}}
        env.parse_map["clear_tok"] = {result = o.clear_result or 0}
        env.parse_map["pre_tok"] = {result = o.pre_result or 0, data = pre_data}
        env.parse_map["req1_tok"] = {result = o.commit_result or 0}
        env.parse_map["req7_tok"] = {result = o.canary_result or 0, data = P.u32s(o.canary_type or 1)}
        local w1, w7, w10 = env.workers[1], env.workers[7], env.workers[10]
        local sl = env.workers[1].send_li
        w1.res[sl] = o.commit_send or 0
        w1.res[sl - 1] = 100; w1.res[sl + 1] = 130
        w7.res[sl] = o.canary_send or 0
        w7.res[sl - 1] = o.canary_start or 200; w7.res[sl + 1] = o.canary_end or 260
        local pli = env.setup.waveData.pinLogicalIdx
        w10.res[sl] = o.release_send or 0
        w10.res[pli] = o.pin_send or 0
        w10.res[env.setup.waveData.clearLogicalIdx] = o.clear_send or 0
        w10.res[env.setup.waveData.preLogicalIdx] = o.pre_send or 0
        w10.res[pli - 1] = o.pin_start or 250; w10.res[pli + 1] = o.pin_end or 255
    end

    -- qualified
    local env = make_env_o({before = counters(100000), held = counters(87728),
        after_stats = counters(100000 - 7440)})
    wire_defaults(env, {pre6 = 77968})
    local a = run_analyze(env)
    check("analyze: qualified shape/window/cost/restored",
        a.pinShapeOk == true and a.pinWindowOk == true and a.pinCostOk == true
        and a.restored == true and a.pinFirstWaveQualified == true, table.concat(a.rejections or {}, ","))
    check("analyze: handle installed from pin reply",
        a.pinHandle == 0xABC and env.state.pinHandle == 0xABC and env.setup.handles.pinHandle == 0xABC)
    check("analyze: results and bytes",
        a.commitResult == 0 and a.canaryResult == 0 and a.canaryType == 1
        and a.clearResult == 0 and a.preResult == 0 and a.releaseWasSent == true
        and a.transportOk == 3 and a.persistentBytes == 7440 and a.expectedBytes == 7440)
    check("analyze: preReleaseUsed from held[6]-pre[6]",
        a.preReleaseUsed == 87728 - 77968 and a.counterVector.pre[6] == 77968
        and a.counterVector.after[6] == 100000 - 7440 and #a.rejections == 0)

    -- window failure
    env = make_env_o({before = counters(100000), held = counters(87728),
        after_stats = counters(100000 - 7440)})
    wire_defaults(env, {pre6 = 77968, pin_start = 300, pin_end = 305})
    a = run_analyze(env)
    check("analyze: pin window failure rejects",
        a.pinWindowOk == false and a.pinShapeOk == true and a.pinFirstWaveQualified == false
        and contains(a.rejections, "pin-window"))
    check("analyze: handle still installed on window-only failure", a.pinHandle == 0xABC)

    -- shape failure closes reply handles
    env = make_env_o({before = counters(100000), held = counters(87728),
        after_stats = counters(100000 - 7440)})
    wire_defaults(env, {pre6 = 77968, pin_reply = {result = 0, moves = {0xABC, 0xDEF}, copies = {0x111}}})
    a = run_analyze(env)
    check("analyze: shape failure rejects and closes handles",
        a.pinShapeOk == false and a.pinFirstWaveQualified == false
        and a.pinHandle == 0 and env.state.pinHandle == 0 and env.setup.handles.pinHandle == 0
        and contains(env.closed, 0xABC) and contains(env.closed, 0xDEF) and contains(env.closed, 0x111)
        and contains(a.rejections, "pin-shape"))

    -- pin reply nonzero result is shape failure
    env = make_env_o({before = counters(100000), held = counters(87728),
        after_stats = counters(100000 - 7440)})
    wire_defaults(env, {pre6 = 77968, pin_reply = {result = 0x123, moves = {}, copies = {}}})
    a = run_analyze(env)
    check("analyze: nonzero pin reply rejects", a.pinShapeOk == false and a.pinHandle == 0)

    -- two-step cost learning
    local cfg = new_pin_cfg(7440)
    env = make_env_o({before = counters(100000), held = counters(87728),
        after_stats = counters(100000 - 8000), config = cfg})
    wire_defaults(env, {pre6 = 77968})
    a = run_analyze(env)
    check("analyze: first different pin cost is pending",
        a.pinCostOk == false and a.pinCost.pending == true and a.restored == false
        and a.pinFirstWaveQualified == false and contains(a.rejections, "pin-cost(pending)")
        and cfg.PINNING_ALLOCATION_BYTES == 7440)
    env.state.pinHandle = 0
    env.setup.handles.pinHandle = 0
    a = run_analyze(env)
    check("analyze: second identical cost learns and qualifies",
        a.pinCostOk == true and a.pinCost.learned == true and a.expectedBytes == 8000
        and a.restored == true and a.pinFirstWaveQualified == true
        and cfg.PINNING_ALLOCATION_BYTES == 8000 and cfg.PINNING_COST_LOCKED == true)

    -- commit / canary / clear / pre failures
    env = make_env_o({before = counters(100000), held = counters(87728),
        after_stats = counters(100000 - 7440)})
    wire_defaults(env, {pre6 = 77968, commit_result = 0x55})
    a = run_analyze(env)
    check("analyze: commit failure recorded",
        a.commitResult == 0x55 and contains(a.rejections, "commit"))
    env = make_env_o({before = counters(100000), held = counters(87728),
        after_stats = counters(100000 - 7440)})
    wire_defaults(env, {pre6 = 77968, canary_type = 0})
    a = run_analyze(env)
    check("analyze: canary type mismatch recorded",
        a.canaryType == 0 and contains(a.rejections, "canary"))
    env = make_env_o({before = counters(100000), held = counters(87728),
        after_stats = counters(100000 - 7440)})
    wire_defaults(env, {pre6 = 77968, clear_result = 0x77, pre_result = 0x88})
    a = run_analyze(env)
    check("analyze: clear/pre failures recorded",
        contains(a.rejections, "clear") and contains(a.rejections, "pre"))
end

-- ---------------------------------------------------------------------------
-- 8. run_pin_mini_phase loop (stubbed wave primitives)
-- ---------------------------------------------------------------------------
do
    local orig_reset  = RACE.reset_wave_state
    local orig_conf   = RACE.configure_payload
    local orig_exec   = RACE.execute_wave
    local orig_anal   = RACE.analyze_pin_wave

    local function run_phase(script, cfg_over)
        local env = {closed = {}, wr = {}, wr_u32 = {}, groups_closed = {}, exec_roles = {},
            logs = {}, now = 0, wave = 0}
        local rt = {
            now_ms = function() env.now = env.now + 5; return env.now end,
            wr = function(addr, s) env.wr[#env.wr + 1] = {addr = addr, s = s} end,
            wr_u32 = function(addr, v) env.wr_u32[#env.wr_u32 + 1] = {addr = addr, v = v} end,
            close_handle = function(h) env.closed[#env.closed + 1] = h end,
        }
        local setup = {
            handles = {savedHandle = 1, rootSession = 2, triggerHandle = 3, pinHandle = 0},
            dirtyFilePath = "dirty", pktBuf = 4,
            REQ = {[10] = 100},
            gates = {groupSessionSlot = 10, triggerHandleSlot = 11},
            pinPkt = 20, pinStr200 = "P200", pinStr1009 = "P1009",
            waveData = {pinLogicalIdx = 1, clearLogicalIdx = 2, preLogicalIdx = 3},
            waveData_workers = nil,
        }
        local fs = {
            write_dirty_data = function() return true end,
            open_reservation_group = function(rs, pb, count)
                env.groups_opened = (env.groups_opened or 0) + 1
                return {ok = true, session = 0x500 + env.groups_opened, outer = 0x600 + env.groups_opened,
                    before = counters(100000), held = counters(87728), reserved = count}
            end,
            close_reservation_group = function(group, outer_open, pb)
                env.groups_closed[#env.groups_closed + 1] = {outer_open = outer_open,
                    session = group and group.session}
            end,
        }
        local state = {pinHandle = 0, workerStateSafe = true, pinFirstWaveQualified = false}
        local config = {
            DIRTY_FILE_SIZE = 0x700000, PIN_WORKER_ROLES = {0, 6, 9},
            MAX_PIN_WAVES = 5, PIN_FROZEN_WAVE_REPEATS = 2,
            PINNING_ALLOCATION_BYTES = 7440, HEAP_JITTER_BYTES = 192,
            PIN_COST_PRIOR = 7440, MAX_PLAUSIBLE_PIN_BYTES = 0x100000,
        }
        if cfg_over then for k, v in pairs(cfg_over) do config[k] = v end end
        RACE.reset_wave_state = function() end
        RACE.configure_payload = function() return true end
        RACE.execute_wave = function(rt2, setup2, roles)
            env.exec_roles[#env.exec_roles + 1] = roles
            local step = script[env.wave + 1] or {}
            if step.workers_fail then
                return {created = step.created or 2, joined = step.joined or 0, done = 0,
                    workerStateSafe = step.safe ~= false, signalResult = 0}
            end
            return {created = #roles, started = #roles, done = #roles, joined = #roles,
                workerStateSafe = true, signalResult = 0,
                timing = {create = 11, settle = 22, sleep30 = 33, poll = 44, join = 55}}
        end
        RACE.analyze_pin_wave = function(rt2, fs2, setup2, config2, wave, group, state2)
            env.wave = env.wave + 1
            local step = script[env.wave]
            if step.on_analyze then step.on_analyze(state2, setup2, config2) end
            if step.pinHandle ~= nil then
                state2.pinHandle = step.pinHandle
                setup2.handles.pinHandle = step.pinHandle
            end
            return step.result
        end
        local ok, res = pcall(RACE.run_pin_mini_phase, rt, fs, setup, config, state,
            "dirtybuf", "dirtypkt", function(msg) env.logs[#env.logs + 1] = msg end, nil)
        RACE.reset_wave_state = orig_reset
        RACE.configure_payload = orig_conf
        RACE.execute_wave = orig_exec
        RACE.analyze_pin_wave = orig_anal
        if not ok then error(res) end
        env.result, env.state, env.setup, env.config, env.rt = res, state, setup, config, rt
        return env
    end

    local function qual_result(bytes, exp)
        return {pinHandle = 0xABC, pinFirstWaveQualified = true, pinShapeOk = true,
            pinWindowOk = true, pinCostOk = true, pinCost = {learned = false, ok = true},
            expectedBytes = exp or 7440, restored = true, persistentBytes = bytes or 7440,
            commitResult = 0, canaryResult = 0, canaryType = 1, clearResult = 0, preResult = 0,
            preReleaseUsed = 9760, releaseWasSent = true, transportOk = 3,
            counterVector = {before = counters(100000), held = counters(87728),
                pre = counters(77968), after = counters(92560)},
            rejections = {}}
    end

    local function unqual_result(key_seed, extra)
        local r = {pinHandle = 0xABC, pinFirstWaveQualified = false, pinShapeOk = true,
            pinWindowOk = false, pinCostOk = true, pinCost = {learned = false, ok = true},
            expectedBytes = 7440, restored = true, persistentBytes = 7440,
            commitResult = 0, canaryResult = 0, canaryType = 1, clearResult = 0, preResult = 0,
            preReleaseUsed = 9760, releaseWasSent = true, transportOk = 3,
            counterVector = {before = counters(100000 + key_seed), held = counters(87728),
                pre = counters(77968), after = counters(92560)},
            rejections = {"pin-window"}}
        if extra then for k, v in pairs(extra) do r[k] = v end end
        return r
    end

    -- P1: first wave qualifies
    local env = run_phase({{result = qual_result(7440, 7440), pinHandle = 0xABC}})
    check("pin-phase: one wave qualifies",
        env.result.ok == true and env.result.pinWaves == 1 and env.result.pinHandle == 0xABC
        and env.state.pinHandle == 0xABC and env.setup.handles.pinHandle == 0xABC
        and env.state.pinFirstWaveQualified == true and env.result.failureReason == nil)
    check("pin-phase: 3-worker subset {1,7,10} launched",
        #env.exec_roles == 1 and #env.exec_roles[1] == 3
        and env.exec_roles[1][1] == 1 and env.exec_roles[1][2] == 7 and env.exec_roles[1][3] == 10)
    local pin_wr, req10_wr = nil, nil
    for _, w in ipairs(env.wr) do
        if w.addr == 20 then pin_wr = w end
        if w.addr == 100 then req10_wr = w end
    end
    check("pin-phase: pin packet set to cmd 200 string and REQ[10] rewritten",
        pin_wr ~= nil and pin_wr.s == "P200" and req10_wr ~= nil and #req10_wr.s == 256)
    check("pin-phase: reservation group closed with outer released",
        #env.groups_closed == 1 and env.groups_closed[1].outer_open == false)
    check("pin-phase: logs wave and summary",
        env.logs[1] ~= nil and string.find(env.logs[1], "^PIN wave 1/5 qual=true") ~= nil
        and string.find(env.logs[#env.logs], "^PIN: qualified waves=1 handle=0xabc") ~= nil,
        env.logs[#env.logs])

    -- P2: frozen heap state stops after PIN_FROZEN_WAVE_REPEATS (2) repeats
    -- (first unqualified key sets the baseline, then two identical repeats = 3 waves)
    env = run_phase({
        {result = unqual_result(0), pinHandle = 0xABC},
        {result = unqual_result(0), pinHandle = 0xABC},
        {result = unqual_result(0), pinHandle = 0xABC},
        {result = unqual_result(0), pinHandle = 0xABC},
    })
    check("pin-phase: identical unqualified states trigger pin-state-frozen",
        env.result.ok == false and env.result.failureReason == "pin-state-frozen"
        and env.result.pinWaves == 3 and env.wave == 3)
    check("pin-phase: frozen guard closes unqualified pin handle",
        env.state.pinHandle == 0 and env.setup.handles.pinHandle == 0
        and contains(env.closed, 0xABC) and env.state.pinFirstWaveQualified == false)
    check("pin-phase: frozen log line present",
        string.find(env.logs[#env.logs - 1] or "", "PIN: this wave left the heap counters") ~= nil
        and string.find(env.logs[#env.logs] or "", "failure=pin%-state%-frozen") ~= nil,
        tostring(env.logs[#env.logs]))

    -- P3: changing states do not freeze; third wave qualifies
    env = run_phase({
        {result = unqual_result(0), pinHandle = 0xABC},
        {result = unqual_result(1), pinHandle = 0xABC},
        {result = qual_result(7440, 7440), pinHandle = 0xABC},
    })
    check("pin-phase: changing state resets the frozen counter",
        env.result.ok == true and env.result.pinWaves == 3 and env.wave == 3
        and env.state.pinHandle == 0xABC)

    -- P4: commit failure stops immediately
    env = run_phase({{result = unqual_result(0, {commitResult = 0x123}), pinHandle = 0xABC}})
    check("pin-phase: commit failure stops",
        env.result.ok == false and env.result.failureReason == "commit-not-confirmed"
        and env.result.pinWaves == 1 and env.state.pinHandle == 0
        and contains(env.closed, 0xABC))

    -- P5: worker start failure closes the group with outer still open
    env = run_phase({{workers_fail = true, created = 2, joined = 0, safe = false}})
    check("pin-phase: worker failure reported",
        env.result.ok == false and env.result.failureReason == "worker-start-failed"
        and env.result.pinWaves == 0 and #env.groups_closed == 1
        and env.groups_closed[1].outer_open == true)
    env = run_phase({{workers_fail = true, created = 3, joined = 2, safe = true}})
    check("pin-phase: join failure marks worker state unsafe",
        env.result.ok == false and env.result.failureReason == "worker-join-failed"
        and env.result.workerStateSafe == false and env.result.pinWaves == 0)

    -- P6: MAX_PIN_WAVES exhaustion
    env = run_phase({
        {result = unqual_result(0), pinHandle = 0xABC},
        {result = unqual_result(1), pinHandle = 0xABC},
        {result = unqual_result(2), pinHandle = 0xABC},
        {result = unqual_result(3), pinHandle = 0xABC},
        {result = unqual_result(4), pinHandle = 0xABC},
        {result = unqual_result(5), pinHandle = 0xABC},
    })
    check("pin-phase: stops at MAX_PIN_WAVES with pin-not-qualified",
        env.result.ok == false and env.result.failureReason == "pin-not-qualified"
        and env.result.pinWaves == 5 and env.wave == 5 and env.state.pinHandle == 0)

    -- P7: learned cost exports the reference for carry-over
    _G.S2_PIN_COST_REFERENCE = nil
    env = run_phase({{result = (function()
        local r = qual_result(8224, 8224)
        r.pinCost = {learned = true, ok = true}
        return r
    end)(), pinHandle = 0xABC, on_analyze = function(state2, setup2, config2)
        config2.PINNING_ALLOCATION_BYTES = 8224
        config2.PINNING_COST_LOCKED = true
    end}})
    check("pin-phase: learned cost stored in _G.S2_PIN_COST_REFERENCE",
        env.result.ok == true and _G.S2_PIN_COST_REFERENCE == 8224)
    _G.S2_PIN_COST_REFERENCE = nil

    -- P8: should_stop aborts before a wave
    local stopped = RACE.run_pin_mini_phase(
        {now_ms = function() return 0 end, close_handle = function() end},
        {write_dirty_data = function() return true end},
        {handles = {pinHandle = 0}}, {}, {pinHandle = 0, workerStateSafe = true},
        "b", "p", nil, function() return true end)
    check("pin-phase: should_stop aborts with stopped-by-user",
        stopped.ok == false and stopped.failureReason == "stopped-by-user" and stopped.pinWaves == 0)
end

-- ---------------------------------------------------------------------------
-- 9. create_config schedule + default-off gates
-- ---------------------------------------------------------------------------
do
    local save_det = _G.S2_DET_WAVE
    local save_sched = _G.S2_BURST_PAGE_SCHEDULE
    local save_ref = _G.S2_PIN_COST_REFERENCE
    local save_prior = _G.S2_PIN_PRIOR_BYTES
    _G.S2_DET_WAVE = nil
    _G.S2_BURST_PAGE_SCHEDULE = nil
    _G.S2_PIN_COST_REFERENCE = nil
    _G.S2_PIN_PRIOR_BYTES = nil

    local cfg = RACE.create_config(1)
    check("config: DET_WAVE off by default", cfg.DET_WAVE == false)
    check("config: v1.1.0 dynamic pin learning untouched (nil)",
        cfg.PINNING_ALLOCATION_BYTES == nil and cfg.PINNING_COST_LOCKED == false)
    check("config: schedule defaults [0..5], attempt 1 -> 0 pages",
        #cfg.BURST_PAGE_SCHEDULE == 6 and cfg.BURST_PAGE_SCHEDULE[1] == 0
        and cfg.BURST_PAGE_SCHEDULE[6] == 5 and cfg.CLASS_PAGE_BURST_PAGES == 0)
    check("config: det constants present",
        cfg.MAX_PIN_WAVES == 5 and cfg.PIN_FROZEN_WAVE_REPEATS == 2
        and cfg.MAX_PLAUSIBLE_PIN_BYTES == 0x100000
        and #cfg.PIN_WORKER_ROLES == 3 and cfg.PIN_WORKER_ROLES[1] == 0
        and cfg.PIN_WORKER_ROLES[2] == 6 and cfg.PIN_WORKER_ROLES[3] == 9)

    _G.S2_DET_WAVE = true
    cfg = RACE.create_config(1)
    check("config: det on, prior 7440, unlocked by default",
        cfg.DET_WAVE == true and cfg.PINNING_ALLOCATION_BYTES == 7440
        and cfg.PINNING_COST_LOCKED == false and cfg.PINNING_COST_CANDIDATE == 0
        and cfg.CLASS_PAGE_BURST_PAGES == 0)
    check("config: attempt 2 -> 1 page", RACE.create_config(2).CLASS_PAGE_BURST_PAGES == 1)
    check("config: attempt 6 -> 5 pages", RACE.create_config(6).CLASS_PAGE_BURST_PAGES == 5)
    check("config: attempt 7 wraps -> 0 pages", RACE.create_config(7).CLASS_PAGE_BURST_PAGES == 0)

    _G.S2_BURST_PAGE_SCHEDULE = {1, 2, 3}
    check("config: override schedule attempt 1 -> 1", RACE.create_config(1).CLASS_PAGE_BURST_PAGES == 1)
    check("config: override schedule attempt 3 -> 3", RACE.create_config(3).CLASS_PAGE_BURST_PAGES == 3)
    check("config: override schedule attempt 4 wraps -> 1", RACE.create_config(4).CLASS_PAGE_BURST_PAGES == 1)
    check("config: attempt 0 clamps to first entry", RACE.create_config(0).CLASS_PAGE_BURST_PAGES == 1)

    _G.S2_BURST_PAGE_SCHEDULE = {1, 2.5, -1, 0, 3}
    check("config: non-integer entry -> 0 pages", RACE.create_config(2).CLASS_PAGE_BURST_PAGES == 0)
    check("config: negative entry -> 0 pages", RACE.create_config(3).CLASS_PAGE_BURST_PAGES == 0)
    check("config: zero entry -> 0 pages", RACE.create_config(4).CLASS_PAGE_BURST_PAGES == 0)
    check("config: valid entry after invalid -> 3 pages", RACE.create_config(5).CLASS_PAGE_BURST_PAGES == 3)

    _G.S2_BURST_PAGE_SCHEDULE = nil
    _G.S2_PIN_COST_REFERENCE = 8224
    cfg = RACE.create_config(1)
    check("config: valid reference is used and locked",
        cfg.PINNING_ALLOCATION_BYTES == 8224 and cfg.PINNING_COST_LOCKED == true)

    _G.S2_PIN_COST_REFERENCE = 0x200000
    cfg = RACE.create_config(1)
    check("config: implausible reference ignored, prior unlocked",
        cfg.PINNING_ALLOCATION_BYTES == 7440 and cfg.PINNING_COST_LOCKED == false)

    _G.S2_PIN_COST_REFERENCE = nil
    _G.S2_PIN_PRIOR_BYTES = 7000
    cfg = RACE.create_config(1)
    check("config: prior override honored", cfg.PINNING_ALLOCATION_BYTES == 7000
        and cfg.PINNING_COST_LOCKED == false)

    _G.S2_PIN_PRIOR_BYTES = nil
    _G.S2_DET_WAVE = false
    cfg = RACE.create_config(1)
    check("config: explicit false keeps det off",
        cfg.DET_WAVE == false and cfg.PINNING_ALLOCATION_BYTES == nil)

    _G.S2_DET_WAVE = save_det
    _G.S2_BURST_PAGE_SCHEDULE = save_sched
    _G.S2_PIN_COST_REFERENCE = save_ref
    _G.S2_PIN_PRIOR_BYTES = save_prior
end

-- ---------------------------------------------------------------------------
-- 10. Phase 2.3: create_config DET_SHOT (default-off; rung ladder; rung override)
-- ---------------------------------------------------------------------------
do
    local save_det = _G.S2_DET_WAVE
    local save_rung = _G.S2_SHOT_RUNG
    _G.S2_DET_WAVE = nil
    _G.S2_SHOT_RUNG = nil
    local off = RACE.create_config(1)
    check("det-shot: off by default", off.DET_SHOT == false and off.MARKER_OFFSET == 0x2340
        and off.PAYLOAD_BYTES == nil and off.WORKER_IDS == nil
        and off.WINDOW_MINIMUM_CACHE_HELD == 0x2600 and off.FIELD_MINIMUM_CACHE_HELD == 0x2600
        and #off.overlapRoles == 10 and #off.guardDelays == 2 and off.guardDelays[2] == 150000
        and off.ALIAS_READBACK_SLOTS == nil)

    _G.S2_DET_WAVE = true
    local c0 = RACE.create_config(1)
    check("det-shot: det on builds rung 0 by default", c0.DET_SHOT == true and c0.SHOT_RUNG == 0
        and c0.MARKER_OFFSET == 0x670 and c0.PAYLOAD_BYTES == 0x1000)
    check("det-shot: rung 0 roles", c0.FRAGMENT_ROLES[1] == 2 and #c0.FRAGMENT_ROLES == 1
        and #c0.SPARE_PATH_ROLES == 0
        and #c0.GUARD_ROLES == 4 and c0.GUARD_ROLES[1] == 7 and c0.GUARD_ROLES[2] == 8
        and c0.GUARD_ROLES[3] == 10 and c0.GUARD_ROLES[4] == 11)
    local wr0, wi0 = c0.workerRoles, c0.WORKER_IDS
    check("det-shot: rung 0 workerRoles", #wr0 == 10 and wr0[1] == 0 and wr0[2] == 1
        and wr0[3] == 2 and wr0[4] == 6 and wr0[5] == 9 and wr0[10] == 12, #wr0)
    check("det-shot: rung 0 WORKER_IDS are +1", #wi0 == 10 and wi0[1] == 1 and wi0[2] == 2
        and wi0[3] == 3 and wi0[4] == 7 and wi0[5] == 10 and wi0[10] == 13)
    check("det-shot: rung 0 guard delays",
        c0.guardDelays[1] == 100000 and c0.guardDelays[2] == 150000
        and c0.guardDelays[3] == 200000 and c0.guardDelays[4] == 250000)
    check("det-shot: rung 0 overlap lists",
        #c0.throughRoles == 2 and c0.throughRoles[1] == "commit" and c0.throughRoles[2] == "frag0"
        and #c0.heldRoles == 5 and c0.heldRoles[1] == "canary" and c0.heldRoles[2] == "filler0"
        and c0.heldRoles[3] == "filler1" and c0.heldRoles[4] == "guard0" and c0.heldRoles[5] == "guard1"
        and #c0.overlapRoles == 7)
    check("det-shot: rung 0 protected roles",
        #c0.PROTECTED_ROLES == 7 and contains(c0.PROTECTED_ROLES, 0) and contains(c0.PROTECTED_ROLES, 2)
        and contains(c0.PROTECTED_ROLES, 6) and contains(c0.PROTECTED_ROLES, 7)
        and contains(c0.PROTECTED_ROLES, 8) and contains(c0.PROTECTED_ROLES, 10)
        and contains(c0.PROTECTED_ROLES, 11)
        and not contains(c0.PROTECTED_ROLES, 1) and not contains(c0.PROTECTED_ROLES, 9)
        and not contains(c0.PROTECTED_ROLES, 12))
    check("det-shot: rung 0 thresholds", c0.ALIAS_READBACK_SLOTS == 2
        and c0.WINDOW_MINIMUM_CACHE_HELD == 0x600 and c0.FIELD_MINIMUM_CACHE_HELD == 0x600
        and c0.EXPECTED_COPY_TRIGGER == 0x2eec02 and c0.MAX_COPY_WAVES_PER_STEP == 3
        and c0.SHOT ~= nil and #c0.SHOT.ladder == 2)

    _G.S2_SHOT_RUNG = 1
    local c1 = RACE.create_config(1)
    check("det-shot: rung 1 aim/payload", c1.DET_SHOT == true and c1.SHOT_RUNG == 1
        and c1.MARKER_OFFSET == 0x1670 and c1.PAYLOAD_BYTES == 0x1800)
    check("det-shot: rung 1 roles", #c1.FRAGMENT_ROLES == 2 and c1.FRAGMENT_ROLES[1] == 2
        and c1.FRAGMENT_ROLES[2] == 3 and #c1.WORKER_IDS == 11 and #c1.overlapRoles == 8
        and #c1.PROTECTED_ROLES == 8 and c1.WORKER_IDS[4] == 4 and c1.workerRoles[4] == 3)
    check("det-shot: rung 1 keeps 4 guards", #c1.GUARD_ROLES == 4 and c1.GUARD_ROLES[4] == 11
        and #c1.guardDelays == 4)

    _G.S2_SHOT_RUNG = 99
    check("det-shot: rung clamps high to last", RACE.create_config(1).SHOT_RUNG == 1
        and RACE.create_config(1).MARKER_OFFSET == 0x1670)
    _G.S2_SHOT_RUNG = -5
    check("det-shot: rung clamps low to 0", RACE.create_config(1).SHOT_RUNG == 0
        and RACE.create_config(1).MARKER_OFFSET == 0x670)
    _G.S2_SHOT_RUNG = 1.5
    check("det-shot: non-integer rung ignored", RACE.create_config(1).SHOT_RUNG == 0)

    _G.S2_SHOT_RUNG = nil
    _G.S2_DET_WAVE = false
    check("det-shot: explicit false keeps shot off", RACE.create_config(1).DET_SHOT == false)
    _G.S2_DET_WAVE = save_det
    _G.S2_SHOT_RUNG = save_rung
end

-- ---------------------------------------------------------------------------
-- 11. Phase 2.3: configure_payload DET_SHOT (pad to PAYLOAD_BYTES; FRAGMENT_ROLES)
-- ---------------------------------------------------------------------------
do
    local function make_env()
        local env = {mem = {}}
        env.rt = {
            wr = function(addr, s) env.mem[addr] = s end,
            memset = function(addr, v, n) env.mem[addr] = string.rep(string.char(v), n) end,
        }
        local setup = {triggerBuf = 0x1000,
            fragmentBufs = {0x2000, 0x3000, 0x4000, 0x5000},
            REQ = {}, reqStrs = {}}
        for i = 1, 13 do setup.REQ[i] = 0xA000 + i; env.mem[0xA000 + i] = "orig" .. i end
        return env, setup
    end
    local save_det = _G.S2_DET_WAVE
    local save_rung = _G.S2_SHOT_RUNG
    _G.S2_DET_WAVE = true
    _G.S2_SHOT_RUNG = 0
    local cfg0 = RACE.create_config(1)
    local env, setup = make_env()
    local ok = RACE.configure_payload(env.rt, setup, cfg0, "")
    local t0 = env.mem[0x1000]
    local f0 = env.mem[0x2000]
    check("payload-det: rung0 ok", ok == true)
    check("payload-det: rung0 trigger piece is one slot", #t0 == 0x800 and #f0 == 0x800, #t0)
    check("payload-det: rung0 starts with /..\\", string.sub(t0, 1, 4) == "/..\\")
    check("payload-det: rung0 marker NUL at aim",
        string.byte(t0, cfg0.MARKER_OFFSET + 1) == 0
        and string.byte(t0, cfg0.MARKER_OFFSET) == 0x42)
    check("payload-det: rung0 padded with 0x42", string.byte(t0, 0x800) == 0x42
        and string.byte(f0, 0x800) == 0x42)
    local exp_pkt = P.apply_context(P.packet(1002, "", {
        x = {{addr = 0x2000, size = 0x800}}
    }), 3)
    check("payload-det: rung0 piece 1 goes to role 2 (REQ[3])",
        setup.reqStrs[3] == exp_pkt and env.mem[0xA003] == exp_pkt)
    check("payload-det: rung0 no other role touched",
        setup.reqStrs[4] == nil and env.mem[0xA004] == "orig4" and env.mem[0xA002] == "orig2"
        and env.mem[0x3000] == nil)

    _G.S2_SHOT_RUNG = 1
    local cfg1 = RACE.create_config(1)
    env, setup = make_env()
    ok = RACE.configure_payload(env.rt, setup, cfg1, "")
    check("payload-det: rung1 ok", ok == true)
    check("payload-det: rung1 3 pieces (trigger + frag[1] + frag[2])",
        #env.mem[0x1000] == 0x800 and #env.mem[0x2000] == 0x800 and #env.mem[0x3000] == 0x800)
    local exp_pkt2 = P.apply_context(P.packet(1002, "", {
        x = {{addr = 0x3000, size = 0x800}}
    }), 3)
    check("payload-det: rung1 piece 2 goes to role 3 (REQ[4])",
        setup.reqStrs[4] == exp_pkt2 and env.mem[0xA004] == exp_pkt2
        and env.mem[0xA005] == "orig5" and env.mem[0x4000] == nil)
    check("payload-det: rung1 NUL at 0x1670 lands in piece 3 (frag[2])",
        string.byte(env.mem[0x3000], 0x671) == 0
        and string.byte(env.mem[0x3000], 0x670) == 0x42
        and string.byte(env.mem[0x2000], 0x800) == 0x42)
    check("payload-det: rung1 padded to 0x1800", string.byte(env.mem[0x3000], 0x800) == 0x42)

    -- Rejections: payload too small for the aim; missing fragment role
    env, setup = make_env()
    local bad = {}
    for k, v in pairs(cfg1) do bad[k] = v end
    bad.PAYLOAD_BYTES = 0x1000
    check("payload-det: payload smaller than aim refused",
        RACE.configure_payload(env.rt, setup, bad, "") == false)
    bad = {}
    for k, v in pairs(cfg1) do bad[k] = v end
    bad.FRAGMENT_ROLES = {2}
    check("payload-det: piece without fragment role refused",
        RACE.configure_payload(env.rt, setup, bad, "") == false)
    bad = {}
    for k, v in pairs(cfg1) do bad[k] = v end
    bad.PAYLOAD_BYTES = 0x1001
    check("payload-det: unaligned payload refused",
        RACE.configure_payload(env.rt, setup, bad, "") == false)

    -- Non-det path unchanged: v1.1.0 payload (aim 0x2340 -> 3 pieces in roles 2..4)
    _G.S2_DET_WAVE = nil
    _G.S2_SHOT_RUNG = nil
    local plain = RACE.create_config(1)
    env, setup = make_env()
    ok = RACE.configure_payload(env.rt, setup, plain, "")
    check("payload-plain: unchanged path ok", ok == true and plain.MARKER_OFFSET == 0x2340)
    check("payload-plain: fragment roles 2..5 carry 4 pieces (5 total)",
        setup.reqStrs[3] ~= nil and setup.reqStrs[4] ~= nil and setup.reqStrs[5] ~= nil
        and setup.reqStrs[6] ~= nil and setup.reqStrs[7] == nil and env.mem[0x6000] == nil
        and string.byte(env.mem[0x5000], 0x341) == 0
        and string.byte(env.mem[0x5000], 0x340) == 0x42)
    _G.S2_DET_WAVE = save_det
    _G.S2_SHOT_RUNG = save_rung
end

-- ---------------------------------------------------------------------------
-- 12. Phase 2.3: readback baselines, slot classification, verdicts
--    (reference helpers/cache.mjs captureReadbackBaselines / inspectCandidateCacheAlias)
-- ---------------------------------------------------------------------------
do
    local aim_mod = require("s2_aim")
    local function b16(s) return s .. string.rep("_", 16 - #s) end
    local RAW_PRIME = b16("PRIME")
    local RAW_CTRL  = b16("CTRL0")
    local RAW_BASE  = b16("BASE1")
    local RAW_OTHER = b16("OTHER")
    local HEX_PRIME = P.hex(RAW_PRIME)
    local HEX_CTRL  = P.hex(RAW_CTRL)
    local HEX_BASE  = P.hex(RAW_BASE)
    local HEX_OTHER = P.hex(RAW_OTHER)
    local RB_CFG = {ALIAS_READBACK_SLOTS = 2, ALIAS_OFFSET = 0x14A0000, CONTROL_SIZE = 0x4000}
    local OFF0, OFF1 = 0x14A0000, 0x14A0000 + 0x4000

    local function make_rb_env(reads, opts)
        opts = opts or {}
        local env = {mem = {}, read_log = {}}
        env.rt = {
            memset = function(addr, v, n) env.mem[addr] = string.rep(string.char(v), n) end,
            rd = function(addr, n) return env.mem[addr] or "" end,
        }
        env.fs = {
            ipc_storage_read = function(handle, off, n, buf)
                env.read_log[#env.read_log + 1] = {handle = handle, off = off, n = n}
                if opts.err_handle == handle and opts.err_off == off then
                    return {error = 0x123}
                end
                local by = reads[handle] or {}
                local v = by[off]
                if v == nil then return {error = 0x456} end
                env.mem[buf] = v
                return {error = 0}
            end,
        }
        return env
    end

    -- capture_readback_baselines
    local env = make_rb_env({[7] = {[OFF1] = RAW_BASE}})
    local cap = RACE.capture_readback_baselines(env.rt, env.fs, 7, RB_CFG, HEX_CTRL, 0x9000)
    check("readback-cap: two slots ok", cap.ok == true and cap.slots == 2 and cap.error == nil)
    check("readback-cap: slot0 is alias control", cap.baselines[0] == HEX_CTRL
        and cap.aliasControlHex == HEX_CTRL)
    check("readback-cap: slot1 primed from candidate", cap.baselines[1] == HEX_BASE,
        tostring(cap.baselines[1]))
    check("readback-cap: read at ALIAS_OFFSET + 1*CONTROL_SIZE on candidate",
        #env.read_log == 1 and env.read_log[1].handle == 7 and env.read_log[1].off == OFF1
        and env.read_log[1].n == 16)

    env = make_rb_env({[7] = {[OFF1] = RAW_BASE}})
    cap = RACE.capture_readback_baselines(env.rt, env.fs, 7, {ALIAS_OFFSET = 0x14A0000,
        CONTROL_SIZE = 0x4000}, HEX_CTRL, 0x9000)
    check("readback-cap: default slots 1, no read", cap.slots == 1 and cap.baselines[1] == nil
        and #env.read_log == 0)

    env = make_rb_env({})
    cap = RACE.capture_readback_baselines(env.rt, env.fs, 7, RB_CFG, HEX_CTRL, 0x9000)
    check("readback-cap: failed prime leaves slot uncompared",
        cap.ok == false and cap.baselines[1] == nil and cap.baselines[0] == HEX_CTRL)

    cap = RACE.capture_readback_baselines(env.rt, env.fs, 0, RB_CFG, "", 0x9000)
    check("readback-cap: empty alias control -> nil slot0", cap.baselines[0] == nil and cap.ok == true)

    -- classify_readback_slot
    local ctx = {primeHex = "PP", aliasControlHex = "CC", baselines = {[0] = "CC", [1] = "BB"}}
    check("readback-cls: slot0 prime = aliased", RACE.classify_readback_slot(0, "PP", ctx) == "aliased")
    check("readback-cls: slot1 prime = prime", RACE.classify_readback_slot(1, "PP", ctx) == "prime")
    check("readback-cls: slot0 ctrl = original", RACE.classify_readback_slot(0, "CC", ctx) == "original")
    check("readback-cls: slot0 other = unexpected", RACE.classify_readback_slot(0, "ZZ", ctx) == "unexpected")
    check("readback-cls: slot1 baseline = intact", RACE.classify_readback_slot(1, "BB", ctx) == "intact")
    check("readback-cls: slot1 other = moved", RACE.classify_readback_slot(1, "YY", ctx) == "moved")
    check("readback-cls: slot1 no baseline = uncompared",
        RACE.classify_readback_slot(1, "YY", {primeHex = "PP", aliasControlHex = "CC"}) == "uncompared")

    -- inspect_candidate_cache_alias
    local function inspect(reads, ctx_over, opts)
        local env2 = make_rb_env({[7] = reads}, opts)
        local c = {aliasControlHex = HEX_CTRL, primeHex = HEX_PRIME,
            baselines = {[0] = HEX_CTRL, [1] = HEX_BASE}, buf = 0x9000}
        for k, v in pairs(ctx_over or {}) do c[k] = v end
        local r = RACE.inspect_candidate_cache_alias(env2.rt, env2.fs, 7, RB_CFG, c)
        return r, env2
    end
    local r, e2 = inspect({[OFF0] = RAW_PRIME, [OFF1] = RAW_BASE})
    check("readback-insp: hit -> aliased/slot0", r.state == "aliased" and r.miss == "hit"
        and r.slot == 0 and r.primeSlot == nil and r.error == 0 and r.readbackHex == HEX_PRIME
        and #r.slots == 2 and r.slots[1].state == "aliased" and r.slots[2].state == "intact")
    check("readback-insp: hit reads both slots", #e2.read_log == 2
        and e2.read_log[1].off == OFF0 and e2.read_log[2].off == OFF1)
    r = inspect({[OFF0] = RAW_PRIME, [OFF1] = RAW_PRIME})
    check("readback-insp: hit with prime neighbour keeps primeSlot",
        r.state == "aliased" and r.miss == "hit" and r.primeSlot == 1 and r.slots[2].state == "prime")
    r = inspect({[OFF0] = RAW_CTRL, [OFF1] = RAW_BASE})
    check("readback-insp: clean miss -> original/total/short",
        r.state == "original" and r.miss == "total" and r.slot == nil and r.primeSlot == nil
        and r.readbackHex == HEX_CTRL and r.slots[2].state == "intact"
        and aim_mod.classify_shot_verdict(r) == "short")
    r = inspect({[OFF0] = RAW_CTRL, [OFF1] = RAW_OTHER})
    check("readback-insp: neighbour moved -> displaced/band/cross",
        r.state == "displaced" and r.miss == "band" and r.slot == 1 and r.slots[2].state == "moved"
        and r.readbackHex == HEX_OTHER and aim_mod.classify_shot_verdict(r) == "cross")
    r = inspect({[OFF0] = RAW_CTRL, [OFF1] = RAW_PRIME})
    check("readback-insp: prime in neighbour -> displaced primeSlot 1",
        r.state == "displaced" and r.slot == 1 and r.primeSlot == 1
        and aim_mod.classify_shot_verdict(r) == "cross")
    r = inspect({[OFF0] = RAW_OTHER, [OFF1] = RAW_BASE})
    check("readback-insp: unexpected slot0 -> unexpected/state/unreadable",
        r.state == "unexpected" and r.miss == "state" and aim_mod.classify_shot_verdict(r) == "unreadable")
    r, e2 = inspect({}, {aliasControlHex = HEX_PRIME})
    check("readback-insp: baseline==prime -> unavailable, no read",
        r.state == "unavailable" and r.miss == "state" and #e2.read_log == 0
        and aim_mod.classify_shot_verdict(r) == "unreadable")
    r = inspect({}, nil, {err_handle = 7, err_off = OFF0})
    check("readback-insp: slot0 read error -> unavailable slot 0",
        r.state == "unavailable" and r.slot == 0 and r.error == 0x123 and r.miss == "state")
    r = inspect({[OFF0] = RAW_CTRL}, nil, {err_handle = 7, err_off = OFF1})
    check("readback-insp: slot1 read error recorded, slot0 decides",
        r.state == "original" and r.miss == "total" and r.slots[2].state == "error"
        and r.slots[2].hex == nil)
    r, e2 = inspect({[OFF0] = RAW_PRIME}, {slots = 1})
    check("readback-insp: slots override 1 reads only slot0",
        r.state == "aliased" and #e2.read_log == 1)
    r = inspect({[OFF0] = RAW_PRIME, [OFF1] = RAW_BASE})
    check("readback-insp: hit verdict through aim", aim_mod.classify_shot_verdict(r) == "hit")
    check("readback-insp: format_readback carries states",
        string.find(RACE.format_readback(r), "state=aliased", 1, true) ~= nil)
end

-- ---------------------------------------------------------------------------
-- 13. Phase 2.3: wave_copy_accepted
-- ---------------------------------------------------------------------------
do
    local save_skip = _G.S2_SKIP_TRIGGER_CHECK
    _G.S2_SKIP_TRIGGER_CHECK = nil
    local plain = {FIELD_MINIMUM_CACHE_HELD = 0x2600}
    local w_ok = {window = true, preReleaseUsed = 0x2600, changedPaths = {}, triggerCanonical = 0x2eec02}
    check("copy-accept: plain ok", RACE.wave_copy_accepted(plain, w_ok) == true)
    check("copy-accept: plain ignores trigger canonical",
        RACE.wave_copy_accepted(plain, {window = true, preReleaseUsed = 0x2600,
            changedPaths = {}, triggerCanonical = 0x320002}) == true)
    check("copy-accept: window false refused",
        RACE.wave_copy_accepted(plain, {window = false, preReleaseUsed = 0x2600, changedPaths = {}}) == false)
    check("copy-accept: below field minimum refused",
        RACE.wave_copy_accepted(plain, {window = true, preReleaseUsed = 0x25FF, changedPaths = {}}) == false)
    check("copy-accept: changed path refused",
        RACE.wave_copy_accepted(plain, {window = true, preReleaseUsed = 0x2600,
            changedPaths = {"canary"}}) == false)

    local det = {DET_SHOT = true, FIELD_MINIMUM_CACHE_HELD = 0x600, EXPECTED_COPY_TRIGGER = 0x2eec02}
    local d_ok = {window = true, preReleaseUsed = 0x600, changedPaths = {}, triggerCanonical = 0x2eec02}
    check("copy-accept: shot ok at field 0x600", RACE.wave_copy_accepted(det, d_ok) == true)
    check("copy-accept: shot below 0x600 refused",
        RACE.wave_copy_accepted(det, {window = true, preReleaseUsed = 0x5FF,
            changedPaths = {}, triggerCanonical = 0x2eec02}) == false)
    check("copy-accept: shot wrong trigger canonical refused",
        RACE.wave_copy_accepted(det, {window = true, preReleaseUsed = 0x800,
            changedPaths = {}, triggerCanonical = 0x320002}) == false)
    _G.S2_SKIP_TRIGGER_CHECK = true
    check("copy-accept: skip-trigger-check escape",
        RACE.wave_copy_accepted(det, {window = true, preReleaseUsed = 0x800,
            changedPaths = {}, triggerCanonical = 0x320002}) == true)
    _G.S2_SKIP_TRIGGER_CHECK = save_skip
end

-- ---------------------------------------------------------------------------
-- 14. Phase 2.3: analyze_wave with DET_SHOT rung 0 (mocked workers/packets)
-- ---------------------------------------------------------------------------
do
    local orig_parse = P.parse_response
    local orig_read  = RACE.read_logical_result
    local save_det = _G.S2_DET_WAVE
    local save_rung = _G.S2_SHOT_RUNG
    local save_skip_health = _G.S2_SKIP_ALIAS_HEALTH
    _G.S2_SKIP_ALIAS_HEALTH = nil
    _G.S2_DET_WAVE = true
    _G.S2_SHOT_RUNG = nil
    local cfg = RACE.create_config(1)
    _G.S2_DET_WAVE = save_det
    _G.S2_SHOT_RUNG = save_rung
    check("analyze-det: rung0 config", cfg.DET_SHOT == true and #cfg.WORKER_IDS == 10)

    local function build(opts)
        opts = opts or {}
        local spans = {
            [1] = {0, 2000},      -- commit
            [2] = {0, 1500},      -- bottleneck
            [3] = {10, 1900},     -- frag0
            [7] = {20, 1200},     -- canary
            [8] = {30, 1300},     -- filler0 (guard)
            [9] = {40, 1350},     -- filler1 (guard)
            [10] = {5, 6},        -- release
            [11] = {50, 1400},    -- guard0
            [12] = {60, 1450},    -- guard1
            [13] = {1000, 1100},  -- trigger
        }
        if opts.spans then
            for i, sp in pairs(opts.spans) do spans[i] = sp end
        end
        local workers = {}
        for i = 1, 13 do
            local sp = spans[i]
            local w = {send_li = -1, res = {}}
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
            workers[i] = w
        end
        local w9 = workers[10]
        w9.res[1] = 0
        w9.res[3] = 0
        w9.res[5] = 0

        local parse_map = {
            pinpkt = {result = 0, moves = {}, copies = {}},
            clearpkt = {result = 0},
            prepkt = {result = 0, data = string.rep("\0", 40) .. P.u64s(0x10000)},
            req1 = {result = 0},
            req2 = {result = 0},
            req3 = {result = 0x00320002},
            req7 = {result = 0, data = P.u32s(1)},
            req8 = {result = 0x202},
            req9 = {result = 0x202},
            req11 = {result = 0x202},
            req12 = {result = 0x202},
            req13 = {result = 0x2eec02, data = P.u32s(1)},
        }
        if opts.override then
            for k, v in pairs(opts.override) do parse_map[k] = v end
        end
        return {
            parse_map = parse_map,
            setup = {
                REQ = {}, gates = {sampledCompleted = 0x10, sampledEarlyHole = 0x20,
                    spacingDecision = 0x30, roleDoneFlags = 0x100},
                pinPkt = "pinpkt", clearPkt = "clearpkt", prePkt = "prepkt",
                handles = {rootSession = 0x10, savedHandle = 0x11},
                canaryPath = "/canary",
                waveData = {workers = workers, pinLogicalIdx = 1, clearLogicalIdx = 3,
                    preLogicalIdx = 5, roleDirect = {}},
            },
        }
    end

    local function run(opts)
        local env = build(opts)
        for i = 1, 13 do env.setup.REQ[i] = "req" .. i end
        local done = {}
        for _, rid in ipairs(cfg.PROTECTED_ROLES) do done[rid] = true end
        if opts and opts.done_missing then done[opts.done_missing] = nil end
        local rt = {
            rd = function(addr, n) return addr end,
            rd_u32 = function(addr) return 0 end,
            rd_u8 = function(addr) return done[addr - 0x100] and 1 or 0 end,
            ticks_to_us = function(t) return t end,
        }
        local fs = {
            read_allocation_counters = function()
                return counters((opts and opts.after_c6) or 100000)
            end,
            ipc_get_entry_type = function() return {transport = 0, result = 0, type = 1} end,
        }
        local group = {reserved = 59, failures = {}, outer = 1,
            before = counters(100000), held = counters(0x10000 + 0x800)}
        local state = {pinFirstWaveQualified = not (opts and opts.pin_qualified == false),
            pinHandle = 0x55}
        local wave = {done = (opts and opts.wave_done) or 10, joined = 10, signalResult = 0,
            timing = {}}
        P.parse_response = function(bytes)
            return env.parse_map[bytes] or {result = 0xFFFFFFFF}
        end
        RACE.read_logical_result = function(rt2, w, li) return w.res[li] end
        local ok, res = pcall(RACE.analyze_wave, rt, fs, env.setup, cfg, "cache-alias", wave,
            group, false, state)
        P.parse_response = orig_parse
        RACE.read_logical_result = orig_read
        return ok, res
    end

    local ok, r = run({})
    check("analyze-det: pcall ok", ok == true and type(r) == "table", r)
    if ok and type(r) == "table" then
        check("analyze-det: window ok", r.window == true, table.concat(r.rejections or {}, ","))
        check("analyze-det: shape 7/7 of launched roles", r.shape == 7 and r.overlapCount == 7
            and r.expectedWorkers == 10 and #r.shapeMissing == 0)
        check("analyze-det: tightest guard margin", r.marginUs == 1440 and r.marginSpan == "guard1",
            tostring(r.marginUs) .. " " .. tostring(r.marginSpan))
        check("analyze-det: no changed paths, canonical trigger",
            #r.changedPaths == 0 and r.triggerCanonical == 0x2eec02 and r.preReleaseUsed == 0x800)
        check("analyze-det: dose 4 live guards = 8/8 chunks", r.dose ~= nil
            and r.dose.guardCount == 4 and r.dose.liveCount == 4 and r.dose.chunks == 8
            and r.dose.expectedChunks == 8)
        check("analyze-det: accepted by wave_copy_accepted", RACE.wave_copy_accepted(cfg, r) == true)
        check("analyze-det: no rejections", #r.rejections == 0)
    end

    ok, r = run({override = {req8 = {result = 0x123}}})
    check("analyze-det: guard failure marks path", ok == true and r.window == false
        and #r.changedPaths == 1 and r.changedPaths[1] == "filler0"
        and RACE.wave_copy_accepted(cfg, r) == false)

    ok, r = run({missing = {[12] = true}})
    check("analyze-det: missing guard span -> shape-7 rejection", ok == true and r.window == false
        and r.shape == 6 and #r.shapeMissing == 1 and r.shapeMissing[1] == "guard1"
        and r.rejections[1] == "shape-7", table.concat(r and r.rejections or {}, ","))

    ok, r = run({spans = {[8] = {1000, 1300}}})
    check("analyze-det: guard starting on trigger tick is late (dose 3 live = 6 chunks)",
        ok == true and r.dose.liveCount == 3 and r.dose.chunks == 6 and #r.dose.late == 1
        and r.dose.late[1].label == "filler0")

    ok, r = run({wave_done = 9})
    check("analyze-det: wave.done short of launched workers refused",
        ok == true and r.window == false)

    ok, r = run({done_missing = 0})
    check("analyze-det: missing protected done flag refused", ok == true and r.window == false)

    ok, r = run({override = {req13 = {result = 0x320002, data = P.u32s(1)}}})
    check("analyze-det: trigger canonical gate rejects copy step",
        ok == true and r.window == true and r.triggerCanonical == 0x320002
        and RACE.wave_copy_accepted(cfg, r) == false)

    -- Phase 2.4: canary flags + silent-gate rejection diagnostics
    ok, r = run({})
    check("analyze-det: canary flags clean", ok == true and r.canaryFlipped == false
        and r.canaryTypeChanged == false and r.canaryReadFailed == false)

    ok, r = run({override = {req7 = {result = 0, data = P.u32s(0)}}})
    check("analyze-det: canary type change flagged", ok == true and r.canaryFlipped == true
        and r.canaryTypeChanged == true and r.canaryReadFailed == false
        and contains(r.changedPaths, "canary") and RACE.wave_copy_accepted(cfg, r) == false)

    ok, r = run({override = {req7 = {result = 0x123}}})
    check("analyze-det: canary read failure flagged", ok == true and r.canaryFlipped == true
        and r.canaryReadFailed == true and r.canaryTypeChanged == false
        and contains(r.changedPaths, "canary"))

    ok, r = run({after_c6 = 100000 + 448})
    check("analyze-det: 448 B heap drift names q-restore", ok == true and r.window == false
        and #r.rejections == 1 and r.rejections[1] == "q-restore",
        table.concat(r and r.rejections or {}, ","))

    ok, r = run({pin_qualified = false})
    check("analyze-det: unqualified pin names q-pinqual", ok == true and r.window == false
        and contains(r.rejections, "q-pinqual"), table.concat(r and r.rejections or {}, ","))

    _G.S2_SKIP_ALIAS_HEALTH = save_skip_health
end

-- ---------------------------------------------------------------------------
-- 15. Phase 2.4: shot_loop_init gating + announce + create_opts
-- ---------------------------------------------------------------------------
do
    local save = {
        det = _G.S2_DET_WAVE, loop = _G.S2_SHOT_LOOP, rung = _G.S2_SHOT_RUNG,
        conf = _G.S2_SHOT_CONFIRMATIONS, replay = _G.S2_HIT_REPLAY_ATTEMPTS,
    }
    _G.S2_DET_WAVE, _G.S2_SHOT_LOOP, _G.S2_SHOT_RUNG = nil, nil, nil
    _G.S2_SHOT_CONFIRMATIONS, _G.S2_HIT_REPLAY_ATTEMPTS = nil, nil
    check("loop-init: off by default", RACE.shot_loop_init({maxAttempts = 2}) == nil)
    _G.S2_DET_WAVE = true
    check("loop-init: needs S2_SHOT_LOOP", RACE.shot_loop_init({maxAttempts = 2}) == nil)
    _G.S2_DET_WAVE = nil
    _G.S2_SHOT_LOOP = true
    check("loop-init: needs S2_DET_WAVE", RACE.shot_loop_init({maxAttempts = 2}) == nil)
    _G.S2_DET_WAVE = true
    local st = RACE.shot_loop_init({maxAttempts = 2})
    check("loop-init: state defaults", type(st) == "table" and st.configAttempt == 1
        and st.replaysLeft == 0 and st.replayArmed == false and st.attemptLimit == 2
        and st.hitReplayAttempts == 2 and st.plan.index == 1 and #st.plan.shots == 2
        and st.plan.confirmations == 6)

    _G.S2_SHOT_RUNG = 1
    _G.S2_SHOT_CONFIRMATIONS = 2
    _G.S2_HIT_REPLAY_ATTEMPTS = 3
    st = RACE.shot_loop_init({maxAttempts = 4})
    check("loop-init: overrides", st.plan.index == 2 and st.plan.confirmations == 2
        and st.hitReplayAttempts == 3 and st.attemptLimit == 4)

    local opts = RACE.shot_loop_create_opts(st)
    check("loop-create: opts carry config_attempt and shot", opts.config_attempt == 1
        and opts.shot_loop == true and opts.shot_rung == 1 and opts.shots == st.plan.shots
        and opts.shot.aim == 0x1670 and opts.shot.payloadBytes == 0x1800)
    local logs = {}
    local line = RACE.shot_loop_announce(st, 1, function(m) logs[#logs + 1] = m end)
    check("loop-announce: exact line", line == "SHOT CONFIG: attempt=1 config=1 — Safe shot 2/2: run 3 · 4 guards (slots 7,8,10,11) · aim 0x1670 · payload 0x1800 · 2 path pieces"
        and #logs == 1 and logs[1] == line, tostring(line))

    _G.S2_HIT_REPLAY_ATTEMPTS = 0
    check("loop-init: replay override 0", RACE.shot_loop_init({maxAttempts = 1}).hitReplayAttempts == 0)
    _G.S2_HIT_REPLAY_ATTEMPTS = -4
    check("loop-init: negative replay clamps 0", RACE.shot_loop_init({maxAttempts = 1}).hitReplayAttempts == 0)
    _G.S2_SHOT_RUNG = nil
    _G.S2_SHOT_CONFIRMATIONS = nil
    _G.S2_HIT_REPLAY_ATTEMPTS = nil
    _G.S2_DET_WAVE, _G.S2_SHOT_LOOP = save.det, save.loop
    _G.S2_SHOT_RUNG, _G.S2_SHOT_CONFIRMATIONS, _G.S2_HIT_REPLAY_ATTEMPTS = save.rung, save.conf, save.replay
end

-- ---------------------------------------------------------------------------
-- 16. Phase 2.4: create_config with shot-loop options
-- ---------------------------------------------------------------------------
do
    local save_det = _G.S2_DET_WAVE
    local save_rung = _G.S2_SHOT_RUNG
    _G.S2_DET_WAVE = true
    _G.S2_SHOT_RUNG = nil
    local aim = require("s2_aim")
    local plan = aim.build_shot_plan()
    local c = RACE.create_config(1, {config_attempt = 1, shot_loop = true,
        shot = plan.shots[2], shot_rung = 1, shots = plan.shots})
    check("config-opts: shot rung 1 + config 1", c.DET_SHOT == true and c.SHOT_LOOP == true
        and c.configAttempt == 1 and c.SHOT_RUNG == 1 and c.MARKER_OFFSET == 0x1670
        and c.PAYLOAD_BYTES == 0x1800 and c.CLASS_PAGE_BURST_PAGES == 0
        and c.ALIAS_OFFSET == 0x14A0000 and c.ALIAS_BUCKETS[1] == 0x14A0000 and #c.WORKER_IDS == 11)

    local c2 = RACE.create_config(2, {config_attempt = 2, shot_loop = true,
        shot = plan.shots[2], shot_rung = 1})
    check("config-opts: config 2 -> burst 1 + next bucket", c2.configAttempt == 2
        and c2.CLASS_PAGE_BURST_PAGES == 1 and c2.ALIAS_OFFSET == 0x13B0000
        and c2.ALIAS_BUCKETS[1] == 0x13B0000 and c2.attemptIndex == 2
        and c2.MARKER_OFFSET == 0x1670)

    local c3 = RACE.create_config(1, {config_attempt = 3, shot_loop = true,
        shot = plan.shots[1], shot_rung = 0})
    check("config-opts: held attempt 1 with config 3 -> burst 2, bucket 3, rung 0",
        c3.attemptIndex == 1 and c3.configAttempt == 3 and c3.CLASS_PAGE_BURST_PAGES == 2
        and c3.ALIAS_OFFSET == 0x1450000 and c3.SHOT_RUNG == 0 and c3.MARKER_OFFSET == 0x670
        and c3.PAYLOAD_BYTES == 0x1000 and #c3.WORKER_IDS == 10)

    local c4 = RACE.create_config(1, {config_attempt = 1, shot_loop = true,
        shot = plan.shots[1], shot_rung = 0})
    check("config-opts: rung 0 from shot", c4.MARKER_OFFSET == 0x670 and #c4.GUARD_ROLES == 4
        and c4.GUARD_ROLES[1] == 7 and c4.GUARD_ROLES[4] == 11 and #c4.FRAGMENT_ROLES == 1)

    local c0 = RACE.create_config(2)
    check("config-opts: no opts unchanged", c0.configAttempt == 2 and c0.SHOT_LOOP == false
        and c0.CLASS_PAGE_BURST_PAGES == 1 and c0.ALIAS_OFFSET == 0x13B0000)

    _G.S2_DET_WAVE = save_det
    _G.S2_SHOT_RUNG = save_rung
end

-- ---------------------------------------------------------------------------
-- 17. Phase 2.4: build_shot_outcome + burst_charge_delta
-- ---------------------------------------------------------------------------
do
    local o = RACE.build_shot_outcome(nil, nil, nil, false)
    check("outcome: empty", o.promoted == false and o.readbackState == nil
        and o.readbackMiss == nil and o.copyStepsCompleted == 0 and o.copyStepsExpected == 0
        and o.doseWaves == 0 and o.doseFullWaves == 0 and o.canaryFlipWaves == 0
        and o.canaryTypeFlipWaves == 0 and o.canaryReadFailWaves == 0
        and o.searchBlind == false and o.addressAttempted == false and o.addressQualified == false)

    local alias_short = {aliasInstalled = false, shotReadback = {state = "original", miss = "total"},
        copyStepsCompleted = 7, copyStepsExpected = 7, doseWaves = 8, doseFullWaves = 7,
        canaryFlipWaves = 0, canaryTypeFlipWaves = 0, canaryReadFailWaves = 0}
    o = RACE.build_shot_outcome(alias_short, nil, nil, false)
    check("outcome: short", o.readbackState == "original" and o.readbackMiss == "total"
        and o.copyStepsCompleted == 7 and o.copyStepsExpected == 7 and o.doseWaves == 8
        and o.doseFullWaves == 7 and o.searchBlind == false and o.addressAttempted == false)

    local alias_hit = {aliasInstalled = true, shotReadback = {state = "aliased", miss = "hit"}}
    o = RACE.build_shot_outcome(alias_hit, {ok = true, pointerCandidates = {}}, nil, false)
    check("outcome: hit + empty candidates -> searchBlind", o.searchBlind == true
        and o.addressAttempted == false)
    o = RACE.build_shot_outcome(alias_hit, {ok = false, pointerCandidates = {1}}, nil, false)
    check("outcome: hit + failed search -> searchBlind", o.searchBlind == true)
    o = RACE.build_shot_outcome(alias_hit, {ok = true, pointerCandidates = {{}}},
        {ok = false, failureReason = "no-strength-3-changed-link-target"}, false)
    check("outcome: hit + address fail", o.searchBlind == false and o.addressAttempted == true
        and o.addressQualified == false and o.addressFailureReason == "no-strength-3-changed-link-target")
    o = RACE.build_shot_outcome(alias_hit, {ok = true, pointerCandidates = {{}}},
        {ok = true, promotionRetained = true}, true)
    check("outcome: promoted", o.promoted == true and o.addressAttempted == true
        and o.addressQualified == true and o.addressFailureReason == nil)
    o = RACE.build_shot_outcome(alias_hit, {ok = true, pointerCandidates = {{}}},
        {ok = true, promotionRetained = false}, false)
    check("outcome: ok but not retained not qualified", o.addressQualified == false)

    check("burst-delta: measured 0x1000+448",
        RACE.burst_charge_delta(counters(100000), counters(100000 - 0x11C0), 0x1000) == 0x11C0)
    check("burst-delta: zero delta", RACE.burst_charge_delta(counters(100000), counters(100000), 0x1000) == 0)
    check("burst-delta: negative clamps 0",
        RACE.burst_charge_delta(counters(100000), counters(100000 + 5), 0x1000) == 0)
    check("burst-delta: fallback when unavailable",
        RACE.burst_charge_delta(nil, counters(1), 0x1000) == 0x1000)
    check("burst-delta: fallback negative clamps 0", RACE.burst_charge_delta(nil, nil, -3) == 0)
end

-- ---------------------------------------------------------------------------
-- 18. Phase 2.4: copy counters (new_copy_counters / tally_copy_wave)
-- ---------------------------------------------------------------------------
do
    local c = RACE.new_copy_counters()
    check("counters: zeros", c.waves == 0 and c.stepsExpected == 0 and c.stepsCompleted == 0
        and c.doseWaves == 0 and c.doseFullWaves == 0 and c.canaryFlipWaves == 0
        and c.canaryTypeFlipWaves == 0 and c.canaryReadFailWaves == 0)
    RACE.tally_copy_wave(c, {canaryFlipped = true, canaryTypeChanged = true, canaryReadFailed = false,
        dose = {guardCount = 4, liveCount = 3}})
    check("counters: type flip + partial dose", c.canaryFlipWaves == 1 and c.canaryTypeFlipWaves == 1
        and c.canaryReadFailWaves == 0 and c.doseWaves == 1 and c.doseFullWaves == 0)
    RACE.tally_copy_wave(c, {canaryFlipped = true, canaryTypeChanged = false, canaryReadFailed = true,
        dose = {guardCount = 4, liveCount = 4}})
    check("counters: read fail + full dose", c.canaryFlipWaves == 2 and c.canaryTypeFlipWaves == 1
        and c.canaryReadFailWaves == 1 and c.doseWaves == 2 and c.doseFullWaves == 1)
    RACE.tally_copy_wave(c, {dose = {guardCount = 0, liveCount = 0}})
    check("counters: guardCount 0 not counted", c.doseWaves == 2 and c.doseFullWaves == 1)
    RACE.tally_copy_wave(c, {dose = nil})
    RACE.tally_copy_wave(c, nil)
    check("counters: missing dose/wres ignored", c.doseWaves == 2 and c.canaryFlipWaves == 2)
end

-- ---------------------------------------------------------------------------
-- 19. Phase 2.4: shot_loop_after_attempt sequences
-- ---------------------------------------------------------------------------
do
    local save = {
        det = _G.S2_DET_WAVE, loop = _G.S2_SHOT_LOOP, rung = _G.S2_SHOT_RUNG,
        conf = _G.S2_SHOT_CONFIRMATIONS, replay = _G.S2_HIT_REPLAY_ATTEMPTS,
    }
    _G.S2_DET_WAVE, _G.S2_SHOT_LOOP, _G.S2_SHOT_RUNG = true, true, 1
    _G.S2_SHOT_CONFIRMATIONS, _G.S2_HIT_REPLAY_ATTEMPTS = nil, nil

    local function mk_alias(t)
        t = t or {}
        return {aliasInstalled = t.installed == true,
            shotReadback = t.rb, copyStepsCompleted = t.done or 0, copyStepsExpected = t.exp or 0,
            doseWaves = t.waves or 0, doseFullWaves = t.full or 0,
            canaryFlipWaves = t.flip or 0, canaryTypeFlipWaves = t.tflip or 0,
            canaryReadFailWaves = t.rfail or 0}
    end
    local function cap_logs()
        local logs = {}
        return logs, function(m) logs[#logs + 1] = m end
    end
    local function has_line(logs, needle)
        for i = 1, #logs do
            if string.find(logs[i], needle, 1, true) then return true end
        end
        return false
    end

    -- A: device-round shape: last rung, short on attempt 1 -> retry hold, config 1 -> 2
    local st = RACE.shot_loop_init({maxAttempts = 2})
    local logs, log = cap_logs()
    local out = RACE.build_shot_outcome(mk_alias({rb = {state = "original", miss = "total"},
        done = 7, exp = 7, waves = 7, full = 7}), nil, nil, false)
    local sr = RACE.shot_loop_after_attempt(st, out, 1, log)
    check("loop: A short attempt 1 continues", sr.continue == true and sr.action == "hold"
        and sr.attemptLimit == 2)
    check("loop: A config advances 1->2, rung held, retry armed",
        st.configAttempt == 2 and st.replaysLeft == 0 and st.plan.index == 2
        and st.plan.lastRungRetries == 1 and st.plan.shorts == 1)
    check("loop: A logs last-rung retry message only",
        #logs == 1 and logs[1] == "Safe shot read back short on run 3 · 4 guards · aim 0x1670: the last rung is retried instead of aiming longer (1 retries left).",
        table.concat(logs, " | "))

    -- B: hit whose address stage failed arms the replay quota once
    local alias_hit = mk_alias({installed = true, rb = {state = "aliased", miss = "hit"},
        done = 7, exp = 7, waves = 7, full = 7})
    out = RACE.build_shot_outcome(alias_hit, {ok = true, pointerCandidates = {{}}},
        {ok = false, failureReason = "no-strength-3-changed-link-target"}, false)
    logs, log = cap_logs()
    sr = RACE.shot_loop_after_attempt(st, out, 2, log)
    check("loop: B hit arms replay +2 attempts", sr.continue == true
        and st.attemptLimit == 4 and st.replayArmed == true and st.replaysLeft == 2
        and st.configAttempt == 2 and st.plan.hit == true)
    check("loop: B logs arming message", #logs == 1
        and logs[1] == "Safe shot hit, but the address stage was not qualified (no strength 3 changed link target): the shot proved the geometry, so the next 2 attempts replay the same configuration instead of moving to the next one.",
        table.concat(logs, " | "))

    -- C: replay 2 -> 1 -> 0, then budget ends
    logs, log = cap_logs()
    sr = RACE.shot_loop_after_attempt(st, out, 3, log)
    check("loop: C replay 2->1 holds config", sr.continue == true and st.replaysLeft == 1
        and st.configAttempt == 2 and #logs == 1
        and logs[1] == "Safe shot hit: the sweep holds configuration 2 because the hit landed when the run was exactly the dose, and one more held page would be the over-carve.",
        table.concat(logs, " | "))
    logs, log = cap_logs()
    sr = RACE.shot_loop_after_attempt(st, out, 4, log)
    check("loop: C replay 1->0 then budget exhausted", sr.continue == false
        and sr.action == "exhausted" and st.replaysLeft == 0 and st.attemptLimit == 4)

    -- D: bare hit stops
    st = RACE.shot_loop_init({maxAttempts = 3})
    out = RACE.build_shot_outcome(mk_alias({installed = true, rb = {state = "aliased", miss = "hit"},
        done = 7, exp = 7, waves = 7, full = 7}), {ok = true, pointerCandidates = {{}}}, nil, false)
    logs, log = cap_logs()
    sr = RACE.shot_loop_after_attempt(st, out, 1, log)
    check("loop: D hit without address stage stops", sr.continue == false and sr.action == "stop"
        and has_line(logs, "Safe shot hit on run 3 · 4 guards · aim 0x1670: the rung is proven, so the run stops here")
        and has_line(logs, "Safe shot hit: the sweep holds configuration 1"), table.concat(logs, " | "))

    -- E: incomplete short holds config, rung advances (confirmations=1)
    _G.S2_SHOT_CONFIRMATIONS = 1
    _G.S2_SHOT_RUNG = 0
    st = RACE.shot_loop_init({maxAttempts = 3})
    out = RACE.build_shot_outcome(mk_alias({rb = {state = "original", miss = "total"},
        done = 3, exp = 7, waves = 5, full = 5}), nil, nil, false)
    logs, log = cap_logs()
    sr = RACE.shot_loop_after_attempt(st, out, 1, log)
    check("loop: E incomplete copy holds config 1, rung advances", sr.continue == true
        and sr.action == "advance" and st.configAttempt == 1 and st.plan.index == 2
        and #logs == 2
        and logs[1] == "Safe shot read short, but the copy stopped at 3/7 steps, so the sweep holds configuration 1 instead of charging another page on an incomplete proof."
        and logs[2] == "Safe shot read back short on run 2 · 4 guards · aim 0x670: the array is intact, so the next attempt targets run 3 with 4 guards at aim 0x1670.",
        table.concat(logs, " | "))

    -- F: short without dose proof holds config
    st = RACE.shot_loop_init({maxAttempts = 3})
    out = RACE.build_shot_outcome(mk_alias({rb = {state = "original", miss = "total"},
        done = 7, exp = 7, waves = 5, full = 0}), nil, nil, false)
    logs, log = cap_logs()
    sr = RACE.shot_loop_after_attempt(st, out, 1, log)
    check("loop: F no full dose holds config", st.configAttempt == 1 and st.plan.index == 2
        and logs[1] == "Safe shot read short, but no copy wave carried the full dose (0 of 5 waves), so the sweep holds configuration 1 instead of charging a page on a short that only proves the dose was small.",
        table.concat(logs, " | "))

    -- G: no readback -> unreadable hold, no shot decision
    st = RACE.shot_loop_init({maxAttempts = 3})
    out = RACE.build_shot_outcome(mk_alias({}), nil, nil, false)
    logs, log = cap_logs()
    sr = RACE.shot_loop_after_attempt(st, out, 1, log)
    check("loop: G no readback holds config and continues", sr.continue == true
        and sr.action == "continue" and st.configAttempt == 1 and st.plan.index == 1
        and st.plan.shorts == 0 and #logs == 1
        and logs[1] == "Attempt read no usable verdict (unreadable · copy-steps=0/0), so the sweep holds configuration 1 instead of charging another page on it.",
        table.concat(logs, " | "))

    -- H: short with canary damage aborts (config still advances as in reference)
    _G.S2_SHOT_RUNG = 1
    st = RACE.shot_loop_init({maxAttempts = 3})
    out = RACE.build_shot_outcome(mk_alias({rb = {state = "original", miss = "total"},
        done = 7, exp = 7, waves = 7, full = 7, flip = 1}), nil, nil, false)
    logs, log = cap_logs()
    sr = RACE.shot_loop_after_attempt(st, out, 1, log)
    check("loop: H canary damage aborts", sr.continue == false and sr.action == "abort"
        and st.configAttempt == 2
        and has_line(logs, "Safe shot read back short on run 3, but the canary moved"), table.concat(logs, " | "))

    -- I: advance on the run's last attempt logs the budget message, not the advance message
    _G.S2_SHOT_RUNG = 0
    _G.S2_SHOT_CONFIRMATIONS = 1
    st = RACE.shot_loop_init({maxAttempts = 1})
    out = RACE.build_shot_outcome(mk_alias({rb = {state = "original", miss = "total"},
        done = 7, exp = 7, waves = 7, full = 7}), nil, nil, false)
    logs, log = cap_logs()
    sr = RACE.shot_loop_after_attempt(st, out, 1, log)
    check("loop: I advance on last attempt -> exhausted message", sr.continue == false
        and sr.action == "exhausted" and #logs == 1
        and logs[1] == "Safe shot read back short on the run's last attempt: the array is intact, but the attempt budget ends here, so no longer aim is fired.",
        table.concat(logs, " | "))

    -- J: cross aborts with the readback message
    st = RACE.shot_loop_init({maxAttempts = 3})
    out = RACE.build_shot_outcome(mk_alias({rb = {state = "displaced", miss = "band"},
        done = 7, exp = 7, waves = 7, full = 7}), nil, nil, false)
    logs, log = cap_logs()
    sr = RACE.shot_loop_after_attempt(st, out, 1, log)
    check("loop: J displaced aborts", sr.continue == false and sr.action == "abort"
        and has_line(logs, "Safe shot readback is cross on run 2 · 4 guards · aim 0x670"), table.concat(logs, " | "))

    -- K: promoted outcome ends without logs
    st = RACE.shot_loop_init({maxAttempts = 3})
    logs, log = cap_logs()
    sr = RACE.shot_loop_after_attempt(st, {promoted = true}, 1, log)
    check("loop: K promoted stops quietly", sr.continue == false and sr.action == "promoted" and #logs == 0)

    -- L: nil state is a no-op
    sr = RACE.shot_loop_after_attempt(nil, {}, 1, nil)
    check("loop: L nil state continues", sr.continue == true)

    _G.S2_DET_WAVE, _G.S2_SHOT_LOOP, _G.S2_SHOT_RUNG = save.det, save.loop, save.rung
    _G.S2_SHOT_CONFIRMATIONS, _G.S2_HIT_REPLAY_ATTEMPTS = save.conf, save.replay
end

-- ---------------------------------------------------------------------------
-- 20. Phase 2.4: install_address_header counters (mocked wave loop)
-- ---------------------------------------------------------------------------
do
    local FS = require("s2_fs")
    local aim = require("s2_aim")
    local save_det = _G.S2_DET_WAVE
    local save_rung = _G.S2_SHOT_RUNG
    local save_skip = _G.S2_SKIP_TRIGGER_CHECK
    _G.S2_DET_WAVE = true
    _G.S2_SHOT_RUNG = nil
    _G.S2_SKIP_TRIGGER_CHECK = nil
    local cfg = RACE.create_config(1, {config_attempt = 2, shot_loop = true,
        shot = aim.build_shot_plan().shots[2], shot_rung = 1})
    _G.S2_DET_WAVE = save_det
    _G.S2_SHOT_RUNG = save_rung

    local orig = {
        nul_writes = FS.nul_writes, reset = RACE.reset_wave_state,
        payload = RACE.configure_payload, execute = RACE.execute_wave,
        analyze = RACE.analyze_wave,
    }
    local function restore()
        FS.nul_writes = orig.nul_writes
        RACE.reset_wave_state = orig.reset
        RACE.configure_payload = orig.payload
        RACE.execute_wave = orig.execute
        RACE.analyze_wave = orig.analyze
        _G.S2_SKIP_TRIGGER_CHECK = save_skip
    end
    FS.nul_writes = function() return {{["end"] = 1, bytes = {1}}, {["end"] = 2, bytes = {1, 2}}} end
    RACE.reset_wave_state = function() end
    RACE.configure_payload = function() return true end

    local function ok_wave(over)
        local w = {window = true, shape = 8, overlapCount = 8, preReleaseUsed = 0x600,
            changedPaths = {}, triggerCanonical = 0x2eec02, releaseWasSent = false,
            dose = {guardCount = 4, liveCount = 4}, canaryFlipped = false,
            canaryTypeChanged = false, canaryReadFailed = false}
        for k, v in pairs(over or {}) do w[k] = v end
        return w
    end

    local function new_env(analyze_fn, wave_fn)
        local rt = {
            now_ms = function() return 0 end,
            wr = function() end, wr_u32 = function() end, close_handle = function() end,
        }
        local fs = {
            write_dirty_data = function() return true end,
            open_reservation_group = function()
                return {ok = true, reserved = 59, failures = {}, outer = 1, session = 2,
                    before = counters(100000), held = counters(100000 - 0x3000)}
            end,
            close_reservation_group = function() end,
        }
        local setup = {
            handles = {rootSession = 0x10, savedHandle = 0x11, triggerHandle = 0x12, pinHandle = 0},
            dirtyFilePath = "/dirty", pktBuf = 0x5000, pinPkt = 0x6000,
            pinStr200 = "a", pinStr1009 = "b",
            REQ = {}, gates = {groupSessionSlot = 0x20, triggerHandleSlot = 0x21},
        }
        local campaign_state = {dirtyWriteBuf = 0x7000, dirtyWritePkt = 0x8000,
            pinFirstWaveQualified = true, pinHandle = 0x33}
        RACE.execute_wave = wave_fn or function()
            return {created = 11, joined = 11, workerStateSafe = true}
        end
        RACE.analyze_wave = analyze_fn
        local logs = {}
        local res = RACE.install_address_header(rt, fs, setup, cfg, campaign_state,
            cfg.CACHE_ALIAS_PREFIX, "cache-alias", function(m) logs[#logs + 1] = m end)
        return res, logs, campaign_state
    end

    local res = new_env(function() return ok_wave() end)
    check("install-hdr: counters all accepted", res.ok == true and res.wavesTotal == 2
        and res.stepsExpected == 2 and res.stepsCompleted == 2 and res.doseWaves == 2
        and res.doseFullWaves == 2 and res.canaryFlipWaves == 0 and res.failureReason == nil)

    local n_wave = 0
    res = new_env(function()
        n_wave = n_wave + 1
        if n_wave == 1 then
            return ok_wave({window = false, dose = {guardCount = 4, liveCount = 3},
                canaryFlipped = true, canaryTypeChanged = true, changedPaths = {"canary"}})
        end
        return ok_wave()
    end)
    check("install-hdr: rejected wave still tallied", res.ok == true and res.wavesTotal == 3
        and res.stepsCompleted == 2 and res.doseWaves == 3 and res.doseFullWaves == 2
        and res.canaryFlipWaves == 1 and res.canaryTypeFlipWaves == 1 and res.canaryReadFailWaves == 0)

    res = new_env(function()
        return ok_wave({window = false, dose = {guardCount = 4, liveCount = 2},
            canaryFlipped = true, canaryReadFailed = true, changedPaths = {"canary"}})
    end)
    check("install-hdr: step failure reports counters", res.ok == false and res.wavesTotal == 3
        and res.stepsCompleted == 0 and res.stepsExpected == 2 and res.failureReason == "copy-step-failed"
        and res.doseWaves == 3 and res.doseFullWaves == 0 and res.canaryFlipWaves == 3
        and res.canaryReadFailWaves == 3 and res.canaryTypeFlipWaves == 0)

    local cstate
    res, _, cstate = new_env(function()
        return ok_wave({window = false, shape = 1, overlapCount = 8})
    end)
    check("install-hdr: shape fatal stops", res.ok == false and res.failureReason == "worker-state-unsafe"
        and cstate.workerStateSafe == false)

    res = new_env(function() return ok_wave() end, function()
        return {created = 3, joined = 3, workerStateSafe = false}
    end)
    check("install-hdr: worker start failure", res.ok == false and res.failureReason == "worker-start-failed"
        and res.stepsCompleted == 0 and res.wavesTotal == 1 and res.doseWaves == 0)

    FS.nul_writes = function() return {} end
    res = new_env(function() return ok_wave() end)
    check("install-hdr: empty plan fails with counters zero", res.ok == false
        and res.failureReason == "nul-writes-plan-failed" and res.stepsExpected == 0
        and res.wavesTotal == 0)
    restore()
end

-- ---------------------------------------------------------------------------
-- 21. Phase 2.5: regime gate (log-only, gated by _G.S2_REGIME_GATE)
-- ---------------------------------------------------------------------------
do
    local function v1(c3, c5)
        local t = {}
        for i = 1, 16 do t[i] = 0 end
        t[4] = c3 or 0
        t[6] = c5 or 0
        return t
    end
    local function gate_env(opts)
        opts = opts or {}
        local env = {closed = {}, freed = {}, logs = {}, counter_reads = 0, opened = 0}
        env.rt = {
            alloc_page = function(size, track)
                if opts.alloc_fail then return 0, 0 end
                return 0x5000, 0x6000
            end,
            free_raw = function(ptr) env.freed[#env.freed + 1] = ptr end,
            close_handle = function(h) env.closed[#env.closed + 1] = h end,
        }
        env.fs = {
            open_fsp_session = function()
                env.opened = env.opened + 1
                if opts.open_fail then return 0 end
                return 0x77
            end,
            read_allocation_counters = function(session, pkt)
                env.counter_reads = env.counter_reads + 1
                env.counter_session = session
                env.counter_pkt = pkt
                if opts.counters_nil then return nil end
                return opts.counters or v1(0x4000, 0x36c540)
            end,
        }
        env.log = function(m) env.logs[#env.logs + 1] = tostring(m) end
        return env
    end

    _G.S2_REGIME_GATE = nil
    local env = gate_env()
    local res = RACE.regime_gate_run(env.rt, env.fs, env.log)
    check("regime gate: off by default (no IPC, no log)", res.ok == true and res.skipped == "off"
        and env.opened == 0 and env.counter_reads == 0 and #env.logs == 0)

    _G.S2_REGIME_GATE = true
    env = gate_env({counters = v1(0x4000, 0x36c540)})
    res = RACE.regime_gate_run(env.rt, env.fs, env.log)
    check("regime gate: fresh 0x4000 in band (reference lines)",
        res.ok == true and res.logOnly == true and res.level == 0x4000 and res.inBand == true
        and res.pagesAbove == 0 and #env.logs == 2
        and env.logs[1] == "The heap window already sits in the shot band; the attempts run unaided."
        and env.logs[2] == "REGIME GATE: level=0x4000 target=0x40000, no phase to run.",
        table.concat(env.logs, " | "))
    check("regime gate: session closed, packet freed, read on own session",
        #env.closed == 1 and env.closed[1] == 0x77 and #env.freed == 1 and env.freed[1] == 0x5000
        and env.counter_session == 0x77 and env.counter_pkt == 0x5000)

    env = gate_env({counters = v1(0x5c000, 0x3a0000)})
    res = RACE.regime_gate_run(env.rt, env.fs, env.log)
    check("regime gate: above band logs log-only verdict", res.ok == true and res.inBand == false
        and res.pagesAbove == 28 and #env.logs == 2
        and env.logs[1] == "The heap window sits 28 pages above the shot band; this gate is log-only, so the attempts run without a drain."
        and env.logs[2] == "REGIME GATE: level=0x5c000 target=0x40000 · log-only (above band by 28 pages; drain not run).",
        table.concat(env.logs, " | "))

    env = gate_env({open_fail = true})
    res = RACE.regime_gate_run(env.rt, env.fs, env.log)
    check("regime gate: session open failure never stops the run", res.ok == true
        and res.error == "fsp-session-open-failed" and #env.logs == 1
        and env.logs[1] == "REGIME GATE: setup failure (fsp-session-open-failed); log-only, continuing."
        and #env.closed == 0 and #env.freed == 0, table.concat(env.logs, " | "))

    env = gate_env({alloc_fail = true})
    res = RACE.regime_gate_run(env.rt, env.fs, env.log)
    check("regime gate: packet buffer failure closes session", res.ok == true
        and res.error == "gate-packet-buffer" and #env.closed == 1 and env.closed[1] == 0x77
        and #env.freed == 0 and env.counter_reads == 0)

    env = gate_env({counters_nil = true})
    res = RACE.regime_gate_run(env.rt, env.fs, env.log)
    check("regime gate: counters unavailable never stops the run", res.ok == true
        and res.error == "counters-unavailable" and res.level == nil and #env.logs == 1
        and env.logs[1] == "REGIME GATE: setup failure (counters-unavailable); log-only, continuing."
        and #env.closed == 1 and #env.freed == 1, table.concat(env.logs, " | "))

    -- format_regime_attempt_line: 1-based vectors -> reference 0-based line
    local line = RACE.format_regime_attempt_line(nil, nil, nil)
    check("regime line: nil state", line ==
        "REGIME: start=unavailable before=unavailable end=unavailable pin=unavailable · pages: candidate=? slots=? · carve=? · alias=none miss=-", line)
    line = RACE.format_regime_attempt_line(
        {heapBaseline = v1(0x14000, 0x3853d0)},
        {pinPhase = {stateAfter = v1(0x4000, 0x381bb0)},
         regimeAliasEntry = v1(0x0, 0x37e710),
         regimeCopyEnd = v1(0x4000, 0x37e550),
         regimeCandidateOpen = {before = v1(0x4000, 0x3853d0), after = v1(0x0, 0x3838a0)},
         regimeBaselinesOpen = {before = v1(0x0, 0x3838a0), after = v1(0x0, 0x3838a0)},
         shotReadback = {state = "aliased", miss = "hit"}},
        {})
    check("regime line: full attempt (reference case 2)", line ==
        "REGIME: start=0x14000 before=0x0 end=0x4000 pin=0x4000 · pages: candidate=-4p slots=0p · carve=one · alias=aliased miss=hit", line)
    line = RACE.format_regime_attempt_line(
        {heapBaseline = v1(0x94000, 0x37e3b0)},
        {pinPhase = {stateAfter = v1(0x68000, 0x37ab90)},
         regimeAliasEntry = v1(0x20000, 0x3776f0),
         regimeCopyEnd = v1(0x20000, 0x377530),
         regimeCandidateOpen = {before = v1(0x60000, 0x37e3b0), after = v1(0x48000, 0x37c880)},
         regimeBaselinesOpen = {before = v1(0x48000, 0x37c880), after = v1(0x20000, 0x3776f0)},
         shotReadback = {state = "original", miss = "total"}}, nil)
    check("regime line: full attempt (reference case 1)", line ==
        "REGIME: start=0x94000 before=0x20000 end=0x20000 pin=0x68000 · pages: candidate=-24p slots=-40p · carve=both · alias=original miss=total", line)

    -- create_config exposes REGIME_GATE independently of S2_DET_WAVE
    _G.S2_DET_WAVE = nil
    _G.S2_REGIME_GATE = true
    local cfg = RACE.create_config(1)
    check("regime gate: create_config sets REGIME_GATE without S2_DET_WAVE",
        cfg.REGIME_GATE == true and cfg.DET_WAVE == false)
    _G.S2_REGIME_GATE = nil
    cfg = RACE.create_config(1)
    check("regime gate: create_config default off", cfg.REGIME_GATE == false)
end

io.write("test_s2_det: " .. tostring(n) .. " checks passed\n")
