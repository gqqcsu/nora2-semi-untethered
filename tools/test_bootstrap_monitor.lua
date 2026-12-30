-- State-machine test for the bootstrap monitor completion predicate.
-- Sequence: HEN Complete(10) -> PluginScan(18) -> plugin Park/Mount..Complete ->
-- finish startup 12..15 -> final Complete(10).

package.path = "./?.lua;" .. (package.path or "")

local KH = require("s2_kh_ro")
local observe = assert(KH.bootstrap_monitor_observe, "bootstrap_monitor_observe export missing")

local function feed(seq, stop_at)
    local st = { seenGameStart = false }
    for i, ev in ipairs(seq) do
        local stop = observe(st, ev[1], ev[2] or 0)
        if i == stop_at then
            assert(stop == true, "expected stop at step " .. i .. " (op=" .. ev[1] .. ")")
            return
        end
        assert(stop == false, "unexpected stop at step " .. i .. " (op=" .. ev[1] .. ")")
    end
    error("sequence ended without expected stop")
end

-- 1. No-plugin happy path: HEN Complete(10) then 18, 12..15, final 10.
feed({
    { 1 }, { 16 }, { 17 }, { 1 }, { 11 }, { 2 }, { 3 }, { 4 }, { 5 }, { 6 }, { 7 }, { 8 }, { 9 },
    { 10 },                       -- HEN complete, must NOT stop
    { 18 }, { 12 }, { 13 }, { 14 }, { 15 },
    { 10 },                       -- final complete
}, 20)

-- 2. Plugin path: intermediate 10s and plugin Park/Mount must not stop.
feed({
    { 10 }, { 18 },
    { 19 }, { 1 }, { 11 }, { 2 }, { 3 }, { 4 }, { 5 }, { 6 }, { 7 }, { 8 }, { 9 }, { 10 },
    { 18 }, { 19 }, { 1 }, { 11 }, { 2 }, { 4 }, { 5 }, { 6 }, { 7 }, { 8 }, { 9 }, { 10 },
    { 12 }, { 13 }, { 14 }, { 15 },
    { 10 },
}, 31)

-- 3. Missed GameStart(15) but GameConfig(12) seen: final 10 still stops.
feed({ { 10 }, { 18 }, { 12 }, { 10 } }, 4)

-- 4. Error result stops immediately even before any 12..15.
feed({ { 1 }, { 2 }, { 4 }, { 6 }, { 7 }, { 4, 0xea01 } }, 6)

-- 5. A 10 after only 12..15 is final; a 10 before them is never final.
feed({ { 10 }, { 10 }, { 12 }, { 10 } }, 4)

-- 6. Round 9: a quiet 10 with a published pid is final even when 12..15 were
--    missed (state.pid = output.process_id, state.now = ms clock).
do
    local st = { seenGameStart = false, quietMs = 3000 }
    assert(observe(st, 8, 0) == false)
    st.pid = 223
    st.now = 1000
    assert(observe(st, 10, 0) == false)        -- first 10 with pid: timer starts
    st.now = 3999
    assert(observe(st, 10, 0) == false)        -- 2999 ms quiet
    st.now = 4000
    assert(observe(st, 10, 0) == true and st.quietFinal == true)  -- 3000 ms: final
end

-- 7. No pid: a quiet 10 never stops. Leaving 10 resets the timer.
do
    local st = { seenGameStart = false, quietMs = 1000, pid = 0 }
    st.now = 0
    assert(observe(st, 10, 0) == false)
    st.now = 5000
    assert(observe(st, 10, 0) == false)
    st.pid = 5
    st.now = 5000
    assert(observe(st, 10, 0) == false)
    st.now = 5500
    assert(observe(st, 18, 0) == false)        -- op left 10: timer reset
    st.now = 6000
    assert(observe(st, 10, 0) == false)
    st.now = 6999
    assert(observe(st, 10, 0) == false)
    st.now = 7000
    assert(observe(st, 10, 0) == true)
end

print("BOOTSTRAP_MONITOR_TEST_PASS")
