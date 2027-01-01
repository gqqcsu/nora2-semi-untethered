-- verify_nora_offline.lua — Offline verification for the Nora 2 Lua port.
--
-- Runs against Lua 5.1 with NO console / no _G.n2h. It only requires the
-- pure helper module s2_prim (its tail require("s2_rt").attach(M) is inert
-- because bind_n2h is never called), then asserts:
--   * Lua syntax of the other build modules (load only, never run).
--   * s2_prim packet / descriptor / context basics.
--   * build_worker_frame ROP slots for the nested
--       G_LOAD_X0 -> G_CALL2 -> G_LOAD_X8_CALL5 -> G_BLR_X8_KEEP_X0 -> G_STORE
--     chain, results cell, and dynamic-arg scratch slots.
--
-- Usage (see verify_nora.sh; must run with the lua/ directory as cwd):
--   cd lua && ~/.local/bin/lua5.1 ../tools/verify_nora_offline.lua

package.path = "./?.lua;" .. (package.path or "")

local failures = 0
local function check(name, cond, extra)
    if cond then
        io.write("OK  " .. name .. "\n")
    else
        failures = failures + 1
        io.write("FAIL " .. name .. (extra and ("  -- " .. tostring(extra)) or "") .. "\n")
    end
end

local function hex(v)
    return string.format("0x%X", v or 0)
end

-- ---------------------------------------------------------------------------
-- 1. Lua syntax (load-only) for all build modules
-- ---------------------------------------------------------------------------
local syntax_modules = {
    "s2_prim.lua", "s2_rt.lua", "s2_race.lua", "s2_wave.lua",
    "s2_fs.lua", "s2_fshlp.lua", "s2_scan.lua", "s2_promote.lua",
    "s2_kaihen.lua", "s2_kh_ro.lua", "s2_main.lua",
    "s2_aim.lua", "s2_det.lua",
    "fsdirect.lua",
}

for _, name in ipairs(syntax_modules) do
    local fh, err = io.open(name, "rb")
    if not fh then
        check("syntax:" .. name, false, "open failed: " .. tostring(err))
    else
        local src = fh:read("*a")
        fh:close()
        local chunk, lerr = loadstring(src, "@" .. name)
        check("syntax:" .. name, chunk ~= nil, lerr)
    end
end

-- ---------------------------------------------------------------------------
-- 2. Require the pure helper module for deeper assertions
-- ---------------------------------------------------------------------------
local okp, P = pcall(require, "s2_prim")
check("require:s2_prim", okp, P)
if not okp then
    io.write("FATAL: cannot load s2_prim; aborting.\n")
    os.exit(failures == 0 and 0 or 1)
end

-- ---------------------------------------------------------------------------
-- 3. s2_prim packet / descriptor / context basics
-- ---------------------------------------------------------------------------
local pkt_ds = P.domain_data_start(P.packet(9, "", {}))
local pkt = P.packet(0, string.char(1, 2, 3, 4), {})
local ds = P.domain_data_start(pkt)
check("packet: no-descriptor data_start is 16", pkt_ds == 16, tostring(pkt_ds))
check("packet: w0 this-module type nibble 4", P.u32(pkt, 0) % 16 == 4)
check("packet: SFCI magic at data_start", P.u32(pkt, ds) == P.SFCI_MAGIC)
check("packet: cmd 0 at ds+8", P.u32(pkt, ds + 8) == 0)
check("packet: inline input at ds+16", P.u8(pkt, ds + 16) == 1)

local ctx0 = P.apply_context(P.packet(7, ""), 3)
local cstart0 = P.domain_data_start(ctx0)
check("apply_context: hipc type becomes 6", P.u32(ctx0, 0) % 16 == 6)
check("apply_context: context value at ds+12", P.u32(ctx0, cstart0 + 12) == 3)

-- Nora 2 / HOS HIPC descriptor bit layout: X pointers at bits16-19, static A at
-- bits20-23, static B at bits24-27. Regression guard for the earlier swapped
-- opts.x/opts.a encoding that broke every CMIF pointer-buffer request.
local px1 = P.packet(4, "", {x = {{addr = 0x1234, size = 2}}})
check("packet: 1 X pointer count at bits16-19", P.u32(px1, 0) == 0x00010004,
    hex(P.u32(px1, 0)))
check("packet: 1 X pointer num_data_words=8", P.u32(px1, 4) == 8,
    tostring(P.u32(px1, 4)))
check("packet: 1 X pointer data_start is 16", P.domain_data_start(px1) == 16)
check("packet: 1 X pointer descriptor size word",
    P.u32(px1, 8) == 0x00020000 and P.u32(px1, 12) == 0x1234)
check("packet: 1 X pointer SFCI at 16", P.u32(px1, 16) == P.SFCI_MAGIC)
local px2 = P.packet(5, "", {x = {
    {addr = 0x1000, size = 0x10},
    {addr = 0x2000, size = 0x20},
}})
check("packet: 2 X pointer count at bits16-19", P.u32(px2, 0) == 0x00020004,
    hex(P.u32(px2, 0)))
check("packet: 2 X pointer num_data_words=8", P.u32(px2, 4) == 8,
    tostring(P.u32(px2, 4)))
check("packet: 2 X pointer data_start is 32", P.domain_data_start(px2) == 32)
local pa1 = P.packet(1, "", {a = {{addr = 0x1000, size = 0x10, mode = 1}}})
check("packet: 1 A static count at bits20-23", P.u32(pa1, 0) == 0x00100004,
    hex(P.u32(pa1, 0)))
check("packet: 1 A static num_data_words=8", P.u32(pa1, 4) == 8,
    tostring(P.u32(pa1, 4)))
check("packet: 1 A static data_start is 32", P.domain_data_start(pa1) == 32)
local pw1 = P.packet(1, string.rep("\0", 24),
    {a = {{addr = 0x1000, size = 0x10, mode = 1}}})
check("packet: 1 A + 24B input num_data_words=14", P.u32(pw1, 4) == 14,
    tostring(P.u32(pw1, 4)))
local pctx = P.apply_context(px1, 9)
check("apply_context: preserves X descriptor bit16",
    P.u32(pctx, 0) == 0x00010006, hex(P.u32(pctx, 0)))
check("apply_context: X request context is at ds=16",
    P.domain_data_start(pctx) == 16 and P.u32(pctx, 20) == 1 and P.u32(pctx, 28) == 9)

-- A pid + copy packet: special block present
local pkt_pid = P.packet(1, "", {pid = true, copies = {0xFFFF8001}})
local sp = P.u32(pkt_pid, 8)
check("packet: pid flag in special word", (sp % 2) == 1)
check("packet: 1 copy (n_copy at special>>1)",
    math.floor(sp / 2) % 16 == 1)

-- ---------------------------------------------------------------------------
-- 4. build_worker_frame ROP slot assertions
-- ---------------------------------------------------------------------------
local base, sdk, main = 0x10000000, 0x20000000, 0x30000000
local calls = {
    { fn = 0x1111, args = { 0x10, 0x20, 0x30 } },
    { fn = 0x2222, args = { 0x40, 0x50, { u32 = 0x1234 } } },
}
local built = P.build_worker_frame(base, 0x20000, calls, sdk, main)
local r0 = built.regs_blob

-- Expected gadget addresses
local G_CALL2   = main + P.OFFSETS.MAIN.G_CALL2
local G_LOAD_X0 = main + P.OFFSETS.MAIN.G_LOAD_X0
local G_LOAD_X8_CALL5 = main + P.OFFSETS.MAIN.G_LOAD_X8_CALL5
local G_BLR_X8_KEEP_X0 = main + P.OFFSETS.MAIN.G_BLR_X8_KEEP_X0
local G_STORE   = main + P.OFFSETS.MAIN.G_STORE_X0_X19
local EXIT_THREAD = sdk + P.OFFSETS.SDK.SVC_EXIT_THREAD

check("frame: region size 0x90", #r0 % 0x90 == 0 and #r0 >= 0x90)
check("frame: G_CALL2 at +0x18 (G_LOAD_X0 x30)", P.u64(r0, 0x18) == G_CALL2,
    hex(P.u64(r0, 0x18)))
check("frame: target at +0x20 (x8)", P.u64(r0, 0x20) == 0x1111)
check("frame: G_BLR_X8_KEEP_X0 at +0x48 (x30)",
    P.u64(r0, 0x48) == G_BLR_X8_KEEP_X0)
check("frame: G_STORE at +0x68 (G_BLR ret target)", P.u64(r0, 0x68) == G_STORE)
check("frame: result addr at +0x30/+0x50",
    P.u64(r0, 0x30) == base + built.proof.resultsOffset and
    P.u64(r0, 0x50) == base + built.proof.resultsOffset)

-- Region 0 (first call) next pc: since there are multiple jobs, region0 -> G_LOAD_X0
check("frame: region0 next pc at +0x88 is G_LOAD_X0",
    P.u64(r0, 0x88) == G_LOAD_X0)

-- Job blob: G_CALL2 pivots into G_LOAD_X8_CALL5 via job+0x08
check("frame: job+0x08 = G_LOAD_X8_CALL5",
    P.u64(built.jobs_blob, 0x08) == G_LOAD_X8_CALL5)

-- jmpbuf: x19=scratch0, x30=G_LOAD_X0, sp=chain_start
check("frame: jmpbuf x19 = scratch_base", P.u64(built.jmpbuf, 0x00) == base + built.proof.scratchBase)
check("frame: jmpbuf x30 = G_LOAD_X0", P.u64(built.jmpbuf, 0x58) == G_LOAD_X0)
check("frame: jmpbuf sp = chain_start", P.u64(built.jmpbuf, 0x68) == base + built.proof.chainStart)

-- results blob is sentinel before execution
check("frame: results blob prefilled sentinel",
    P.u64(built.results_blob, 0) == 0xfedcba9876543210)

-- Dynamic arg idx3 -> target call's scratch+0x28; job i=1 (+0x60 region) has this.
-- jobs index 1 is the second logical call's memcpy-resolvable dynamic job.
-- Its destination goes into scratch of the target call = scratch_base + cji*0x60 + 0x28.
-- For call2 the memcpy resolves arg index 3 -> scratch of call2.
local scratch_of_last = base + built.proof.scratchBase + (built.proof.nativeCalls - 1) * 0x60
check("frame: dynamic idx3 dest = scratch+0x28",
    P.u64(built.jobs_blob, 1 * 0x60 + 0x50) == scratch_of_last + 0x28,
    hex(P.u64(built.jobs_blob, 1 * 0x60 + 0x50)))

-- ---------------------------------------------------------------------------
-- 4b. Emitter-model wiring (live path)
-- ---------------------------------------------------------------------------
local rt_fh = assert(io.open("s2_rt.lua", "rb"))
local rt_src = rt_fh:read("*a")
rt_fh:close()
check("emitter: new_emitter present", rt_src:find("N.new_emitter(", 1, true) ~= nil)
check("emitter: JOB_CHAIN is Nora 0xD0",
    rt_src:find("local JOB_CHAIN = 0xD0", 1, true) ~= nil)
check("emitter: a0 slot prediction",
    rt_src:find("callStart + 0x30", 1, true) ~= nil)
check("emitter: a1/a2/a3 slot prediction",
    rt_src:find("callStart + 0x70", 1, true) ~= nil and
    rt_src:find("callStart + 0x78", 1, true) ~= nil and
    rt_src:find("callStart + 0x80", 1, true) ~= nil)
check("emitter: default nn exit target",
    rt_src:find("M.OFFSETS.SDK.SVC_EXIT_THREAD", 1, true) ~= nil)
check("emitter: offline fallback retained",
    rt_src:find('S2_WORKER_FRAME_MODE ~= "offline"', 1, true) ~= nil)
check("emitter: per-worker scratch passed to new_emitter",
    rt_src:find("base + CH, base + DE, base + DE_END, base + CH_END, base + SCRATCH", 1, true) ~= nil)

-- ---------------------------------------------------------------------------
-- 4c. P2/Stage-C guard assertions (audit 2026-12-15)
-- ---------------------------------------------------------------------------
local race_fh = assert(io.open("s2_race.lua", "rb"))
local race_src = race_fh:read("*a")
race_fh:close()
check("pin_session: split remains default",
    race_src:find("if _G.S2_USE_PIN_SESSION ~= false then", 1, true) ~= nil)
check("pin_session: shared mode reuses root",
    race_src:find("local pin_session = root_session", 1, true) ~= nil)
check("pin_session: cleanup avoids double close",
    race_src:find("pin_session ~= 0 and pin_session ~= root_session", 1, true) ~= nil)
check("pin_session: explicit non-zero fallback",
    race_src:find("(pin_session and pin_session ~= 0) and pin_session or root_session", 1, true) ~= nil)
check("pin_session: handle exported",
    race_src:find("pinSession             = pin_session", 1, true) ~= nil)
check("alias: optional starting bucket override",
    race_src:find("_G.S2_ALIAS_BUCKET_START", 1, true) ~= nil)

local scan_fh = assert(io.open("s2_scan.lua", "rb"))
local scan_src = scan_fh:read("*a")
scan_fh:close()
check("pin_session: cleanup deduplicates pinSession",
    scan_src:find("handles.pinSession ~= handles.rootSession", 1, true) ~= nil and
    scan_src:find("rt.close_handle(handles.pinSession)", 1, true) ~= nil)
check("Stage B: metadata anchor diagnostics count links/pools/probes",
    scan_src:find("METADATA: links=%d pools=%d first=0x%x last=0x%x seed=0x%x", 1, true) ~= nil and
    scan_src:find("METADATA: anchors=0 probes=%d links=%d pools=%d", 1, true) ~= nil and
    scan_src:find("METADATA: probe %d pool=0x%x addr=0x%x", 1, true) ~= nil)

-- Phase 2.2: det wave (pin mini wave + class-2 burst pages) is default-off
local wave_fh = assert(io.open("s2_wave.lua", "rb"))
local wave_src = wave_fh:read("*a")
wave_fh:close()
check("det wave: default-off gate and pin/burst hooks present",
    race_src:find("local det_wave = (_G.S2_DET_WAVE == true)", 1, true) ~= nil and
    race_src:find("function M.execute_wave(rt, setup, roles)", 1, true) ~= nil and
    race_src:find("PIN_FROZEN_WAVE_REPEATS    = 2", 1, true) ~= nil and
    race_src:find("PIN_WORKER_ROLES           = {0, 6, 9}", 1, true) ~= nil and
    race_src:find('require("s2_det").attach(M)', 1, true) ~= nil)
check("det wave: pin mini phase and burst align gated in s2_wave",
    wave_src:find("if config.DET_WAVE == true then", 1, true) ~= nil and
    wave_src:find("M.run_pin_mini_phase(rt, fs, setup, config, state, dirty_write_buf,", 1, true) ~= nil and
    wave_src:find("M.align_held_class_page_bursts(rt, fs, setup, config, held_bursts,", 1, true) ~= nil and
    wave_src:find("campaign_state.classPageBursts", 1, true) ~= nil)
check("det wave: held burst pages released in attempt cleanup",
    scan_src:find("RACE.release_class_page_bursts(", 1, true) ~= nil and
    scan_src:find("campaign_state.classPageBursts", 1, true) ~= nil)

-- Phase 2.3: deterministic shot (aim/guard dose + readback verdict), default-off
local aim_fh = assert(io.open("s2_aim.lua", "rb"))
local aim_src = aim_fh:read("*a")
aim_fh:close()
local det_fh = assert(io.open("s2_det.lua", "rb"))
local det_src = det_fh:read("*a")
det_fh:close()
check("det shot: aim helpers present",
    aim_src:find("function M.plan_shot_composition", 1, true) ~= nil and
    aim_src:find("function M.classify_shot_verdict", 1, true) ~= nil and
    aim_src:find("function M.validate_guard_plan", 1, true) ~= nil and
    aim_src:find("SHOT_PLAN_GUARD_DELAYS = {100000, 150000, 200000, 250000, 300000, 350000, 400000}",
        1, true) ~= nil)
check("det shot: race builds DET_SHOT only under DET_WAVE and guards MARKER override",
    race_src:find("cfg.DET_SHOT = true", 1, true) ~= nil and
    race_src:find("if det_wave and ok_aim and type(aim) == \"table\"", 1, true) ~= nil and
    race_src:find("if _G.S2_MARKER_OFFSET and not config.DET_SHOT then", 1, true) ~= nil and
    race_src:find("defaultRoleList   = (det_shot and config.WORKER_IDS) or nil", 1, true) ~= nil and
    race_src:find("if det_shot and guard_pos[i] then", 1, true) ~= nil and
    race_src:find("if i == last_guard_role then", 1, true) ~= nil and
    race_src:find("if guard_role_set[idx - 1] then", 1, true) ~= nil)
check("det shot: wave pads payload and skips campaign only when DET_SHOT",
    wave_src:find("if config.DET_WAVE == true and config.DET_SHOT == true then", 1, true) ~= nil and
    wave_src:find("canary=det-shot rung=%d aim=0x%x guards=%d payload=0x%x", 1, true) ~= nil and
    wave_src:find("function M.wave_copy_accepted(config, wres)", 1, true) ~= nil and
    wave_src:find("if M.wave_copy_accepted(config, wres) then", 1, true) ~= nil and
    wave_src:find("SHOT VERDICT: rung=%d aim=0x%x payload=0x%x guards=%d burst=%d verdict=%s", 1, true) ~= nil and
    wave_src:find("READBACK: slots=%d aliasControl=%s slot1=%s charge=%d", 1, true) ~= nil and
    wave_src:find("if verdict == \"hit\" then", 1, true) ~= nil and
    wave_src:find("elseif verdict == \"short\" then", 1, true) ~= nil and
    wave_src:find("campaign_state.detStopUnsafe = true", 1, true) ~= nil)
check("det shot: readback helpers in s2_det",
    det_src:find("function M.capture_readback_baselines", 1, true) ~= nil and
    det_src:find("function M.classify_readback_slot", 1, true) ~= nil and
    det_src:find("function M.inspect_candidate_cache_alias", 1, true) ~= nil and
    det_src:find("function M.alias_miss_of", 1, true) ~= nil)
check("det shot: cross/unreadable verdict stops the session in cleanup",
    scan_src:find("if campaign_state and campaign_state.detStopUnsafe then", 1, true) ~= nil)

local prim_fh = assert(io.open("s2_prim.lua", "rb"))
local prim_src = prim_fh:read("*a")
prim_fh:close()
check("thread priority: static offsets present",
    prim_src:find("OS_CHANGE_PRIO      = 0x0AD790", 1, true) ~= nil and
    prim_src:find("THREAD_IMPL_GET_PRIORITY = 0xB3DC0", 1, true) ~= nil)
check("thread unmap: mapped-range helper present",
    rt_src:find("function rt.memory_is_mapped(addr)", 1, true) ~= nil and
    rt_src:find("addr >= q.base and addr < (q.base + q.size)", 1, true) ~= nil)
check("thread unmap: optional verification present",
    rt_src:find("_G.S2_VERIFY_THREAD_UNMAP == true", 1, true) ~= nil)
check("Stage C: verified handle-based event SVC wrappers present",
    prim_src:find("SVC_SIGNAL_EVENT    = 0x0D972C", 1, true) ~= nil and
    prim_src:find("SVC_CLEAR_EVENT     = 0x0D9734", 1, true) ~= nil and
    prim_src:find("TRY_WAIT_THREAD     = nil", 1, true) ~= nil)
local kh_ro_fh = assert(io.open("s2_kh_ro.lua", "rb"))
local kh_ro_src = kh_ro_fh:read("*a")
kh_ro_fh:close()
check("Stage C: entry fail-closed before pthread_create",
    kh_ro_src:find("Stage C remains fail-closed", 1, true) ~= nil and
    kh_ro_src:find("bootstrap pthreadCreate/pthreadJoin callbacks", 1, true) ~= nil)
check("Stage C: gate.restore error is not swallowed",
    kh_ro_src:find("if not restore_ok then error", 1, true) ~= nil)
check("Stage C: gate restore uses P.OFFSETS and bounded wait",
    kh_ro_src:find("rt.OFFSETS.SDK", 1, true) == nil and
    kh_ro_src:find("1, 10000000, 0", 1, true) ~= nil)
check("Stage C: bootstrap TryWait is explicitly disabled",
    kh_ro_src:find("pthreadTryWait   = 0", 1, true) ~= nil and
    kh_ro_src:find("TRY_WAIT_THREAD ~= nil", 1, true) == nil)
local kh_fh = assert(io.open("s2_kaihen.lua", "rb"))
local kh_src = kh_fh:read("*a")
kh_fh:close()
check("Stage C: OS ThreadManager ring and +0x1B0/+0x1B8 handle offsets present",
    kh_src:find("CreateThread inserts each", 1, true) ~= nil and
    kh_src:find("local sentinel = layout.sdk + 0x830", 1, true) ~= nil and
    kh_src:find("handle1b0 = P.u32(tb, 0x1B0)", 1, true) ~= nil and
    kh_src:find("handle    = P.u32(tb, 0x1B8)", 1, true) ~= nil and
    kh_src:find("layout.sdk + 0xB0C158", 1, true) == nil)
check("Round 16: FS worker export tries +0x1B0 then +0x1B8 candidates",
    rt_src:find('off = "0x1b0", value = node.handle1b0', 1, true) ~= nil and
    rt_src:find('off = "0x1b8", value = node.handle', 1, true) ~= nil and
    rt_src:find("row.handleOffset = cand.off", 1, true) ~= nil and
    rt_src:find("API worker nodes (1b0/1b8)", 1, true) ~= nil)
check("Stage C: handle-free worker and bootstrap fallback present",
    rt_src:find("function R.bind_kh_api_workers", 1, true) ~= nil and
    rt_src:find("ctx.apiWorkerHandleFree = true", 1, true) ~= nil and
    kh_src:find("local worker_fallback = spec.event and spec.event.write", 1, true) ~= nil)
check("Stage C: save-domain clone fallback present",
    kh_src:find("function open_save_filesystem()", 1, true) ~= nil and
    kh_src:find("fs.open_mount = function(name)", 1, true) ~= nil and
    rt_src:find("open_save_filesystem", 1, true) == nil)
check("Stage C: notifier wake fallback and isolated smoke present",
    kh_ro_src:find("function wake_gate_event", 1, true) ~= nil and
    kh_ro_src:find("function retire_workers", 1, true) ~= nil and
    kh_ro_src:find("_G.S2_KH_GATE_SMOKE == true", 1, true) ~= nil)
check("Stage C: pm-start worker replaces synchronous StartProcess",
    kh_ro_src:find("pm-start worker thread start failed", 1, true) ~= nil and
    kh_ro_src:find("KH: pm:dmnt StartProcess timed out", 1, true) ~= nil and
    kh_ro_src:find("PTHREAD_JOIN, bs_thread", 1, true) == nil)
check("Stage C: bootstrap handle-free workaround uses real cancel-worker KThreads",
    kh_ro_src:find("bootstrap cancel workers ready", 1, true) ~= nil and
    kh_ro_src:find("bootstrap cancel-event export failed", 1, true) ~= nil and
    kh_ro_src:find("bootstrap wake SignalEvent failed", 1, true) ~= nil)
-- Round 8: round 7's OS_TICK stub returned from pthread_join before the PM
-- launch worker completed (op=7 result=0x0 then op=5 0x1759 !pm.completed).
-- The bootstrap must use the real SDK pthread_join again, while the host
-- never joins the bootstrap thread and bounds op 5..9 with its own watchdog.
check("Stage C: bootstrap uses real pthread_join with bounded host watch",
    kh_ro_src:find("pthreadJoin      = rt.SDK + P.OFFSETS.SDK.PTHREAD_JOIN", 1, true) ~= nil and
    kh_ro_src:find("PTHREAD_JOIN, bs_thread", 1, true) == nil and
    kh_ro_src:find("S2_KH_WATCH_MS", 1, true) ~= nil and
    kh_ro_src:find("KH: watch deadline op=%d", 1, true) ~= nil and
    kh_ro_src:find("bootstrap op=%d result=0x%x", 1, true) ~= nil)
check("Stage C: bootstrap step wake is marker-driven and bounded",
    kh_ro_src:find("bootstrap step marker op=%d wake #%d holdMs=%d", 1, true) ~= nil and
    kh_ro_src:find("bootstrap wake clear #%d widthMs=%d", 1, true) ~= nil and
    kh_ro_src:find("local width = rt.now_ms() - wakeStart", 1, true) ~= nil and
    kh_ro_src:find("bootstrap mount mailbox reset", 1, true) == nil and
    kh_ro_src:find("S2_KH_WAKE_HOLD_MS", 1, true) ~= nil and
    kh_ro_src:find("function bootstrap_monitor_observe(state, op, res)", 1, true) ~= nil and
    kh_ro_src:find("bootstrap_monitor_observe(mon, op, res)", 1, true) ~= nil)
check("Stage C: full chain remains explicit opt-in",
    kh_ro_src:find("if _G.S2_KH_ALLOW_CHAIN ~= true then", 1, true) ~= nil)
-- Round 9: quiet-final terminal rule, HEN control-session status probe and
-- the SD evidence snapshot before the chain touches anything.
check("Stage C: round 9 quiet terminal, HEN status probe and SD evidence present",
    kh_ro_src:find("bootstrap quiet-final op=10 pid=%d", 1, true) ~= nil and
    kh_ro_src:find("function hen_ctl_acquire(op)", 1, true) ~= nil and
    kh_ro_src:find("function sd_evidence_snapshot()", 1, true) ~= nil and
    kh_ro_src:find("KH: hen-status[%s] n=%d %s", 1, true) ~= nil and
    kh_ro_src:find("KH: sd-evidence layeredfs/status.txt", 1, true) ~= nil and
    kh_ro_src:find('P.tipc_get_service_packet("mig:usr")', 1, true) ~= nil and
    kh_ro_src:find('pcall(ctx.henProbe, "settle", 20000)', 1, true) ~= nil)
-- v1.3.3-opt P2: the settle probe returns (line, lfPhase) and only a
-- confirmed terminal phase (lfPhase >= 10) shortens the retire wait to
-- 500 ms; pcall success alone keeps the full 2 s from v1.3.2.
check("Stage C: retire wait gated on settle lfPhase >= 10 (P2)",
    kh_ro_src:find("return last, last_lf", 1, true) ~= nil and
    kh_ro_src:find("probe_ok and probe_lf and probe_lf >= 10", 1, true) ~= nil and
    kh_ro_src:find("waiting %dms before retiring cache alias", 1, true) ~= nil and
    kh_ro_src:find("waiting %ds before retiring cache alias", 1, true) == nil)
-- Round 10/11: IFile Read is option+offset+size (3 u64; round 9's 2-u64
-- packet was answered transport=0xf601 result=0xffffffff and misread as
-- "absent"); the monitor loop never calls watch_sample (round 10 still
-- blocked at op=6 and never reached op 7..15, tries=0); the mig:usr lookup
-- spins from op=5 through op=9 instead of one try per loop pass.
check("Stage C: round 11 3-u64 Read, no in-loop watch sample, mig:usr spin 5..9 present",
    kh_ro_src:find("P.u64s(0) .. P.u64s(0) .. P.u64s(take)", 1, true) ~= nil and
    kh_ro_src:find("P.packet(0, P.u64s(0) .. P.u64s(take), {", 1, true) == nil and
    kh_ro_src:find('pcall(watch_sample, "w0"', 1, true) == nil and
    kh_ro_src:find("(round 11: no slow samples)", 1, true) ~= nil and
    kh_ro_src:find("op >= 5 and op <= 9 and henCtl.handle == 0", 1, true) ~= nil and
    kh_ro_src:find("if okc and got then break end", 1, true) ~= nil)

local main_fh = assert(io.open("s2_main.lua", "rb"))
local main_src = main_fh:read("*a")
main_fh:close()
local _, last_log_count = main_src:gsub("_G%.S2_LAST_LOG = log_lines", "")
check("telemetry: both runner paths expose S2_LAST_LOG", last_log_count == 2,
    tostring(last_log_count))
check("autorun: explicit opt-in only",
    main_src:find("_G.S2_AUTORUN_MAIN == true", 1, true) ~= nil and
    main_src:find("_G.S2_AUTORUN_MAIN ~= false", 1, true) == nil)
check("autorun: one-shot flag consumed",
    main_src:find("_G.S2_AUTORUN_MAIN == true and _G.n2h then\n    _G.S2_AUTORUN_MAIN = false",
        1, true) ~= nil)
check("runner guard: synchronous run rejects active frame runner",
    main_src:find("s2_main.run refused: frame runner is already active", 1, true) ~= nil)
check("runner guard: active flag cleared on finish",
    main_src:find("M._frameRunnerActive = false", 1, true) ~= nil)
check("telemetry: live log hook is opt-in and streams every buffered line",
    main_src:find("local live_log = opts.liveLog", 1, true) ~= nil and
    main_src:find("pcall(live_log, line)", 1, true) ~= nil and
    main_src:find('line:sub(1, 3) == "KH:"', 1, true) == nil)
check("telemetry: live log rotates the screen to keep the newest lines visible",
    main_src:find("opts.liveClear or _G.n2h_clear", 1, true) ~= nil and
    main_src:find("LIVE_SCREEN_LINES", 1, true) ~= nil)
-- v1.3.2: SD diagnostic log cap + single-generation rotation (s2_main.lua)
check("log cap: rotation helpers and 512 KiB default present",
    main_src:find("local LOG_MAX_BYTES_DEFAULT = 524288", 1, true) ~= nil and
    main_src:find("function M.log_should_rotate(size, incoming, cap)", 1, true) ~= nil and
    main_src:find("function M.log_max_bytes()", 1, true) ~= nil and
    main_src:find("_G.S2_LOG_MAX_BYTES", 1, true) ~= nil)
check("log cap: rotate to .1 via SD IPC with append fallback",
    main_src:find('local bak_path = sd_path .. ".1"', 1, true) ~= nil and
    main_src:find("fs.ipc_rename_file(sdh, sd_path, bak_path, 0x301, 0x301)", 1, true) ~= nil and
    main_src:find("fs.ipc_delete_file(sdh, bak_path)", 1, true) ~= nil and
    main_src:find("M.log_should_rotate(offset, #text, M.log_max_bytes())", 1, true) ~= nil)
check("log cap: no direct sdmc io.open in s2_main.lua",
    main_src:find('io.open("sdmc:', 1, true) == nil and
    main_src:find("io.open('sdmc:", 1, true) == nil)

-- Phase 2.4: readback-driven shot loop (verdict -> burst progression + hit replay),
-- gated by _G.S2_DET_WAVE and _G.S2_SHOT_LOOP (default off)
check("shot loop: aim decision helpers present",
    aim_src:find("M.HIT_REPLAY_ATTEMPTS        = 2", 1, true) ~= nil and
    aim_src:find("M.STOP_ON_DISPLACED_READBACK = true", 1, true) ~= nil and
    aim_src:find("function M.build_shot_plan(opts)", 1, true) ~= nil and
    aim_src:find("function M.format_shot_rung(shot, plan)", 1, true) ~= nil and
    aim_src:find("function M.decide_next_shot(opts)", 1, true) ~= nil and
    aim_src:find("function M.explain_config_hold(opts)", 1, true) ~= nil)
check("shot loop: det loop helpers gated by S2_SHOT_LOOP",
    det_src:find("if _G.S2_DET_WAVE ~= true or _G.S2_SHOT_LOOP ~= true then", 1, true) ~= nil and
    det_src:find("function M.shot_loop_init(opts)", 1, true) ~= nil and
    det_src:find("function M.shot_loop_create_opts(state)", 1, true) ~= nil and
    det_src:find("function M.shot_loop_announce(state, attempt, log)", 1, true) ~= nil and
    det_src:find("function M.shot_loop_after_attempt(state, outcome, attempt, log)", 1, true) ~= nil and
    det_src:find("function M.build_shot_outcome(alias_res, rel_res, prom_res, promoted_ok)", 1, true) ~= nil and
    det_src:find("function M.burst_charge_delta(before_counters, after_counters, fallback)", 1, true) ~= nil)
check("shot loop: create_config takes per-attempt schedule index and plan rung",
    race_src:find("function M.create_config(attempt_idx, opts)", 1, true) ~= nil and
    race_src:find("configAttempt              = config_attempt", 1, true) ~= nil and
    race_src:find("SHOT_LOOP                  = opts.shot_loop == true", 1, true) ~= nil and
    race_src:find("CLASS_PAGE_BURST_PAGES     = resolve_bp(burst_schedule, config_attempt)", 1, true) ~= nil and
    race_src:find("if type(opts.shot) == \"table\" and type(opts.shot.aim) == \"number\" then", 1, true) ~= nil)
check("shot loop: wave tallies dose/canary/step counters and measures burst charge",
    wave_src:find("function M.new_copy_counters()", 1, true) ~= nil and
    wave_src:find("function M.tally_copy_wave(counters, wres)", 1, true) ~= nil and
    wave_src:find("canaryFlipped          = canary_flipped", 1, true) ~= nil and
    wave_src:find("canaryTypeChanged      = canary_type_changed", 1, true) ~= nil and
    wave_src:find("canaryReadFailed       = canary_read_failed", 1, true) ~= nil and
    wave_src:find("local burst_cost = M.burst_charge_delta(before_burst, after_burst, aligned.charged_total)",
        1, true) ~= nil and
    wave_src:find("counters.stepsCompleted = counters.stepsCompleted + 1", 1, true) ~= nil and
    wave_src:find("copyStepsCompleted              = (last_copy_res and last_copy_res.stepsCompleted) or 0",
        1, true) ~= nil and
    wave_src:find("doseFullWaves                   = (last_copy_res and last_copy_res.doseFullWaves) or 0",
        1, true) ~= nil and
    wave_src:find("\"q-restore\"", 1, true) ~= nil)
local _, shot_init_count = main_src:gsub("RACE%.shot_loop_init%(%-?%s*{maxAttempts = max_attempts}%)", "")
local _, shot_after_count = main_src:gsub("RACE%.shot_loop_after_attempt%(", "")
check("shot loop: both runners own a shot loop and outcome",
    shot_init_count == 2 and shot_after_count == 2 and
    main_src:find("shotOutcome    = RACE.build_shot_outcome(alias_res, rel_res, prom_res, promoted_ok)",
        1, true) ~= nil and
    main_src:find("RACE.shot_loop_announce(shot_loop, attempt", 1, true) ~= nil and
    main_src:find("local create_opts = shot_loop and RACE.shot_loop_create_opts(shot_loop) or nil",
        1, true) ~= nil)

-- Phase 2.5: regime gate (cmd 1009 counter[3] band verdict, log-only),
-- gated by _G.S2_REGIME_GATE (default off)
check("regime gate: aim helpers and reference constants present",
    aim_src:find("M.REGIME_TARGET_C3             = 0x40000", 1, true) ~= nil and
    aim_src:find("M.REGIME_DRAIN_MAX_CYCLES      = 8", 1, true) ~= nil and
    aim_src:find("M.REGIME_DRAIN_FILE_BYTES      = 0x700000", 1, true) ~= nil and
    aim_src:find("M.REGIME_DRAIN_SAVE_GUARD_BYTES = 0x1000000", 1, true) ~= nil and
    aim_src:find("M.REGIME_READFILL_BLOCK_BYTES  = 0x28000", 1, true) ~= nil and
    aim_src:find("M.REGIME_READFILL_POLL_BYTES   = 0x400000", 1, true) ~= nil and
    aim_src:find("M.REGIME_READFILL_MAX_BYTES    = 0x6000000", 1, true) ~= nil and
    aim_src:find("function M.heap_counter_at(counters, index)", 1, true) ~= nil and
    aim_src:find("function M.format_heap_counter(counter)", 1, true) ~= nil and
    aim_src:find("function M.regime_vector_from_1based(counters)", 1, true) ~= nil and
    aim_src:find("function M.format_heap_baseline_line(vector)", 1, true) ~= nil and
    aim_src:find("function M.format_regime_line(attempt_state)", 1, true) ~= nil and
    aim_src:find("function M.regime_gate_eval(level, target)", 1, true) ~= nil and
    aim_src:find("function M.format_regime_gate_lines(level, target, opts)", 1, true) ~= nil)
check("regime gate: det runtime gated by S2_REGIME_GATE, log-only never blocks",
    det_src:find("function M.regime_gate_run(rt, fs, log)", 1, true) ~= nil and
    det_src:find("if _G.S2_REGIME_GATE ~= true then", 1, true) ~= nil and
    det_src:find("function M.format_regime_attempt_line(setup, campaign_state, alias_res)", 1, true) ~= nil and
    det_src:find("fs.open_fsp_session()", 1, true) ~= nil and
    det_src:find("fs.read_allocation_counters(session, pkt_buf)", 1, true) ~= nil and
    det_src:find("return {ok = true, logOnly = true, error = error_name, target = target,", 1, true) ~= nil and
    det_src:find("The heap window already sits in the shot band", 1, true) == nil)
check("regime gate: create_config + setup heap baseline",
    race_src:find("REGIME_GATE                = (_G.S2_REGIME_GATE == true),", 1, true) ~= nil and
    race_src:find("if config.REGIME_GATE == true then", 1, true) ~= nil and
    race_src:find("heapBaseline          = heap_baseline,", 1, true) ~= nil and
    race_src:find("aim_base.format_heap_baseline_line(", 1, true) ~= nil)
check("regime gate: wave captures alias-entry/copy-end/open vectors",
    wave_src:find("campaign_state.regimeCandidateOpen = {before = before_cand, after = after_cand}", 1, true) ~= nil and
    wave_src:find("campaign_state.regimeBaselinesOpen = {before = before_rb, after = after_rb}", 1, true) ~= nil and
    wave_src:find("campaign_state.regimeAliasEntry = fs.read_allocation_counters(", 1, true) ~= nil and
    wave_src:find("campaign_state.regimeCopyEnd = fs.read_allocation_counters(", 1, true) ~= nil)
check("regime gate: cleanup logs the per-attempt REGIME line",
    scan_src:find("RACE.format_regime_attempt_line(setup, campaign_state, alias_res)", 1, true) ~= nil and
    scan_src:find("if config and config.REGIME_GATE == true", 1, true) ~= nil)
local _, gate_run_count = main_src:gsub("RACE%.regime_gate_run%(", "")
check("regime gate: both runners call the gate once per run",
    gate_run_count == 2 and
    main_src:find('or ((_G.S2_REGIME_GATE == true) and "regime" or "setup")', 1, true) ~= nil and
    main_src:find('if phase == "regime" then', 1, true) ~= nil and
    main_src:find("REGIME GATE: setup failure (", 1, true) ~= nil)

local autorun_entries = {
    {"exploita.lua", 'require, "s2_main"'},
    {"exploita2.lua", 'dofile("save:/s2_main.lua")'},
    {"core2.lua", 'dofile("save:/s2_main.lua")'},
}
for _, entry in ipairs(autorun_entries) do
    local fh = assert(io.open(entry[1], "rb"))
    local src = fh:read("*a")
    fh:close()
    local set_at = src:find("_G.S2_AUTORUN_MAIN = true", 1, true)
    local load_at = src:find(entry[2], 1, true)
    check("autorun entry: " .. entry[1], set_at ~= nil and load_at ~= nil and set_at < load_at)
end
-- Round 18: the press-A delivery entries must opt in to the full chain with
-- the verified stage_c_full parameters (they predated S2_KH_ALLOW_CHAIN and
-- hit the s2_kh_ro fail-closed gate on the first press-A acceptance run).
for _, entry in ipairs(autorun_entries) do
    local fh = assert(io.open(entry[1], "rb"))
    local src = fh:read("*a")
    fh:close()
    local allow_at = src:find("_G.S2_KH_ALLOW_CHAIN = true", 1, true)
    local set_at = src:find("_G.S2_AUTORUN_MAIN = true", 1, true)
    check("delivery opt-in: " .. entry[1],
        allow_at ~= nil and set_at ~= nil and allow_at < set_at and
        src:find("_G.S2_HOLE_READ_SIZE = 0xC0000", 1, true) ~= nil)
end
-- v1.3.1: delivery entries carry the Phase 2 switches plus S2_GROOM_ROUNDS=1
-- (blind discovery runs only initial-release + combined-0).
for _, entry in ipairs(autorun_entries) do
    local fh = assert(io.open(entry[1], "rb"))
    local src = fh:read("*a")
    fh:close()
    check("delivery Phase 2 + groom: " .. entry[1],
        src:find("_G.S2_DET_WAVE = true", 1, true) ~= nil and
        src:find("_G.S2_SHOT_LOOP = true", 1, true) ~= nil and
        src:find("_G.S2_SHOT_RUNG = 1", 1, true) ~= nil and
        src:find("_G.S2_REGIME_GATE = true", 1, true) ~= nil and
        src:find("_G.S2_GROOM_ROUNDS = 1", 1, true) ~= nil)
end
-- v1.3.4: delivery entry exploita.lua disables the per-wave 500 ms settle
-- (s2_race.execute_wave waits FIRST_WAVE_SETTLE_MS at the start of EVERY wave:
-- PIN + 7 alias + 3 promote = 11 waves/attempt). The assignment must come
-- before s2_main is required; s2_race.lua keeps 500 ms as the non-delivery
-- default and reads the global at execute_wave time.
do
    local fh = assert(io.open("exploita.lua", "rb"))
    local expl_src = fh:read("*a")
    fh:close()
    local settle_at = expl_src:find("_G.S2_FIRST_WAVE_SETTLE_MS = 0", 1, true)
    local load_at = expl_src:find('require, "s2_main"', 1, true)
    check("delivery v1.3.4: exploita.lua disables per-wave settle",
        settle_at ~= nil and load_at ~= nil and settle_at < load_at and
        race_src:find("FIRST_WAVE_SETTLE_MS       = _G.S2_FIRST_WAVE_SETTLE_MS or 500,", 1, true) ~= nil and
        race_src:find("local first_settle_ms = tonumber(_G.S2_FIRST_WAVE_SETTLE_MS)", 1, true) ~= nil and
        race_src:find("if first_settle_ms > 0 then", 1, true) ~= nil)
end
-- IPC fast path (v1.3.5, off by default): _G.S2_IPC_FAST == true makes
-- rt.wr cache N.str_addr(s) and fs.send_packet zero-pad the packet to 0x200 in
-- Lua and issue a single rt.wr instead of rt.memset(0x200) + rt.wr. The final
-- buffer bytes are identical to the default path; the default path is
-- unchanged when the flag is unset.
do
    local fh = assert(io.open("s2_fshlp.lua", "rb"))
    local fshlp_src = fh:read("*a")
    fh:close()
    check("ipc fast path: rt.wr str_addr cache gated on S2_IPC_FAST",
        rt_src:find("if _G.S2_IPC_FAST == true then", 1, true) ~= nil and
        rt_src:find("local wr_addr_cache = {}", 1, true) ~= nil and
        rt_src:find("local data_addr = wr_addr_cache[s]", 1, true) ~= nil and
        rt_src:find("wr_addr_cache[s] = data_addr", 1, true) ~= nil and
        rt_src:find("N.call_deep(MEMCPY, addr, N.str_addr(s) + 0x18, n, 0, 0)", 1, true) ~= nil)
    check("ipc fast path: send_packet padded single wr gated on S2_IPC_FAST",
        fshlp_src:find('local ZERO_200 = str_rep("\\0", 0x200)', 1, true) ~= nil and
        fshlp_src:find("if _G.S2_IPC_FAST == true then", 1, true) ~= nil and
        fshlp_src:find("pkt_str = pkt_str .. str_sub(ZERO_200, 1, 0x200 - n)", 1, true) ~= nil and
        fshlp_src:find("rt.memset(pkt_addr, 0, 0x200)", 1, true) ~= nil)
    -- Byte equivalence of the fast path: P.packet returns a 256-byte buffer;
    -- padding it with zeros to 0x200 yields the same bytes as memset(0x200)+wr.
    local pkt = P.packet(1, P.u64s(0x1122334455667788), {pid = true})
    check("packet builder returns 256-byte buffer", #pkt == 256)
    local padded = pkt .. string.sub(string.rep("\0", 0x200), 1, 0x200 - #pkt)
    check("ipc fast path padding: 0x200 bytes, tail zeros",
        #padded == 0x200 and string.sub(padded, 1, 256) == pkt and
        string.sub(padded, 257) == string.rep("\0", 256))
end
-- v1.3.5: delivery entry exploita.lua enables the IPC fast path
-- (_G.S2_IPC_FAST = true) before s2_main is required, after the v1.3.4
-- settle line; the engine fast paths stay gated on the flag (default off).
do
    local fh = assert(io.open("exploita.lua", "rb"))
    local expl_src = fh:read("*a")
    fh:close()
    local ipc_at = expl_src:find("_G.S2_IPC_FAST = true", 1, true)
    local settle_at2 = expl_src:find("_G.S2_FIRST_WAVE_SETTLE_MS = 0", 1, true)
    local load_at = expl_src:find('require, "s2_main"', 1, true)
    check("delivery v1.3.5: exploita.lua enables IPC fast path",
        ipc_at ~= nil and load_at ~= nil and ipc_at < load_at and
        settle_at2 ~= nil and settle_at2 < ipc_at)
end
-- Fast read path (v1.3.6, off by default): _G.S2_FAST_READ == true
-- batches local reads and replaces the per-4KiB poison scan with a single
-- string compare.  Every branch stays gated on the flag; the default path is
-- unchanged when the flag is unset.
do
    local fh = assert(io.open("s2_promote.lua", "rb"))
    local promote_src = fh:read("*a")
    fh:close()
    local RT = require("s2_rt")
    local A5 = string.char(0xA5)
    check("fast read: rt.str_all_equal helper present + gated in rt",
        rt_src:find("function R._str_all_equal(s, byte_val)", 1, true) ~= nil and
        rt_src:find("function rt.str_all_equal(s, byte_val)", 1, true) ~= nil and
        rt_src:find("function rt.has_byte_different_fast(addr, len, byte_val)", 1, true) ~= nil)
    check("fast read: _str_all_equal exact/partial/empty",
        RT._str_all_equal("", 0) == true and
        RT._str_all_equal(string.rep("\0", 64), 0) == true and
        RT._str_all_equal(string.rep("\0", 64), 0xA5) == false and
        RT._str_all_equal(string.rep(A5, 0x28000), 0xA5) == true and
        RT._str_all_equal(string.rep(A5, 0x28000 - 1) .. string.char(0xA4), 0xA5) == false and
        RT._str_all_equal(string.rep(A5, 0x1000), 0xA5) == true)
    check("fast read: read_fs_address_bytes string poison check gated on S2_FAST_READ",
        promote_src:find("if _G.S2_FAST_READ == true then", 1, true) ~= nil and
        promote_src:find("if rt.str_all_equal(chunk, 0xA5) then", 1, true) ~= nil and
        promote_src:find("if not rt.has_byte_different_fast(output_buf + prefix, take, 0xA5) then", 1, true) ~= nil and
        promote_src:find('local chunk = rt.rd(output_buf + prefix, take)', 1, true) ~= nil)
    check("fast read: scan_diff chunked rd gated on S2_FAST_READ",
        promote_src:find("local SCAN_CHUNK = 0x40000", 1, true) ~= nil and
        promote_src:find("local prev_chunk = rt.rd(prev_buf + off, take)", 1, true) ~= nil and
        promote_src:find("scan_block(str_sub(prev_chunk, boff + 1, boff + btake),", 1, true) ~= nil and
        promote_src:find("scan_block(rt.rd(prev_buf + off, take), rt.rd(cur_buf + off, take), off, take)", 1, true) ~= nil)
    check("fast read: inspect capture chunk string poison check gated on S2_FAST_READ",
        scan_src:find("elseif _G.S2_FAST_READ == true then", 1, true) ~= nil and
        scan_src:find("unreadable = rt.str_all_equal(chunk_str, 0xA5)", 1, true) ~= nil and
        scan_src:find("unreadable = not rt.has_byte_different_fast(capture_buf, config.ROOT_CAPTURE_CHUNK, 0xA5)", 1, true) ~= nil)
    check("fast read: inspect scan plain find + inline u64 prefilter gated on S2_FAST_READ",
        scan_src:find("local pos = str_find(chunk_str, owner_tail_expected, 1, true)", 1, true) ~= nil and
        scan_src:find("local hdr_pat = header0_str .. header1_str", 1, true) ~= nil and
        scan_src:find("local b1, b2, b3, b4, b5, b6, b7, b8 = str_byte(chunk_str, off + 1, off + 8)", 1, true) ~= nil and
        scan_src:find("local w0 = P.u64(chunk_str, off)", 1, true) ~= nil)
    check("fast read: domain_entries table block read gated on S2_FAST_READ",
        kh_ro_src:find("if _G.S2_FAST_READ == true then", 1, true) ~= nil and
        kh_ro_src:find("tbytes = read_fs(table_addr, 0x4000)", 1, true) ~= nil and
        kh_ro_src:find("if not b then b = read_fs(at, 0x30) end", 1, true) ~= nil and
        kh_ro_src:find("b = str_sub(tbytes, rel + 1, rel + 0x30)", 1, true) ~= nil)
end
-- v1.3.6: delivery entry exploita.lua enables the fast read path
-- (_G.S2_FAST_READ = true) before s2_main is required, after the v1.3.5 IPC
-- fast path line; the engine fast paths stay gated on the flag (default off).
do
    local fh = assert(io.open("exploita.lua", "rb"))
    local expl_src = fh:read("*a")
    fh:close()
    local fr_at = expl_src:find("_G.S2_FAST_READ = true", 1, true)
    local ipc_at = expl_src:find("_G.S2_IPC_FAST = true", 1, true)
    local load_at = expl_src:find('require, "s2_main"', 1, true)
    check("delivery v1.3.6: exploita.lua enables fast read path",
        fr_at ~= nil and load_at ~= nil and fr_at < load_at and
        ipc_at ~= nil and ipc_at < fr_at and
        expl_src:find("_G.S2_FAST_READ = true", fr_at + 1, true) == nil)
end
-- Wave read batch (v1.3.7, engine default off): _G.S2_WAVE_READ_BATCH == true
-- replaces the per-lookup rt.rd in the post-join wave analysis (analyze_wave /
-- analyze_pin_wave) with one cached block read per worker plus one roleDoneFlags
-- read.  Live polling inside execute_wave stays per-lookup.  Every branch is
-- gated on the flag; the default path is unchanged.  The delivery entry
-- exploita.lua enables the flag before s2_main is required.
do
    local fh = assert(io.open("exploita.lua", "rb"))
    local expl_src = fh:read("*a")
    fh:close()
    check("wave read batch: new_logical_reader helper in s2_race.lua",
        race_src:find("function M.new_logical_reader(rt)", 1, true) ~= nil and
        race_src:find("block = rt_.rd(worker.base + worker.proof.resultsOffset, (nc + 2) * 8)", 1, true) ~= nil and
        race_src:find("if raw8 == P.SENTINEL_BYTES then return nil end", 1, true) ~= nil)
    check("wave read batch: execute_wave live polling not batched",
        race_src:find("local post_tick = M.read_logical_result(rt, w, w.send_li + 1)", 1, true) ~= nil and
        race_src:find("if M.read_logical_result(rt, w, w.send_li + 1) == nil then", 1, true) ~= nil)
    check("wave read batch: analyze_wave reader + roleDoneFlags gated on S2_WAVE_READ_BATCH",
        wave_src:find('if _G.S2_WAVE_READ_BATCH == true and type(M.new_logical_reader) == "function" then', 1, true) ~= nil and
        wave_src:find("read_lr = M.new_logical_reader(rt)", 1, true) ~= nil and
        wave_src:find("if _G.S2_WAVE_READ_BATCH == true then", 1, true) ~= nil and
        wave_src:find("local flags = rt.rd(gates.roleDoneFlags, max_rid + 1)", 1, true) ~= nil and
        wave_src:find("local pin_send_rc   = read_lr(rt, w9, setup.waveData.pinLogicalIdx)", 1, true) ~= nil and
        wave_src:find("if rt.rd_u8(gates.roleDoneFlags + rid) ~= 0 then", 1, true) ~= nil)
    check("wave read batch: analyze_pin_wave reader gated on S2_WAVE_READ_BATCH",
        det_src:find('if _G.S2_WAVE_READ_BATCH == true and type(M.new_logical_reader) == "function" then', 1, true) ~= nil and
        det_src:find("local pin_send_rc   = read_lr(rt, w9, setup.waveData.pinLogicalIdx)", 1, true) ~= nil and
        det_src:find("local canary_start = read_lr(rt, w6, w6.send_li - 1)", 1, true) ~= nil)
    local wb_at = expl_src:find("_G.S2_WAVE_READ_BATCH = true", 1, true)
    local fr_at2 = expl_src:find("_G.S2_FAST_READ = true", 1, true)
    local ipc_at2 = expl_src:find("_G.S2_IPC_FAST = true", 1, true)
    local load_at2 = expl_src:find('require, "s2_main"', 1, true)
    check("delivery v1.3.7: exploita.lua enables wave read batch",
        wb_at ~= nil and load_at2 ~= nil and wb_at < load_at2 and
        fr_at2 ~= nil and fr_at2 < wb_at and
        ipc_at2 ~= nil and ipc_at2 < fr_at2 and
        expl_src:find("_G.S2_WAVE_READ_BATCH = true", wb_at + 1, true) == nil)
end
-- Stage C read fast (candidate, default off): _G.S2_KH_READ_FAST == true
-- merges the endpoint descriptor validation read and the data read of a
-- pointer-changing read_fs into one storage IPC (s2_kaihen._endpoint_layer),
-- and batches gate.step's selections+row window read and 0x100 request read
-- (s2_kh_ro._gate_read_state / _gate_read_request).  Every branch is gated on
-- the flag; the default path is unchanged.  The delivery entry exploita.lua
-- enables the flag before s2_main is required.
do
    check("kh read fast: endpoint layer extracted + gated on S2_KH_READ_FAST",
        kh_src:find("function M._endpoint_layer(ctx, fs, rt, arena_alloc, log_fn)", 1, true) ~= nil and
        kh_src:find("local epl = M._endpoint_layer(ctx, fs, rt, arena_alloc, kh_log)", 1, true) ~= nil and
        kh_src:find("if _G.S2_KH_READ_FAST == true and ep.dataOffset > ep.dataEntryOffset then", 1, true) ~= nil and
        kh_src:find("if ep_combined_buf and (addr + at) ~= ep.pointer then", 1, true) ~= nil and
        kh_src:find("local r = fs.ipc_storage_read(ctx.candidateHandle, ep.dataEntryOffset, head_len + len, ep_combined_buf)", 1, true) ~= nil and
        kh_src:find("KH: retained pointer readback differs", 1, true) ~= nil)
    check("kh read fast: endpoint default set_pointer path unchanged",
        kh_src:find("local function set_pointer(addr)", 1, true) ~= nil and
        kh_src:find("local entry_s = ep_storage_read(ep.dataEntryOffset, 0x30)", 1, true) ~= nil and
        kh_src:find("local function read_fs(addr, len)", 1, true) ~= nil and
        kh_src:find("local parts = {}\n        local at = 0\n        while at < len do\n            local take = math_min(0x4000, len - at)", 1, true) ~= nil)
    check("kh read fast: gate read helpers gated on S2_KH_READ_FAST",
        kh_ro_src:find("R._gate_read_state = gate_read_state", 1, true) ~= nil and
        kh_ro_src:find("R._gate_read_request = gate_read_request", 1, true) ~= nil and
        kh_ro_src:find("if _G.S2_KH_READ_FAST == true and row_off >= sel_len and (row_off + 0x88) <= 0x4000 then", 1, true) ~= nil and
        kh_ro_src:find("if _G.S2_KH_READ_FAST == true then", 1, true) ~= nil and
        kh_ro_src:find("local sel, ses = gate_read_state(read_fs, g.row.address, g.waiters)", 1, true) ~= nil and
        kh_ro_src:find("local hdr, req100 = gate_read_request(read_fs, g.row.request)", 1, true) ~= nil and
        kh_ro_src:find("local req_bytes = req100 or read_fs(g.row.request, 0x100)", 1, true) ~= nil)
    local fh = assert(io.open("exploita.lua", "rb"))
    local expl_src = fh:read("*a")
    fh:close()
    local kh_at = expl_src:find("_G.S2_KH_READ_FAST = true", 1, true)
    local wb_at3 = expl_src:find("_G.S2_WAVE_READ_BATCH = true", 1, true)
    local load_at3 = expl_src:find('require, "s2_main"', 1, true)
    check("delivery v1.3.8: exploita.lua enables kh read fast",
        kh_at ~= nil and load_at3 ~= nil and kh_at < load_at3 and
        wb_at3 ~= nil and wb_at3 < kh_at and
        expl_src:find("_G.S2_KH_READ_FAST = true", kh_at + 1, true) == nil and
        expl_src:find("_G.S2_KH_READ_FAST = true", 1, true) == kh_at)
end

-- v1.4.0: Civ-Autoloader v1.7.8-beta speed/reliability/clean-exit + kaiHEN 1.0.0
do
    local rt_src_fh = assert(io.open("s2_rt.lua", "rb"))
    local rt_s = rt_src_fh:read("*a"); rt_src_fh:close()

    check("v1.4.0 commit-not-confirmed hard stop + latch in copy header",
        wave_src:find("commitResult           = commit_res,", 1, true) ~= nil and
        wave_src:find('campaign_state.copyCommitUnconfirmed = true', 1, true) ~= nil and
        wave_src:find('failureReason = "commit-not-confirmed-latched"', 1, true) ~= nil and
        wave_src:find("wres.commitResult ~= nil and wres.commitResult ~= 0", 1, true) ~= nil)

    check("v1.4.0 cleanup skips retire/dirty cleanup on commit-not-confirmed",
        scan_src:find("campaign_state.copyCommitUnconfirmed == true", 1, true) ~= nil and
        scan_src:find("CLEANUP: commit-not-confirmed; leaving dirty file and alias untouched.", 1, true) ~= nil)

    check("v1.4.0 Stage B switches gated (base attempts / copy waves / resweep)",
        main_src:find("function M.base_attempts()", 1, true) ~= nil and
        main_src:find("_G.S2_BASE_ATTEMPTS", 1, true) ~= nil and
        main_src:find("opts.maxAttempts or M.base_attempts()", 1, true) ~= nil and
        race_src:find("_G.S2_MAX_COPY_WAVES_PER_STEP ~= nil", 1, true) ~= nil and
        wave_src:find("_G.S2_MAX_COPY_WAVES_PER_STEP ~= nil", 1, true) ~= nil)

    local pr_src_fh = assert(io.open("s2_promote.lua", "rb"))
    local pr_src = pr_src_fh:read("*a"); pr_src_fh:close()
    check("v1.4.0 blind resweep gated by S2_BLIND_RESWEEP (default off)",
        pr_src:find("tonumber(_G.S2_BLIND_RESWEEP or 0)", 1, true) ~= nil and
        pr_src:find('"resweep-" .. tostring(si)', 1, true) ~= nil and
        pr_src:find('failureReason = "commit-not-confirmed"', 1, true) ~= nil)

    check("v1.4.0 regime gate enforce switch default off",
        det_src:find("if _G.S2_REGIME_GATE_ENFORCE == true then", 1, true) ~= nil and
        det_src:find("enforceBlocked = true", 1, true) ~= nil)

    local exit_fn_start = kh_src:find("function M.request_clean_exit(rt, log_fn)", 1, true)
    local exit_fn_body = exit_fn_start and kh_src:sub(exit_fn_start, exit_fn_start + 3500) or ""
    check("v1.4.0 kaiHEN 1.0.0 bootstrap paths + version/fnv + clean exit precheck",
        kh_src:find('"/kaihen/bin/bootstrap.bin",', 1, true) ~= nil and
        kh_src:find('"/kaihen/bootstrap.bin",', 1, true) ~= nil and
        kh_src:find('"/bootstrap.bin",', 1, true) ~= nil and
        kh_src:find("function M.fnv1a32_hex(str)", 1, true) ~= nil and
        kh_src:find("SD bootstrap=%s size=%d fnv=%s system.json=%s", 1, true) ~= nil and
        kh_src:find("function M.clean_exit_precheck_pure(", 1, true) ~= nil and
        kh_src:find('exit_application = 0x1E7010,', 1, true) ~= nil and
        kh_src:find('exit_wrapper     = 0x0F1260,', 1, true) ~= nil and
        kh_src:find('exit_app_sig     = "f30f1ef8fd7b01a9fd430091684b0090"', 1, true) ~= nil and
        exit_fn_start ~= nil and
        -- Never call ExitApplication directly from Lua main thread via call_deep:
        exit_fn_body:find("call_deep", 1, true) == nil)

    check("v1.4.0 clean exit safety gates (fake workers, thread live, clean retire)",
        kh_ro_src:find("ctx.apiWorkerHandleFree == true then", 1, true) ~= nil and
        kh_ro_src:find("ctx.bootstrapThreadLive ~= false then", 1, true) ~= nil and
        kh_ro_src:find("if thread_live then", 1, true) ~= nil and
        kh_ro_src:find("M.request_clean_exit(rt, kh_log)", 1, true) ~= nil and
        kh_ro_src:find("set_retained_pointer_fn(ep.array)", 1, true) ~= nil)

    check("v1.4.0 donor fast cache (zero commit on verified hit) gated",
        rt_s:find("if _G.S2_DONOR_FAST_CACHE == true and all_reused then", 1, true) ~= nil)

    local v14_flags = {
        "_G.S2_BASE_ATTEMPTS = 16",
        "_G.S2_MAX_COPY_WAVES_PER_STEP = 6",
        "_G.S2_BLIND_RESWEEP = 1",
        "_G.S2_REGIME_GATE_ENFORCE = true",
        "_G.S2_KH_CLEAN_RETIRE = true",
        "_G.S2_KH_CLEAN_EXIT = true",
    }
    local ok_all = true
    for _, entry in ipairs(autorun_entries) do
        local fh2 = assert(io.open(entry[1], "rb"))
        local src2 = fh2:read("*a"); fh2:close()
        local load_pos = src2:find(entry[2], 1, true)
        for _, flag in ipairs(v14_flags) do
            local pos = src2:find(flag, 1, true)
            if not (pos and load_pos and pos < load_pos) then
                ok_all = false
            end
        end
    end
    check("delivery v1.4.0: all 3 press-A entries enable v1.4.0 flags before s2_main", ok_all)
end

-- ---------------------------------------------------------------------------
-- 5. Summary
-- ---------------------------------------------------------------------------
io.write("\n")
if failures == 0 then
    io.write("ALL OFFLINE CHECKS PASSED\n")
    os.exit(0)
else
    io.write(string.format("OFFLINE CHECKS FAILED: %d failure(s)\n", failures))
    os.exit(1)
end
