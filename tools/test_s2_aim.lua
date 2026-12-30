-- test_s2_aim.lua — offline unit tests for s2_aim.lua (Phase 2a scaffolding)
-- Run: lua5.1 ../tools/test_s2_aim.lua   (from the lua/ directory)

local A = require("s2_aim")

local n = 0
local function check(name, cond, detail)
    n = n + 1
    if not cond then
        io.stderr:write("FAIL: " .. name .. (detail and (" :: " .. tostring(detail)) or "") .. "\n")
        os.exit(1)
    end
end

-- predict_marker_offset
check("aim r2/c8 = 0x670", A.predict_marker_offset({runPages = 2, guardChunks = 8}) == 0x670)
check("aim r3/c8 = 0x1670", A.predict_marker_offset({runPages = 3, guardChunks = 8}) == 0x1670)
check("aim r4/c8 = 0x2670", A.predict_marker_offset({runPages = 4, guardChunks = 8}) == 0x2670)
check("aim r1/c8 = 0 (past array)", A.predict_marker_offset({runPages = 1, guardChunks = 8}) == 0)
check("aim r2/c0 = 0x2000", A.predict_marker_offset({runPages = 2, guardChunks = 0}) == 0x2000)
check("aim r2/c10 = 0 (whole run carved)", A.predict_marker_offset({runPages = 2, guardChunks = 10}) == 0)
check("aim r3/c10 = 0x1000", A.predict_marker_offset({runPages = 3, guardChunks = 10}) == 0x1000)
check("aim invalid runPages", A.predict_marker_offset({runPages = 0, guardChunks = 8}) == 0)
check("aim non-int chunks", A.predict_marker_offset({runPages = 2, guardChunks = 1.5}) == 0)
check("aim r2/c6 = 0xcd0", A.predict_marker_offset({runPages = 2, guardChunks = 6}) == 0xcd0)

-- is_safe_dose
check("safe r2/c8", A.is_safe_dose({runPages = 2, guardChunks = 8}) == true)
check("safe r3/c10", A.is_safe_dose({runPages = 3, guardChunks = 10}) == true)
check("unsafe r1/c8", A.is_safe_dose({runPages = 1, guardChunks = 8}) == false)
check("unsafe r3/c8", A.is_safe_dose({runPages = 3, guardChunks = 8}) == false)

-- plan_aim_ladder: default (4 guards -> 8 chunks, maxRunPages 3)
local ladder = A.plan_aim_ladder()
check("ladder len 2", #ladder == 2, #ladder)
check("ladder[1] r2 aim 0x670", ladder[1].runPages == 2 and ladder[1].aim == 0x670
    and ladder[1].guardCount == 4 and ladder[1].guardChunks == 8
    and ladder[1].carvedPages == 1 and ladder[1].chunkIndex == 3)
check("ladder[2] r3 aim 0x1670", ladder[2].runPages == 3 and ladder[2].aim == 0x1670)
local ladder4 = A.plan_aim_ladder({maxRunPages = 4})
check("ladder maxRun4 has 0x2670", #ladder4 == 3 and ladder4[3].aim == 0x2670)

-- payload_bytes_for_aim
check("bytes aim 0x670 -> 0x1000", A.payload_bytes_for_aim(0x670) == 0x1000)
check("bytes aim 0x1670 -> 0x1800", A.payload_bytes_for_aim(0x1670) == 0x1800)
check("bytes aim 0 -> 0", A.payload_bytes_for_aim(0) == 0)
check("bytes aim 0x7ed -> 0x1000", A.payload_bytes_for_aim(0x7ed) == 0x1000)
check("bytes aim 0xfed -> 0x1000", A.payload_bytes_for_aim(0xfed) == 0x1000)
check("bytes aim 0xfee -> 0x1800", A.payload_bytes_for_aim(0xfee) == 0x1800)

-- resolve_burst_pages
local S = A.BURST_PAGE_SCHEDULE
check("burst len 6", #S == 6 and S[1] == 0 and S[6] == 5)
check("burst attempt1 = 0", A.resolve_burst_pages(S, 1) == 0)
check("burst attempt2 = 1", A.resolve_burst_pages(S, 2) == 1)
check("burst attempt6 = 5", A.resolve_burst_pages(S, 6) == 5)
check("burst attempt7 = 0 (wraps)", A.resolve_burst_pages(S, 7) == 0)
check("burst empty = 0", A.resolve_burst_pages({}, 3) == 0)

-- next_shot_streak
local st = A.next_shot_streak({shorts = 0, verdict = "short", needed = 1})
check("streak short 1/1 confirmed", st.shorts == 1 and st.confirmed == true)
st = A.next_shot_streak({shorts = 4, verdict = "short", needed = 6})
check("streak short 5/6 not confirmed", st.shorts == 5 and st.confirmed == false)
st = A.next_shot_streak({shorts = 5, verdict = "short", needed = 6})
check("streak short 6/6 confirmed", st.shorts == 6 and st.confirmed == true)
st = A.next_shot_streak({shorts = 5, verdict = "hit", needed = 6})
check("streak hit resets", st.shorts == 0 and st.confirmed == false)

-- is_shot_safe_across_runs
local safe = A.is_shot_safe_across_runs({aim = 0x670, guardChunks = 8, targetRunPages = 2})
check("across-runs 0x670 r2 ok", safe.ok == true and #safe.crossed == 0)
local cross = A.is_shot_safe_across_runs({aim = 0x2670, guardChunks = 8, targetRunPages = 4})
check("across-runs 0x2670 r4 crosses", cross.ok == false and cross.reason == "crosses-run"
    and #cross.crossed == 2 and cross.crossed[1] == 2 and cross.crossed[2] == 3, #cross.crossed)
local over = A.is_shot_safe_across_runs({aim = 0x1670, guardChunks = 10, targetRunPages = 3})
check("across-runs 10 chunks over-carves r2", over.ok == false and over.crossed[1] == 2)
local noaim = A.is_shot_safe_across_runs({aim = 0, guardChunks = 8, targetRunPages = 2})
check("across-runs no-aim", noaim.ok == false and noaim.reason == "no-aim")

-- plan_safe_shots (reference default: maxRunPages 4, maxGuards 4, preference [3,2,4,1])
local ps = A.plan_safe_shots()
check("safe shots len 2", #ps.shots == 2, #ps.shots)
check("safe shots[1] r2 aim 0x670 g4", ps.shots[1].runPages == 2 and ps.shots[1].aim == 0x670 and ps.shots[1].guardCount == 4)
check("safe shots[2] r1 aim 0x340 g2", ps.shots[2].runPages == 1 and ps.shots[2].aim == 0x340 and ps.shots[2].guardCount == 2)
check("safe unreachable 3,4", #ps.unreachable == 2 and ps.unreachable[1] == 3 and ps.unreachable[2] == 4)

-- Phase 2.3: SHOT_PLAN_GUARD_DELAYS (reference config.mjs:1063)
local GD = A.SHOT_PLAN_GUARD_DELAYS
check("guard delays len 7 ascending", #GD == 7 and GD[1] == 100000 and GD[4] == 250000
    and GD[7] == 400000 and GD[2] > GD[1] and GD[3] > GD[2] and GD[4] > GD[3]
    and GD[5] > GD[4] and GD[6] > GD[5] and GD[7] > GD[6])

-- plan_shot_composition (reference planShotComposition + test-shot-plan.mjs)
local function seq_eq(t, expect)
    if type(t) ~= "table" or #t ~= #expect then return false end
    for i = 1, #expect do if t[i] ~= expect[i] then return false end end
    return true
end
local c0 = A.plan_shot_composition({guardCount = 4, aim = 0x670})
check("comp rung0 exists", c0 ~= nil)
check("comp rung0 payload/pieces", c0.payloadBytes == 0x1000 and c0.pieces == 2,
    c0.payloadBytes)
check("comp rung0 frag", seq_eq(c0.fragmentRoles, {2}))
check("comp rung0 spare", seq_eq(c0.spareRoles, {3, 4, 5}))
check("comp rung0 guards", seq_eq(c0.guardRoles, {7, 8, 10, 11}))
local c1 = A.plan_shot_composition({guardCount = 4, aim = 0x1670})
check("comp rung1 payload/pieces", c1 ~= nil and c1.payloadBytes == 0x1800 and c1.pieces == 3)
check("comp rung1 frag", seq_eq(c1.fragmentRoles, {2, 3}))
check("comp rung1 spare", seq_eq(c1.spareRoles, {4, 5}))
check("comp rung1 guards", seq_eq(c1.guardRoles, {7, 8, 10, 11}))
local c7 = A.plan_shot_composition({guardCount = 7, aim = 0x340})
check("comp g7 payload/pieces", c7 ~= nil and c7.payloadBytes == 0x1000 and c7.pieces == 2)
check("comp g7 frag/spare/guards", seq_eq(c7.fragmentRoles, {2}) and seq_eq(c7.spareRoles, {})
    and seq_eq(c7.guardRoles, {3, 4, 5, 7, 8, 10, 11}))
local c6 = A.plan_shot_composition({guardCount = 6, aim = 0x9a0})
check("comp g6/0x9a0", c6 ~= nil and c6.payloadBytes == 0x1000 and seq_eq(c6.fragmentRoles, {2})
    and seq_eq(c6.spareRoles, {5}) and seq_eq(c6.guardRoles, {3, 4, 7, 8, 10, 11}))
local c5 = A.plan_shot_composition({guardCount = 5, aim = 0x1000})
check("comp g5/0x1000", c5 ~= nil and c5.payloadBytes == 0x1800 and seq_eq(c5.fragmentRoles, {2, 3})
    and seq_eq(c5.spareRoles, {5}) and seq_eq(c5.guardRoles, {4, 7, 8, 10, 11}))
-- the composition launches all 13 slots exactly once (reference test-loop)
for _, cc in ipairs({{4, 0x670}, {4, 0x1670}, {5, 0x1000}, {6, 0x9a0}, {7, 0x340}}) do
    local comp = A.plan_shot_composition({guardCount = cc[1], aim = cc[2]})
    local launched, seen, dup = {0, 1}, {}, false
    for _, r in ipairs(comp.fragmentRoles) do launched[#launched + 1] = r end
    for _, r in ipairs(comp.spareRoles) do launched[#launched + 1] = r end
    launched[#launched + 1] = 6
    launched[#launched + 1] = 9
    for _, r in ipairs(comp.guardRoles) do launched[#launched + 1] = r end
    launched[#launched + 1] = 12
    for _, r in ipairs(launched) do
        if seen[r] then dup = true end
        seen[r] = true
    end
    local count = 0
    for _ in pairs(seen) do count = count + 1 end
    check("comp launches 13 unique g" .. cc[1] .. " aim 0x" .. string.format("%x", cc[2]),
        #launched == 13 and count == 13 and not dup, #launched)
    check("comp last guard 11 g" .. cc[1], comp.guardRoles[#comp.guardRoles] == 11)
    local delays = {}
    for k = 1, #comp.guardRoles do delays[k] = k * 50000 end
    local vg = A.validate_guard_plan({guardRoles = comp.guardRoles,
        guardDelays = delays,
        workerRoles = launched, candidateReadInWave = false, candidateReadRole = 7,
        fragmentRoles = comp.fragmentRoles})
    check("comp validates g" .. cc[1], vg.ok == true, vg.error)
end
check("comp g9 nil", A.plan_shot_composition({guardCount = 9, aim = 0x340}) == nil)
check("comp g2 nil", A.plan_shot_composition({guardCount = 2, aim = 0x340}) == nil)
check("comp aim0 nil", A.plan_shot_composition({guardCount = 4, aim = 0}) == nil)
check("comp g0 nil", A.plan_shot_composition({guardCount = 0, aim = 0x670}) == nil)

-- validate_guard_plan (reference test-guard-plan.mjs rejections)
local shipped = {guardRoles = {7, 8, 10, 11}, guardDelays = {100000, 150000, 200000, 250000},
    workerRoles = {0, 1, 2, 3, 6, 9, 7, 8, 10, 11, 12}, candidateReadInWave = false,
    candidateReadRole = 7, fragmentRoles = {2, 3, 4, 5}}
check("guard shipped ok", A.validate_guard_plan(shipped).ok == true)
local function with(over)
    local t = {}
    for k, v in pairs(shipped) do t[k] = v end
    for k, v in pairs(over or {}) do t[k] = v end
    return t
end
check("guard empty", A.validate_guard_plan(with({guardRoles = {}})).error == "guard-roles-empty")
check("guard duplicate", A.validate_guard_plan(with({guardRoles = {10, 10}, guardDelays = {1, 2}})).error
    == "guard-role-duplicate")
check("guard trigger slot", A.validate_guard_plan(with({guardRoles = {10, 12}, guardDelays = {1, 2}})).error
    == "guard-role-not-a-rename-slot:12")
check("guard fragment slot", A.validate_guard_plan(with({guardRoles = {4}, guardDelays = {1}})).error
    == "guard-role-owns-path-piece:4")
check("guard delays descend", A.validate_guard_plan(with({guardRoles = {10, 11}, guardDelays = {2, 1}})).error
    == "guard-delays-not-ascending")
check("guard delays length", A.validate_guard_plan(with({guardRoles = {10, 11}, guardDelays = {1}})).error
    == "guard-delays-length")
check("guard not launched", A.validate_guard_plan(with({guardRoles = {8}, guardDelays = {1},
    workerRoles = {0, 1, 2, 3, 6, 9, 7, 10, 11, 12}})).error == "guard-role-not-launched:8")
check("guard owns candidate read", A.validate_guard_plan(with({guardRoles = {7}, guardDelays = {1},
    candidateReadInWave = true, candidateReadRole = 7})).error == "guard-role-owns-candidate-read:7")

-- classify_shot_verdict (reference test-shot-plan.mjs:312-318)
check("verdict aliased=hit", A.classify_shot_verdict({state = "aliased"}) == "hit")
check("verdict original/total=short", A.classify_shot_verdict({state = "original", miss = "total"}) == "short")
check("verdict original/band=cross", A.classify_shot_verdict({state = "original", miss = "band"}) == "cross")
check("verdict displaced=cross", A.classify_shot_verdict({state = "displaced"}) == "cross")
check("verdict unavailable=unreadable", A.classify_shot_verdict({state = "unavailable"}) == "unreadable")
check("verdict unexpected=unreadable", A.classify_shot_verdict({state = "unexpected"}) == "unreadable")
check("verdict nil=unreadable", A.classify_shot_verdict(nil) == "unreadable")

-- advance_shot_plan (1-based Lua)
local shots = {{runPages = 3, aim = 0x340}, {runPages = 2, aim = 0x670}}
local adv = A.advance_shot_plan({shots = shots, index = 1, verdict = "short"})
check("advance short 1->2", adv.action == "advance" and adv.index == 2)
adv = A.advance_shot_plan({shots = shots, index = 2, verdict = "short"})
check("advance short last=stop", adv.action == "stop" and adv.reason == "no-safe-rung-left")
adv = A.advance_shot_plan({shots = shots, index = 1, verdict = "hit"})
check("advance hit=done", adv.action == "done")
adv = A.advance_shot_plan({shots = shots, index = 1, verdict = "cross"})
check("advance cross=abort", adv.action == "abort" and adv.reason == "cross")
adv = A.advance_shot_plan({shots = shots, index = 1, verdict = "unreadable"})
check("advance unreadable=abort", adv.action == "abort")
adv = A.advance_shot_plan({shots = shots, index = 3, verdict = "short"})
check("advance out of range=stop", adv.action == "stop" and adv.reason == "shot-plan-exhausted")

-- plan_next_attempt_config (reference test-shot-plan.mjs:333-378)
local function pac_eq(r, ca, rl, armed)
    return r.configAttempt == ca and r.replaysLeft == rl and r.armed == armed
end
check("pac short full -> +1", pac_eq(A.plan_next_attempt_config({configAttempt = 1, verdict = "short",
    copyComplete = true}), 2, 0, false))
check("pac short incomplete stays", pac_eq(A.plan_next_attempt_config({configAttempt = 1, verdict = "short",
    copyComplete = false}), 1, 0, false))
check("pac unreadable stays", pac_eq(A.plan_next_attempt_config({configAttempt = 2, verdict = "unreadable"}), 2, 0, false))
check("pac nil verdict stays", pac_eq(A.plan_next_attempt_config({configAttempt = 2, verdict = nil}), 2, 0, false))
check("pac cross stays", pac_eq(A.plan_next_attempt_config({configAttempt = 2, verdict = "cross"}), 2, 0, false))
check("pac short no doseProof stays", pac_eq(A.plan_next_attempt_config({configAttempt = 1, verdict = "short",
    copyComplete = true, doseProof = false}), 1, 0, false))
check("pac hit stays", pac_eq(A.plan_next_attempt_config({configAttempt = 2, verdict = "hit"}), 2, 0, false))
check("pac hit replay arm", pac_eq(A.plan_next_attempt_config({configAttempt = 2, verdict = "hit",
    hitNeedsReplay = true, replayLimit = 2}), 2, 2, true))
check("pac hit replay 2->1", pac_eq(A.plan_next_attempt_config({configAttempt = 2, verdict = "hit",
    replaysLeft = 2, hitNeedsReplay = true}), 2, 1, false))
check("pac hit replay 1->0", pac_eq(A.plan_next_attempt_config({configAttempt = 2, verdict = "hit",
    replaysLeft = 1, hitNeedsReplay = true}), 2, 0, false))
check("pac hit replay limit 0", pac_eq(A.plan_next_attempt_config({configAttempt = 2, verdict = "hit",
    hitNeedsReplay = true, replayLimit = 0}), 2, 0, false))
check("pac short after replay moves on", pac_eq(A.plan_next_attempt_config({configAttempt = 2,
    verdict = "short", replaysLeft = 1}), 3, 0, false))

-- describe_dose (reference test-shot-plan.mjs:508-545)
local d = A.describe_dose({roleTimings = {
    guard0 = {relStartUs = -420, relEndUs = 260, durationUs = 680},
    guard1 = {relStartUs = -300, relEndUs = 180, durationUs = 480},
    frag2 = {relStartUs = -700, relEndUs = -40, durationUs = 660},
    filler1 = {relStartUs = 120, relEndUs = 400, durationUs = 280},
}, guardLabels = {"guard0", "guard1", "frag2", "filler1", "filler0"}})
check("dose guardCount 5", d.guardCount == 5)
check("dose liveCount 2", d.liveCount == 2)
check("dose chunks 4", d.chunks == 4 and d.expectedChunks == 10)
check("dose gone frag2 -40", #d.gone == 1 and d.gone[1].label == "frag2" and d.gone[1].atUs == -40)
check("dose late filler1", #d.late == 1 and d.late[1].label == "filler1")
check("dose unknown filler0", #d.unknown == 1 and d.unknown[1].label == "filler0")
local dfull = A.describe_dose({roleTimings = {
    guard0 = {relStartUs = -1, relEndUs = 1}, guard1 = {relStartUs = -1, relEndUs = 1}},
    guardLabels = {"guard0", "guard1"}})
check("dose full live 2 chunks==expected", dfull.liveCount == 2 and dfull.chunks == dfull.expectedChunks)
local db = A.describe_dose({roleTimings = {guard0 = {relStartUs = 0, relEndUs = 300}},
    guardLabels = {"guard0"}})
check("dose start 0 is late", db.liveCount == 0 and #db.late == 1 and db.late[1].label == "guard0")
local de = A.describe_dose({roleTimings = nil, guardLabels = {"guard0"}})
check("dose no timings 0 chunks", de.liveCount == 0 and de.chunks == 0)
local d4 = A.describe_dose({roleTimings = {
    filler0 = {relStartUs = -10, relEndUs = 5}, filler1 = {relStartUs = -9, relEndUs = 4},
    guard0 = {relStartUs = -8, relEndUs = 3}, guard1 = {relStartUs = -7, relEndUs = 2}},
    guardLabels = {"filler0", "filler1", "guard0", "guard1"}})
check("dose shot 4 guards live 8/8", d4.liveCount == 4 and d4.chunks == 8 and d4.expectedChunks == 8)

-- ---------------------------------------------------------------------------
-- Phase 2.4: build_shot_plan / format_shot_rung / decide_next_shot / explain_config_hold
-- ---------------------------------------------------------------------------
check("p24: HIT_REPLAY_ATTEMPTS 2", A.HIT_REPLAY_ATTEMPTS == 2)
check("p24: STOP_ON_DISPLACED_READBACK true", A.STOP_ON_DISPLACED_READBACK == true)

local plan = A.build_shot_plan()
check("plan: two rungs", #plan.shots == 2 and #plan.unreachable == 0)
local s1, s2 = plan.shots[1], plan.shots[2]
check("plan: rung 1 run 2 aim 0x670 payload 0x1000", s1.runPages == 2 and s1.aim == 0x670
    and s1.guardCount == 4 and s1.payloadBytes == 0x1000 and #s1.fragmentRoles == 1
    and s1.fragmentRoles[1] == 2 and #s1.guardRoles == 4 and s1.guardRoles[4] == 11)
check("plan: rung 2 run 3 aim 0x1670 payload 0x1800", s2.runPages == 3 and s2.aim == 0x1670
    and s2.guardCount == 4 and s2.payloadBytes == 0x1800 and #s2.fragmentRoles == 2
    and s2.fragmentRoles[2] == 3 and #s2.guardRoles == 4 and s2.guardRoles[1] == 7)
check("plan: starts at rung 0, holds/stops after hit, 6 confirmations",
    plan.index == 1 and plan.holdAfterHit == true and plan.stopAfterHit == true
    and plan.hit == false and plan.confirmations == 6 and plan.shorts == 0
    and plan.lastRungRetries == nil)
check("plan: startRung 1 -> index 2", A.build_shot_plan({startRung = 1}).index == 2)
check("plan: startRung clamps high", A.build_shot_plan({startRung = 99}).index == 2)
check("plan: startRung clamps low", A.build_shot_plan({startRung = -3}).index == 1)
check("plan: confirmations override", A.build_shot_plan({confirmations = 2}).confirmations == 2)
check("plan: confirmations floor 1", A.build_shot_plan({confirmations = 0}).confirmations == 1)
local planu = A.build_shot_plan({unreachable = {1}})
check("plan: unreachable carried", #planu.unreachable == 1 and planu.unreachable[1] == 1)
local plan_bad = A.build_shot_plan({guardCount = 1})
check("plan: over-budget rungs unreachable, no shots",
    #plan_bad.shots == 0 and #plan_bad.unreachable == 3 and plan_bad.unreachable[1] == 1
    and plan_bad.unreachable[3] == 3)

check("rung text: exact reference line",
    A.format_shot_rung(s2, {shots = plan.shots, index = 2, unreachable = {}}) ==
    "Safe shot 2/2: run 3 · 4 guards (slots 7,8,10,11) · aim 0x1670 · payload 0x1800 · 2 path pieces")
check("rung text: unreachable suffix",
    A.format_shot_rung(s1, {shots = plan.shots, index = 1, unreachable = {1, 4}}) ==
    "Safe shot 1/2: run 2 · 4 guards (slots 7,8,10,11) · aim 0x670 · payload 0x1000 · 1 path pieces · no safe rung for run 1,4 at this guard budget")

-- decide_next_shot
check("decide: nil plan -> nil", A.decide_next_shot({plan = nil, verdict = "short"}) == nil)
check("decide: empty plan -> nil", A.decide_next_shot({plan = {shots = {}}, verdict = "short"}) == nil)
check("decide: nil verdict -> nil", A.decide_next_shot({plan = A.build_shot_plan(), verdict = nil}) == nil)

local p = A.build_shot_plan()
local d = A.decide_next_shot({plan = p, verdict = "short"})
check("decide: short 1/6 holds rung", d.action == "hold" and p.index == 1 and p.shorts == 1
    and d.message == "Safe shot read back short on run 2 · 4 guards · aim 0x670 (1/6 confirmations): the rung stays until the short repeats, because one attempt is one measurement and the layout can move between them.",
    d and d.message)

p = A.build_shot_plan({confirmations = 1})
d = A.decide_next_shot({plan = p, verdict = "short"})
check("decide: confirmed short advances", d.action == "advance" and p.index == 2 and p.shorts == 0
    and d.message == "Safe shot read back short on run 2 · 4 guards · aim 0x670: the array is intact, so the next attempt targets run 3 with 4 guards at aim 0x1670.",
    d and d.message)

p = A.build_shot_plan({confirmations = 1})
d = A.decide_next_shot({plan = p, verdict = "hit", addressAttempted = true})
check("decide: hit with address attempted -> no stop", d == nil and p.hit == true and p.shorts == 0)
p = A.build_shot_plan({confirmations = 1})
d = A.decide_next_shot({plan = p, verdict = "hit", addressAttempted = false, searchBlind = false})
check("decide: bare hit stops", d.action == "stop" and p.hit == true
    and d.message == "Safe shot hit on run 2 · 4 guards · aim 0x670: the rung is proven, so the run stops here instead of firing the remaining attempts at the same aim.",
    d and d.message)
p = A.build_shot_plan({confirmations = 1})
d = A.decide_next_shot({plan = p, verdict = "hit", addressAttempted = false, searchBlind = true})
check("decide: hit with blind search is replayed, not stopped", d == nil and p.hit == true)

p = A.build_shot_plan({confirmations = 1})
p.hit = true
d = A.decide_next_shot({plan = p, verdict = "short"})
check("decide: short after hit holds the hit rung", d.action == "hold" and p.index == 1
    and d.message == "Safe shot read back short on run 2 · 4 guards · aim 0x670: the rung already hit, so it is held instead of climbing to a longer aim.",
    d and d.message)

p = A.build_shot_plan({startRung = 1, confirmations = 1})
d = A.decide_next_shot({plan = p, verdict = "short"})
check("decide: last rung short -> retry 1 left", d.action == "hold" and p.index == 2
    and p.lastRungRetries == 1 and p.shorts == 1
    and d.message == "Safe shot read back short on run 3 · 4 guards · aim 0x1670: the last rung is retried instead of aiming longer (1 retries left).",
    d and d.message)
d = A.decide_next_shot({plan = p, verdict = "short"})
check("decide: last rung short -> retry 0 left", d.action == "hold" and p.lastRungRetries == 0
    and d.message == "Safe shot read back short on run 3 · 4 guards · aim 0x1670: the last rung is retried instead of aiming longer (0 retries left).",
    d and d.message)
d = A.decide_next_shot({plan = p, verdict = "short"})
check("decide: last rung short -> stop", d.action == "stop"
    and d.message == "Safe shot read back short on run 3 · 4 guards · aim 0x1670 and no rung is left: every planned shape missed, so the wave stopped instead of aiming longer. State is safe to restart.",
    d and d.message)

p = A.build_shot_plan({confirmations = 1})
d = A.decide_next_shot({plan = p, verdict = "short", canaryDamage = true})
check("decide: short with canary damage aborts before streak", d.action == "abort" and p.shorts == 0
    and d.message == "Safe shot read back short on run 2, but the canary moved: the write may have landed past the primed slots. Stopping instead of climbing to a longer aim. Reboot the console hard before the next run.",
    d and d.message)

p = A.build_shot_plan({confirmations = 1})
d = A.decide_next_shot({plan = p, verdict = "cross"})
check("decide: cross aborts", d.action == "abort" and p.shorts == 0
    and d.message == "Safe shot readback is cross on run 2 · 4 guards · aim 0x670: the copy may have entered the descriptor array, so the run stops here instead of firing a longer aim. Reboot the console hard (hold power 15 seconds) before the next run.",
    d and d.message)
p = A.build_shot_plan({confirmations = 1})
d = A.decide_next_shot({plan = p, verdict = "unreadable"})
check("decide: unreadable aborts", d.action == "abort"
    and string.find(d.message, "Safe shot readback is unreadable on run 2", 1, true) ~= nil)

-- explain_config_hold
check("hold: hit", A.explain_config_hold({configAttempt = 3, verdict = "hit"}) ==
    "Safe shot hit: the sweep holds configuration 3 because the hit landed when the run was exactly the dose, and one more held page would be the over-carve.")
check("hold: unreadable", A.explain_config_hold({configAttempt = 2, verdict = "unreadable",
    copyStepsCompleted = 2, copyStepsExpected = 7}) ==
    "Attempt read no usable verdict (unreadable · copy-steps=2/7), so the sweep holds configuration 2 instead of charging another page on it.")
check("hold: short without dose proof", A.explain_config_hold({configAttempt = 1, verdict = "short",
    copyStepsCompleted = 7, copyStepsExpected = 7, doseProof = false, doseWaves = 5}) ==
    "Safe shot read short, but no copy wave carried the full dose (0 of 5 waves), so the sweep holds configuration 1 instead of charging a page on a short that only proves the dose was small.")
check("hold: short with incomplete copy", A.explain_config_hold({configAttempt = 4, verdict = "short",
    copyStepsCompleted = 3, copyStepsExpected = 7, doseProof = true}) ==
    "Safe shot read short, but the copy stopped at 3/7 steps, so the sweep holds configuration 4 instead of charging another page on an incomplete proof.")

-- Phase 2.5: regime gate (reference steps/regime.mjs + log-format.mjs formatRegimeLine)
check("regime: constants", A.REGIME_TARGET_C3 == 0x40000 and A.REGIME_DRAIN_MAX_CYCLES == 8
    and A.REGIME_DRAIN_FILE_BYTES == 0x700000 and A.REGIME_DRAIN_SAVE_GUARD_BYTES == 0x1000000
    and A.REGIME_READFILL_BLOCK_BYTES == 0x28000 and A.REGIME_READFILL_POLL_BYTES == 0x400000
    and A.REGIME_READFILL_MAX_BYTES == 0x6000000
    and A.REGIME_BAND_LOW_C3 == 0x4000 and A.REGIME_BAND_HIGH_C3 == 0x4c000)

local function rvec(c3, c5, c4, c9)
    local fields = {}
    for i = 0, 15 do fields[i] = 0 end
    fields[3] = c3
    fields[4] = c4 or 0
    fields[5] = c5
    fields[9] = c9 or 0
    return fields
end

check("regime: heap_counter_at / format_heap_counter",
    A.heap_counter_at(rvec(0x4000, 0x36c540), 3) == 0x4000
    and A.heap_counter_at(nil, 3) == nil and A.heap_counter_at({}, 3) == nil
    and A.format_heap_counter(0x4000) == "0x4000" and A.format_heap_counter(0) == "0x0"
    and A.format_heap_counter(nil) == "unavailable")
local one_based = {}
for i = 1, 16 do one_based[i] = 0 end
one_based[4] = 0x94000
one_based[6] = 0x37e3b0
local conv = A.regime_vector_from_1based(one_based)
check("regime: 1-based -> 0-based vector", conv[3] == 0x94000 and conv[5] == 0x37e3b0
    and conv[4] == 0 and conv[15] == 0 and A.regime_vector_from_1based(nil) == nil)
check("regime: heap baseline line", A.format_heap_baseline_line(rvec(0x4000, 0x36c540, 0x0, 0x1f48000)) ==
    "Heap baseline: counter5=0x36c540 · state=0x4000 · c4=0x0 · c9=0x1f48000")
check("regime: heap baseline line unavailable", A.format_heap_baseline_line(nil) ==
    "Heap baseline: counter5=unavailable · state=unavailable · c4=unavailable · c9=unavailable")

-- reference tools/test-log-state.mjs regime line cases (exact strings)
check("regime: line carve=both (reference case 1)", A.format_regime_line({
    baselineVector = rvec(0x94000, 0x37e3b0), aliasEntryState = rvec(0x20000, 0x3776f0),
    copyEndState = rvec(0x20000, 0x377530), pinStateAfter = rvec(0x68000, 0x37ab90),
    candidateOpenCounters = {before = rvec(0x60000, 0x37e3b0), after = rvec(0x48000, 0x37c880)},
    baselinesOpenCounters = {before = rvec(0x48000, 0x37c880), after = rvec(0x20000, 0x3776f0)},
    aliasReadbackState = "original", aliasReadbackMiss = "total"}) ==
    "REGIME: start=0x94000 before=0x20000 end=0x20000 pin=0x68000 · pages: candidate=-24p slots=-40p · carve=both · alias=original miss=total")
check("regime: line carve=one (reference case 2)", A.format_regime_line({
    baselineVector = rvec(0x14000, 0x3853d0), aliasEntryState = rvec(0x0, 0x37e710),
    copyEndState = rvec(0x4000, 0x37e550), pinStateAfter = rvec(0x4000, 0x381bb0),
    candidateOpenCounters = {before = rvec(0x4000, 0x3853d0), after = rvec(0x0, 0x3838a0)},
    baselinesOpenCounters = {before = rvec(0x0, 0x3838a0), after = rvec(0x0, 0x3838a0)},
    aliasReadbackState = "aliased", aliasReadbackMiss = "hit"}) ==
    "REGIME: start=0x14000 before=0x0 end=0x4000 pin=0x4000 · pages: candidate=-4p slots=0p · carve=one · alias=aliased miss=hit")
check("regime: line empty state", A.format_regime_line({}) ==
    "REGIME: start=unavailable before=unavailable end=unavailable pin=unavailable · pages: candidate=? slots=? · carve=? · alias=none miss=-")
check("regime: line nil state", string.find(A.format_regime_line(nil), "alias=none miss=-", 1, true) ~= nil)
check("regime: line carve=none", string.find(A.format_regime_line({
    candidateOpenCounters = {before = rvec(0x60000, 1), after = rvec(0x60000, 1)},
    baselinesOpenCounters = {before = rvec(0x60000, 1), after = rvec(0x60000, 1)},
    aliasReadbackState = "original"}),
    "carve=none · alias=original miss=-", 1, true) ~= nil)
check("regime: line non-whole page step stays ?", string.find(A.format_regime_line({
    candidateOpenCounters = {before = rvec(0x60000, 1), after = rvec(0x48001, 1)},
    baselinesOpenCounters = {before = rvec(0x48000, 1), after = rvec(0x20000, 1)}}),
    "pages: candidate=? slots=-40p · carve=?", 1, true) ~= nil)

-- gate decision (reference runRegimeGate: level <= target is the in-band no-op)
local ev = A.regime_gate_eval(nil)
check("regime gate: unavailable", ev.ok == false and ev.error == "counters-unavailable" and ev.target == 0x40000)
ev = A.regime_gate_eval(0x4000)
check("regime gate: fresh 0x4000 in band", ev.ok == true and ev.inBand == true and ev.pagesAbove == 0)
ev = A.regime_gate_eval(0x40000)
check("regime gate: target is inclusive", ev.ok == true and ev.inBand == true and ev.pagesAbove == 0)
ev = A.regime_gate_eval(0x5c000)
check("regime gate: 0x5c000 is 28 pages above", ev.ok == true and ev.inBand == false and ev.pagesAbove == 28)
ev = A.regime_gate_eval(0x4c000, 0x40000)
check("regime gate: 0x4c000 is 12 pages above", ev.inBand == false and ev.pagesAbove == 12)

local lines = A.format_regime_gate_lines(0x4000, 0x40000, {logOnly = true})
check("regime gate: in-band lines (reference text)",
    #lines == 2 and lines[1] == "The heap window already sits in the shot band; the attempts run unaided."
    and lines[2] == "REGIME GATE: level=0x4000 target=0x40000, no phase to run.")
lines = A.format_regime_gate_lines(0x5c000, 0x40000, {logOnly = true})
check("regime gate: above-band log-only lines",
    #lines == 2
    and lines[1] == "The heap window sits 28 pages above the shot band; this gate is log-only, so the attempts run without a drain."
    and lines[2] == "REGIME GATE: level=0x5c000 target=0x40000 · log-only (above band by 28 pages; drain not run).")
lines = A.format_regime_gate_lines(0x5c000, 0x40000, {logOnly = false})
check("regime gate: above-band drain lines (reference text)",
    lines[1] == "The heap window sits 28 pages above the shot band; closing it before the attempts."
    and lines[2] == "REGIME GATE: level=0x5c000 target=0x40000.")
lines = A.format_regime_gate_lines(nil, 0x40000, {logOnly = true})
check("regime gate: unavailable line", #lines == 1
    and lines[1] == "REGIME GATE: setup failure (counters-unavailable); log-only, continuing.")
lines = A.format_regime_gate_lines(nil, 0x40000, {logOnly = true, error = "fsp-session-open-failed"})
check("regime gate: named setup failure", #lines == 1
    and lines[1] == "REGIME GATE: setup failure (fsp-session-open-failed); log-only, continuing.")
lines = A.format_regime_gate_lines(0x40800, nil, {logOnly = true})
check("regime gate: fractional pages", lines[1] ==
    "The heap window sits 0.5 pages above the shot band; this gate is log-only, so the attempts run without a drain.",
    lines[1])

print(string.format("test_s2_aim: %d checks OK", n))
