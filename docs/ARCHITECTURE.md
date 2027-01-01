# Technical Details (ARCHITECTURE)

This document describes the complete working principle of `nora2-semi-untethered`: the runtime environment, entry chain, Stage A/B/C/D phases, key data structures, and porting notes relative to the upstream *Seedsow Lullaby* version.

> Line-by-line evidence for offsets (symbol names, disassembly) is in [`OFFSETS.md`](OFFSETS.md); testing and acceptance methods are in [`TESTING.md`](TESTING.md).

---

## 1. Runtime Environment and Constraints

| Item | Description |
| --- | --- |
| Console | Nintendo Switch 2 (Ounce), Horizon OS |
| Target title | *Nora 2 Demo* `010012900d38a000` (Artemis Engine game) |
| Script VM | Artemis Engine's built-in Lua 5.1 (luabind), in the same process and same main thread as the game logic |
| Entry mechanism | `inject.iet` in the save data is executed by the engine at startup (`[lua] include_lua(engine) … [/lua]`) |
| Base package primitives | The original `core.lua` (alula / nere2hax's n2h) initializes `_G.n2h`: ROP `call_deep`, JOP emitter (`new_emitter`), `str_addr`, offset table, etc. |
| Address convention | All offsets are "file offset == runtime offset" (image base 0); `sdk_base` / `main_base` are leaked by `core.lua` |

### 1.1 Execution Model

- **Synchronous execution**: Every step of `/eval` (the Y-mode HTTP server) and the frame runner executes synchronously on the engine's main thread.
- **Screen refresh timing**: Artemis refreshes the screen only after Lua returns to the engine. Therefore:
  - While a synchronous `/eval` runs for a long time, the screen does not refresh (measured on console: 20 log lines spaced 1 second apart all appeared together when `/eval` returned). To debug long chains, use `boot_watch.py --trace`: it streams each log line back to the PC in real time as `@T <line>\n` over the `/eval` TCP connection.
  - The delivery path uses the **frame runner**: it advances only one sub-phase per frame (`e:setEventHandler{ onEnterFrame = "s2_step_frame" }`), so logs between phases appear on screen immediately.
- **`io.open` constraint**: `io.open` works on `save:/`; **`io.open` on `sdmc:/` crashes the game process directly**. SD card reads and writes must go through `SdCardFileSystem` IPC reads (`s2_rt.sd_read_file`) or writes via an already-open `IFile` through `pm` / FS (`s2_main.append_sd_log`).
- **Save quota**: Available space in `save:/` on Nora 2 Demo is about 31.42 MiB. The chain needs `DIRTY_FILE_SIZE (7 MiB) + 0x400000 + 0x10000` of headroom (see §4.3).
- **Entry concurrency prohibition**: The frame runner and a synchronous `M.run()` may not be triggered simultaneously in the same process (`M._frameRunnerActive` guard; `S2_AUTORUN_MAIN` must be explicitly `true` to start automatically).

---

## 2. Entry Chain (What Happens When You Press `A`)

```text
Game launch
  └─ inject.iet: include_lua(engine)
       ├─ Hold MINUS → recovery mode: e:include("save:/inject.lua") → original launcher → HTTP 8080
       └─ Otherwise if save:/inject2.lua exists → e:include("save:/inject2.lua")
            └─ Console layer init (lyc black background 1280x720, proggy.ttf, chgmsg text layer)
            └─ Print menu:
                 switch-artemis-launcher (Nora 2 + kaiHEN)
                 A : Run semi-untethered kaiHEN (exploita2.lua)
                 B : Slot 2 (exploitb.lua)
                 Y : HTTP server (cpypwn :8080)
            ├─ Press A → launch("exploita"):
            │     e:include(save:/core.lua)        -- initialize _G.n2h
            │     e:include(save:/exploita2.lua)   -- if present (not used in this package)
            │     otherwise e:include(save:/exploita.lua)
            │       └─ set package.path + delivery config block + _G.S2_AUTORUN_MAIN = true
            │       └─ pcall(require, "s2_main")
            │            └─ tail: S2_AUTORUN_MAIN == true and _G.n2h
            │                 → consume flag → start_frame_runner() (when e:setEventHandler is present)
            │                   → register onEnterFrame = "s2_step_frame", run the whole chain frame by frame
            ├─ Press Y → launch("http"): core.lua + http.lua → original HTTP server :8080 (/eval, /save, /delete, /status)
            └─ Press B → launch("exploitb"): requires save:/exploitb.lua (not provided in this package)
```

### 2.1 `inject2.lua` (Updated Launcher)

- Creates a full-screen black background `lyc id="0"` and a console font layer (`fontinit` + `chgmsg id="debug_mw" stack="0"`), with menu text emitted via `print`.
- `launch(mode)`: prefers `save:/<mode>2.lua` (e.g. `exploita2.lua`, `http2.lua`), otherwise `save:/<mode>.lua`; runs `e:include("save:/core.lua")` and then `e:include(payload)`.
- Recovery key: the `inject.iet` layer skips `inject2.lua` when MINUS is held.
- This port only changes the menu title line to `(Nora 2 + kaiHEN)`; the logic is identical to upstream `seedsow-semi-untethered`'s `inject2.lua`.

### 2.2 `exploita.lua` (Slot A Delivery Entry)

```lua
_G.S2_HOLE_READ_SIZE   = 0xC0000   -- matches boot_watch's stage_c_full template
_G.S2_USE_PIN_SESSION  = true
_G.S2_VERIFY_THREAD_UNMAP = true
_G.S2_SKIP_ALIAS_HEALTH   = true
_G.S2_QUIET_THREAD_LOG    = true
_G.S2_KH_ALLOW_CHAIN   = true      -- Stage C fail-closed gate
_G.S2_KH_WAKE_HOLD_MS  = 1
_G.S2_ALIAS_BUCKET_START = 1
_G.S2_EW_DIAG          = true
_G.S2_CURRENT_STAGE    = "full"

_G.S2_AUTORUN_MAIN = true
local ok, err = pcall(require, "s2_main")
```

`exploita2.lua` and `core2.lua` are alternate entries with the same configuration block (`dofile("save:/s2_main.lua")`), included in the repository but not in the save package.

### 2.3 Frame Runner (`s2_main.start_frame_runner`)

- Pure `onEnterFrame` state machine (no coroutines): the global function `s2_step_frame` is called once per frame by the engine, advancing one sub-phase each time and immediately calling `flush_new_lines()` to refresh the screen:
  `setup → campaign → alias → discover → promote → [next attempt | kaihen] → [cleanup] → done`
- Logging: `buf_log` accumulates into `log_lines`; beyond 22 lines `_G.n2h_clear()` is called to clear and redraw the screen (keeping the newest lines visible). `_G.S2_LAST_LOG` points to the complete log array of the most recent run (readable via Y-mode `/eval`).
- Multiple attempts: `BASE_ATTEMPTS = 10`; each round `RACE.create_config(attempt_idx)` rotates the alias bucket start (`S2_ALIAS_BUCKET_START + (attempt-1)`); on failure, the previous round's `timingSchedule` is carried into the next round (`FS.retune_wave_schedule` adaptation).
- Wrap-up: `finish_run()` appends the entire log via `fs.clone_object(domainSession…)` → `OpenSdCardFileSystem` → `IFile::Write(offset, size, WriteOption=Flush)` to `sdmc:/kaihen/nora2_run.log`, then sets `e:setEventHandler{ onEnterFrame = "n2h_launcher_idle" }` and clears runtime state other than `_G.S2_LAST_LOG`. Since v1.3.2, `append_sd_log` checks `M.log_should_rotate(offset, #text, M.log_max_bytes())` before appending: when `offset + #text` exceeds the limit (default 512 KiB, overridable via `_G.S2_LOG_MAX_BYTES`; `<= 0`/`false` disables rotation), the current file is renamed via `ipc_rename_file` to `nora2_run.log.1` (single-generation backup) and a new file is written from offset 0; on failure it falls back to continuing the append.
- Safety guards: if an unresolved exception occurs in the `cleanup`/`kaihen` phase, it prints `STOP: retry unsafe! / STOP: state unverified! / STOP: cleanup failed! / STOP: Stage C failed! … DO NOT close game; hold Power 15s to power off`, prompting a hard power-off.
- Synchronous `M.run()` (the `/eval` / `boot_watch.py` path) and the frame runner share the same `M.run_single_attempt`.

---

## 3. Runtime Primitives (`s2_prim.lua` / `s2_rt.lua`)

### 3.1 `s2_prim.lua`

- 64-bit integer arithmetic (split into 32-bit pairs: `u64_pair` / `u64s` / `signed32`, etc., since Lua 5.1 has no native 64-bit integers).
- HIPC/CMIF packing: `M.packet(command, input, opts)` builds the request header, descriptors, and buffer descriptions (X pointer / A static / B static / receive list / special `pid` block / `copies`); `domain_packet` / `domain_control` / `domain_close_object` carry CFUNC context.
- Response parsing: `M.parse_response` extracts `transport` / `result` / `moves` (out handles, copy handles), etc.
- `M.OFFSETS`: SDK / MAIN offset table (see [`OFFSETS.md`](OFFSETS.md)).
- `M.build_worker_frame(base, size, calls, sdk, main)`: constructs a worker ROP frame (see §3.2).

### 3.2 Thread ROP Frame Runtime (`s2_rt.lua`)

There is no directly usable native pthread service in Nora 2's game process; all concurrent execution is done by **ROP frame threads** constructed by `s2_rt`:

1. `rt.create_thread_with_frame(entry_calls, …)` creates a real kernel thread via `nn::os::CreateThread` (around SDK offset `0xAF630`) — `ThreadManager::CreateThread`, which maps an alias stack in `ThreadManagerImplByHorizon`, `svcCreateThread(entry=0xB3B50, arg=ThreadType*, …)`.
2. The thread entry is taken over by a ROP frame: the frame is chained from `G_LOAD_X0 → G_CALL2 → G_LOAD_X8_CALL5 → G_BLR_X8_KEEP_X0 → G_STORE`, using `new_emitter` (`core.lua`'s JOP emitter) to encode a sequence of arbitrary SDK function calls (including writing return values into `results` cells) into a scratch area allocated per worker.
3. When frame execution finishes it exits via `SVC_EXIT_THREAD`; the main thread waits for thread completion with `PTHREAD_JOIN` (SDK `0x47B790`) and, per `S2_VERIFY_THREAD_UNMAP`, verifies with `svcQueryMemory` that the alias region has been unmapped (to prevent alias stack leaks).
4. Before each "wave", `backup_frames` / `restore_frames` restore the frame region to its initial snapshot, allowing the same set of 13 workers to repeatedly execute different IPC sequences.

Key offsets (details in `OFFSETS.md`): `PTHREAD_CREATE 0x47B784`, `PTHREAD_JOIN 0x47B790`, `PTHREAD_EXIT 0x47B780`, `LONGJMP 0x477EA4`, `SVC_EXIT_THREAD 0x0D96CC`, `OS_TICK 0x0ADAB0`, `OS_CHANGE_PRIO 0x0AD790`, `THREAD_IMPL_GET_PRIORITY 0xB3DC0`.

Other `rt` capabilities: `alloc_page` / `free_raw` (allocating Page memory via `core.lua`'s `n2h` with allocation tracking), `rd` / `wr` / `safe_read`, `query_memory` (`svc #0x06`, Nora 2 writes back only 32 bits of the return value), `now_ms`, `sd_read_file`, `bind_kh_api_workers` (§5.2).

---

## 4. Stage B: `fsp-srv` Race, Cache Alias, and Privilege Escalation

Stage B is the most probabilistic part of the whole chain (see `s2_race.lua` / `s2_wave.lua` / `s2_promote.lua` / `s2_scan.lua`).

### 4.1 Stage A — setup (`RACE.setup_attempt`)

1. `fs.open_fsp_session()` opens a root session; with `S2_USE_PIN_SESSION`, a separate **pin session** is opened as well (not queued behind the filesystem lock of the hole read).
2. `fsdirect.find_mount` locates the `save` mount, and the object chain `accessor+0x28 (impl) → impl+0x08 (CmifProxy<IFileSystem>) → +0x10 (session manager) → +0x40 (pool head) → borrowed domain session` finds a domain session usable for `save` (Nora 2 has no clonable save CMIF session, see §6).
3. Cleans up leftover `/hole` and `/NS2_GAP_*` from a previous interrupted run; creates a scratch directory tree and a 1-byte canary file under `save:/`.
4. Opens `IStorage` (`cmd 200 OpenContentStorage`) and an auxiliary storage handle, and reads allocation counters (`cmd 1009`) as a baseline.
5. Allocates 13 role request packets (`REQ[1..13]`, 0x2000 pages each) and per-role buffer pages, plus the gate synchronization block (`gate_block` 0x4000, containing 13×16B pthread slots, completed/preset flags, handle slots, etc.).
6. `build_wave_infrastructure` creates `ThreadType` and ROP frames for the 13 workers; `pthreadSlots` records each thread handle, and gate events are initialized with the `nn::os::InitializeEvent` family (`EVENT_INIT 0x0AA260`, etc.).
7. Logs `SETUP: scratch tree & 13 pthread workers ready`.

### 4.2 The 13 Worker Roles (`s2_race.create_config`)

`roleLabels = {commit, bottleneck, frag0, frag1, frag2, frag3, canary, filler0, filler1, release, guard0, guard1, trigger}`

- Each role synchronizes via gate events in `pthreadSlots` and issues its IPC request staggered according to `roleDelays` (default `{0, 300000, 350000, 450000, 550000, 650000, 1700000, 2000000, 2150000, 2800000}` in ns units) and `guardDelays`:
  - role 0 `commit`: Commit (cmd 10)
  - role 1 `bottleneck`: `IStorage::Read` (hole read, length `HOLE_READ_SIZE`, `0xC0000` in the delivery config; WAVE_READ_SIZE 0x180000)
  - roles 2–5 `frag0..3`: fragment cmd 1002
  - role 6 `canary`: canary `GetEntryType`
  - roles 7–8 `filler0/1`: `RenameFile`
  - role 9 `release`: `CloseObject` (domain close, closes the reservation group)
  - roles 10–11 `guard0/1`: `RenameFile`
  - role 12 `trigger`: trigger `GetEntryType`
- `throughRoles / heldRoles / overlapRoles` describe who is inside the lock, who holds it, and who overlaps, for waveform analysis.

### 4.3 Control Wave Loop (`s2_wave.run_control_wave_loop`)

Up to `MAX_CONTROL_WAVES = 13` waves. Each wave first writes `DIRTY_FILE_SIZE = 7 MiB` (`0x66`) to the dirty file and then runs a 13-worker wave, advancing through profiles in order:

```text
abort-control → abort-hole-control → extent-absent → extent-present → negative → positive
```

- Each profile uses a different gate preset (e.g. `abort-control` sets `completedFlag=1`; `abort-hole-control` sets `spacingPreset=1` and `bottleneckFinished=1`) and checks the corresponding invariants (`abortControl`, `abortHoleControl`, `extentQualified`, `negativeControl`); only when all pass does it proceed to `positive`.
- The `positive` wave fills with `0x42` and observes whether the canary is **redirected** (`canaryRedirect = profile=="positive" and window_ok and observed_redirect and post_healthy`): `canaryRedirect == true` means `canaryQualified`, and the campaign passes (log `CAMPAIGN: qualified canary flip!`).
- Failure: if the canary does not flip and `shape < 10`, set `workerStateSafe=false` and exit; otherwise `FS.retune_wave_schedule` fine-tunes the delay table, the current attempt returns failure, and `s2_main` cleans up and moves to the next attempt.
- `open_reservation_group(root_session, pktBuf, 59)` reserves 59 objects so that `candidateHandle` reuses the exact gap above the canary slot.

### 4.4 Alias Installation (`s2_wave.prepare_and_install_alias`)

1. Baseline: read the 16-byte `control_hex` at offset 0 of `storageHandle`; open `candidate_handle` with `open_content_storage` inside the reservation group, read its first 16 bytes `prime_hex`, and require the two to match, otherwise `candidate-prime-mismatch`.
2. Try 5 buckets in order `ALIAS_BUCKETS = {0x14A0000, 0x13B0000, 0x1450000, 0x1400000, 0x1360000}` (starting point rotated by `S2_ALIAS_BUCKET_START` and the attempt number): first read 16 bytes at that bucket offset from storage; if they differ from `control_hex`, write a **cache alias header** to that location using the 7-step header overwrite (`install_address_header`, driven by `nul_writes`) per the signed-cache plan (`s2_fs.build_signed_cache_plan` / `encode_signed_cache_offset`), so that `candidate_handle` returns `prime_hex` when reading that offset — i.e. pointing `candidate_handle`'s cache at the alias bucket.
3. Read back `candidate_handle` at that offset; `== prime_hex` means `aliasInstalled`; on a miss, attempt to restore the original header and rotate to the next bucket. At most 3 buckets are tried per attempt, with rotation continued in the next attempt.
4. Records `alias_res` (including `retainedEndpointActive`, etc.) for later retire use.

### 4.5 Leak Discovery and Privilege Escalation (`s2_promote.lua` / `s2_scan.lua`)

1. `prepare_release_neighbors` + `release_neighbors_and_find_pointers`: release alias-adjacent objects (post-alias 6-neighbor sequential handle close), snapshot/diff the cache, and find **pointer-shaped candidates** (`is_ptr` lower bound `0x100000000`; `kept=N`).
2. `s2_scan.lua`: single-pass pre-filter scan of the `fsp-srv` root domain table and retained cache, link/pool analysis along candidate chains (`links`/`pools`), then window refinement via `s2_fs.derive_pool_bounds` / `choose_pool_refinement_start`.
3. metadata anchor: for each candidate, read the metadata window (`metadata_window_from_next`), verify `next/prev/extent` relationships and `rootVptr` layout (`domain_delta` / `root_delta`, `make_domain_candidate` / `group_domain_candidates`), yielding a unique root candidate.
4. `qualify_cache_bucket_period` + `qualify_and_promote`: confirm endpoint retention via cache bucket period challenge, then **promote `fsp-srv` to PID=1 and retain the endpoint**:
   - **v1.1.0 speedup**: when `_G.S2_SKIP_PERIOD_PROBE = true`, skip the `0x28000` control-block read and 4 probe waves (always `matchPrime=false` on Nora 2), going directly to the `0x500000` fallback (invalidate → verify prime readback → `build_candidate_plans(0x500000)`); when `_G.S2_SKIP_ALIAS_REQUAL = true`, first read 16 bytes of `candidate_handle@ALIAS_OFFSET`, and skip 6 waves of alias reinstallation only if `== prime_hex`, otherwise fall back to `requalify_alias()`. Both are off by default and enabled in the delivery config block and `stage_c_full` template (Promote ~31→~11 s).
   - Log: `PROMOTE MATCH: target=0x… hdr=8 strength=3`
   - `STAGE B COMPLETE: fsp-srv promoted to PID=1 & endpoint retained!`
   - State `_G.fsKaihen` is populated with `domainSession`, `candidateHandle`, `endpoint`, `domainLayout`, etc. for Stage C.
5. `retire_and_cleanup_attempt`: on failed promotion, clean up scratch / close handles / conditionally `ipc_storage_invalidate`, and determine `safeToRetry`.

**Measured data (35 runs on the evening of 2026-12-18, funnel)**: 4 transport exceptions, 4 full-console freezes, 26 normal returns; of those, 4 campaign misses, 1 alias 3-bucket total FAIL, 21 reaching leak; `kept>0` 7, anchor passed 2. In other words, **the probability of a single attempt passing Stage B is on the order of 10%**, and 10 in-process retries allow the delivery path to reach READY.

### 4.6 Phase 2 Deterministic Wave Engine (Default On Since v1.3.0) and Discovery Blind-Search Speedup (v1.3.1)

Ported from CivSwitchFS 1.7.0 (`src/core/steps/*`), gated by environment switches; off by default in v1.2.0 and earlier → the default path is completely identical to v1.1.0. **Starting with v1.3.0, the delivery config block in `exploita.lua` (and alternate entries `exploita2.lua` / `core2.lua`) enables `S2_DET_WAVE` / `S2_SHOT_LOOP` / `S2_SHOT_RUNG=1` / `S2_REGIME_GATE` by default**, and **starting with v1.3.1, additionally sets `S2_GROOM_ROUNDS=1`** (an existing switch in `s2_promote.lua`, default 3; in the 2026-12-21 logs across 44 runs, `changedBlocks` was always 0 for the `combined-1` / `combined-2` discovery rounds, so the blind search only ran the two snapshots `initial-release` + `combined-0`); clearing the switches restores v1.1.0 behavior (covered by static assertions in `verify_nora_offline.lua` and gated test cases in `test_s2_det.lua`).

| Switch | Step | Description | On-console single-run result (2026-12-20, Y-mode `/eval`) |
| --- | --- | --- | --- |
| `_G.S2_DET_WAVE=true` | 2.2 / 2.3 | pin mini wave (3 workers, `learn_pin_cost` dynamically learns pin cost), class-2 burst page holding (cmd 400 × 128 objects = 1 page `0x1000`, progressing per `S2_BURST_PAGE_SCHEDULE`), deterministic aim/guard dose (`payloadBytesForAim`, 4 guard × 2 chunk, `_G.S2_SHOT_RUNG` selects tier) and removal of the campaign's 5 control waves; `prepare_and_install_alias` verifies geometry by readback and issues `SHOT VERDICT` (hit/short/cross/unreadable) | 2.2: pin 1 wave qualified 7440 B, burst 1 page, Race 29115 ms / Total 58945 ms; 2.3: 7 steps 9 waves, `SHOT VERDICT … verdict=hit`, Race 18691 ms / Total 46267 ms |
| `_G.S2_SHOT_LOOP=true` (+ `S2_DET_WAVE`) | 2.4 | shot loop: readback verdict → short advances config (burst tier) / hit stops or replays (`attemptLimit += 2` replay with same config when `searchBlind`) → replay arming and `explain_config_hold` text (see `decideNextShot` / end of `runAttemptLoop`) | 2 attempts: attempt 1 hit but search blind → replay → attempt 2 hit → READY; single Race 14368 ms, Total 66577 ms |
| `_G.S2_REGIME_GATE=true` | 2.5 | regime gate (log-only): at run start, read cmd 1009 counter[3] (water level) with a self-opened fsp session against `REGIME_TARGET_C3=0x40000`; `Heap baseline:` baseline per attempt; after cleanup, output `REGIME:` line per reference `formatRegimeLine`. The reference drain (read-fill + write-park) was not ported (Nora 2 fresh c3=0x4000 is always in-band) | Single attempt 1 READY: gate `level=0x4000 target=0x40000, no phase to run.`; `REGIME: start=0x4000 before=0x4000 end=0x8000 pin=0x8000 · pages: candidate=0p slots=+4p · carve=one · alias=aliased miss=hit`; Race 14280 ms / Total 41914 ms |
| `_G.S2_GROOM_ROUNDS=1` (existing switch, default 3) | v1.3.1 | discovery groom rounds: `release_neighbors_and_find_pointers` runs only `combined-0` after `initial-release` (round 0), skipping `combined-1` / `combined-2` | 2026-12-21 `/eval` single-variable runs: 19:55 success path `snapshots=2 changedBlocks=5`, `disc=2647ms`, `Total=47928ms`; 19:58 blind search only `round=0`/`round=1`, `snapshots=2 changed=0`, `disc=2617ms Promote=2621ms AttemptTotal=20205ms` (mean of 14 blind searches in det runs: `snapshots=4 / disc=6780ms / Promote=6784ms / AttemptTotal=24881ms`) → replay → attempt 2 hit → `Total=66614ms`; both runs READY |

- Delivery path `exploita.lua`: in v1.2.0 and earlier no Phase 2 switches were enabled (pressing `A` gave v1.1.0 behavior); **starting with v1.3.0, `S2_DET_WAVE` / `S2_SHOT_LOOP` / `S2_SHOT_RUNG=1` / `S2_REGIME_GATE` are enabled by default**, and the `A` delivery path was re-verified (2026-12-20 15:26/15:27): READY → HOME → close Nora 2 → hold `R` → hbmenu (on-screen Total not recorded; 2.5-round `/eval` with the same settings `Total=41914ms`). **Starting with v1.3.1 the same config block additionally sets `S2_GROOM_ROUNDS=1`** (verified in `/eval` single-variable runs, see table above).
- Modules: `s2_aim.lua` (pure functions: geometry, ladder, shot planning, regime formatting), `s2_det.lua` (pin/burst/readback/shot loop/regime runtime); wiring in `s2_race` / `s2_wave` / `s2_scan` / `s2_main` (both runners support the `regime` → `setup` → `campaign`/`alias` … phase sequence).
- 2.6 (thread freeze) is conditional: the 2.1 read-only probe shows the Nora 2 process has only 3 native threads, so it is not done by default.

---

## 5. Stage C: `kaiHEN` Bootstrap (`s2_kaihen.lua` / `s2_kh_ro.lua`)

Stage C enters via `s2_kaihen.run_kaihen(rt, fs, log_fn)` (`s2_kh_ro.lua` provides `M.run_kaihen`, `s2_kaihen.lua` provides RO replacement / LoadNRO / bootstrap helpers). The entry is fail-closed: if `_G.S2_KH_ALLOW_CHAIN ~= true`, it immediately calls `error("… Stage C remains fail-closed …")`.

### 5.1 SD Manifest and Prerequisites

- `M.SD_MANIFEST`: `/kaihen/bin/bootstrap.bin`, `/kaihen/bin/ro/main`, `/kaihen/bin/hen/main`, `/kaihen/bin/game/main` (required); `/hbmenu.nro`, `/switch/ounceshell/ounceshell.nro`, `/kaihen/lib/libounce.so.1`, `/kaihen/system.json` (optional). At startup it automatically locates `bootstrap.bin` (compatible with extraction into `/kaihen/`, `/kaihen-…/` subdirectories, etc.).
- Clone a plain root via a `domain` session → `OpenSdCardFileSystem` (cmd 18) → verify the 8-item manifest, printing `KH: SD manifest verified`.
- Title IDs (8-byte LE): RO `0400000000000037`, HEN `040000000000003a`.
- `sd_evidence_snapshot()` first records the SD state read-only (`layeredfs/status.txt`, `/kaihen/bin/game/main.npdm`, `exefs.nsp`, `plugin-status.txt`, `kaihen.ini`).

### 5.2 API Workers and Real KThread Handles (`s2_rt.bind_kh_api_workers`)

- The `ThreadManager` thread ring of `fsp-srv` is at `layout.sdk + 0x830` (`sdk` being fsp-srv's own SDK base). The 25 nodes in the ring are grouped by entry, filtering out the **7 FS API workers** with `state==3 && size==0xC000 && argument==0`.
- Node fields: **`+0x1B0` = kernel handle, `+0x1B8` = thread id** (this is the fsp-srv / firmware SDK layout; the Nora 2 game's own SDK `ThreadType` layout has `+0x1B0` lock, `+0x1B8` handle — the two are reversed; this was the key correction on 2026-12-19).
- Handle export: clone the notifier, replace backend `+0x24` with the target handle, issue `cmd 0 GetEventHandle` to obtain a copied handle, then restore; a candidate is adopted only if export succeeds and `svcGetThreadId` returns non-zero (try `+0x1B0` first, then `+0x1B8`). Logs:
  `KH: API worker nodes (1b0/1b8): 0x2300d7/0x4f …`
  `KH: 7 API workers bound with KThread handles (+0x1b0, handle[1]=0x14781bf tid[1]=0x4f)`
- If all fail, it falls back to handle-free logic (using 7 in-process `rt.create_thread_with_frame` threads of Nora 2 as cancel-worker KThread placeholders) — this fallback is diagnostic only; HEN in 20261219.1 needs to cancel these workers during the R-launch ParkGate phase, and placeholder threads die when the Nora 2 process exits, causing a full-console freeze (see §7).

### 5.3 PM / Loader / Donor / Gate

- `pm:shell` (`cmd 12 pm:shell GetProcessId`, etc.) and `pm:dmnt` (`cmd 2 GetProcessId`, `cmd 7` scan) are used to find the RO PID and game PID.
- **Loader root clone**: obtain `ldr:ro` via `rt.get_service_sm("ldr:ro")`, then copy the Loader root object (`root 0xc8`) for `LoadNRO`.
- **donor staging** (`rt.prepare_kh_workers_and_donor` / `s2_rt`): read `/main.npdm` (1,264 B) from the current game's CodeFS and `ro/main` (44,220 B, i.e. `M.SD_MANIFEST.ro.path`) from SD, write them to `save:/main` and `save:/main.npdm` and verify by readback (reuse if already present and matching).
- **gate controller** (`s2_kh_ro`): builds a 432-byte `BootstrapArgs` (waiters 64.., workers 120.., receive 148, wait 152, notifier.handle 156, serverCopy 160, eventRead 164, eventWrite 168, table 176, targetDomain 184, targetId 192, donor 200.., `0x040000000000003a` 232, shell 240, monitor 244, `0x040000000000003a` 248, `0x14` 256, 3 260, `pthreadCreate` 264, `pthreadTryWait` 272, `pthreadJoin` 280, sm 288, mapped.handle 292, fsRoot 296, package path 300, fsProcess 396, notifierSession 400, loaderRoot 404). Among these:
  - `pthreadCreate = rt.SDK + P.OFFSETS.SDK.PTHREAD_CREATE` (`0x47B784`)
  - `pthreadJoin = rt.SDK + P.OFFSETS.SDK.PTHREAD_JOIN` (`0x47B790`) — must be the real `pthread_join` (round 8 verification: a placeholder stub makes `!pm.completed` true, and bootstrap fails at `op=5` with `0x1759`)
  - `pthreadTryWait = 0` (the 20261219.1 bootstrap does not read this slot anywhere in its tree)
  - The 7 worker slots hold real FS worker KThread handles

### 5.4 Bootstrap Execution Sequence and Wake Protocol

- Via `pm:shell`'s `StartProcess`, start a worker thread running the bootstrap NRO (after `LoadNRO`); the main thread does not join this worker (bootstrap itself calls `pthread_join` on the PM-launched thread), and a `S2_KH_WATCH_MS` (default 20 s) watchdog limits residence in `op 5..9`.
- Observed `op` sequence (success path):
  `0 → 16 → 17 → 11 → 2 → 3 → 4 → 7 → 10` (round 8: `op 0→16→17→11→2→3→4 (11 wakes) → 7 (real join) → 10`; round 16 reached READY on the first attempt)
- Waking is driven by notifier events per marker: when bootstrap enters `op∈{2,4}` (Park / Mount step), the main loop (one step of the frame runner) sees the marker and issues one `SignalEvent`/`ClearEvent` pulse (`S2_KH_WAKE_HOLD_MS=1`, i.e. pulse width 1 ms); for `op∈{3,5,10}` it immediately does ClearEvent. Logs: `bootstrap step marker op=%d wake #%d holdMs=%d`, `bootstrap wake clear #%d widthMs=%d`, `bootstrap mount mailbox reset`.
- Terminal criterion: `bootstrap record: op=10 result=0x0 pid=<HEN pid> gateRestore=0x0 chanRestore=0x0` → `bootstrap quiet-final op=10 pid=%d` → `=== HEN IS RUNNING === waiting <n>s before retiring cache alias...`.
- `hen_ctl_acquire("boot|settle|post-retire")` finds the HEN Control session of `mig:usr` via TIPC and prints `KH: hen-status[...] status(pid=… proto=… …) game(phase=3 …) layeredfs(phase=10 result=0x0 binding=0x…) launch(…)` (observational only, not part of the decision).

### 5.5 RO Takeover (`s2_kaihen.lua` / `s2_kh_ro.lua`)

The strict order is **terminate → start → LoadNRO** (offline guard in `tools/check_ro_takeover.py`):

1. `pm:shell`'s `TerminateProcess` terminates the old RO service process (measured old RO PID=168).
2. Call `StartProcess` via a separate worker (`rt.create_thread_with_frame`) to launch the replacement RO (new PID=209) — avoiding synchronous blocking; timeout log `KH: pm:dmnt StartProcess timed out`.
3. `LoadNRO` bootstraps `bootstrap.bin` (Loader root of `ldr:ro`).
4. Then bootstrap records `op=10`, and the retire phase:
   - Observes HEN / LayeredFS state via `hen_ctl_acquire` in the `settle` window (≤20 s) until terminal state;
   - `RETIRE: cache invalidated + alias neutralised tx=0x0 rc=0x0` (`retire_workers` / `retire_and_cleanup`);
   - Prints `=== READY! Close Nora 2 and hold R while launching a game ===`.

---

## 6. Nora 2 Porting Notes (Relative to Seedsow Upstream)

| Topic | Seedsow v1.0.2 | Nora 2 Port |
| --- | --- | --- |
| Offsets | `M.OFFSETS` holds Seedsow values | Whole table replaced with Nora 2 values (`docs/OFFSETS.md`): SDK symbols, svc stubs, `.bss` singletons, 8 main ROP gadgets, `MALLOC/FREE`, etc. |
| ROP gadgets | 7 | Added `G_LOAD_X8_CALL5 (0x22391C)`, `G_BRANCH_X2 (0x1C35D4)`, `G_BLR_X8_KEEP_X0 (0x002F20)`; `VCALL8_RESTORE → 0x001334` |
| `svc #0x06` | `q_state` 0x10 bytes | Stub writes back 32-bit pageinfo (`str w1,[x2]`), return value parsed as 32 bits |
| `svc #0x21/0x22` | — | `SendSyncRequest` / `SendSyncRequestWithUserBuffer` arguments `(buf, size, handle)`; `svc #0x26` is `svcBreak` (no GetProcessId stub → `pm:shell cmd 12` / `pm:dmnt cmd 2`) |
| Thread model | `pthread_create/join` available | Not directly usable in-game; 13 workers + all concurrency go through `rt.create_thread_with_frame` ROP frames + `longjmp` frame snapshots |
| save session | `clone_object(save_mount.handle, save_mount.objId)` | No save CMIF session; `fsdirect.lua` reads the save mount object chain (`FileSystemServiceObjectAdapter` → `CmifProxy<IFileSystem>` → session manager pool head → borrowed domain session) |
| Stage C layout | Seedsow process layout constants | Measured on console: fsp-srv's own `sdk` (≠ game `gameSdk`), thread ring `sdk+0x830`, 7 API workers, `holderVptr = rootVptr - 0x7D78`, `manager+0x410` 7×0x110 waiters, `sdk+0x12a0` candidate SM handle, etc. |
| FS worker handles | — | fsp-srv `ThreadType+0x1B0` = kernel handle, `+0x1B8` = tid (opposite of the Nora 2 game SDK's `+0x1B8=handle`); real handles must be exported |
| bootstrap wake | Upstream approach | marker-driven notifier pulse (`S2_KH_WAKE_HOLD_MS=1`), real `pthreadJoin`, watchdog `S2_KH_WATCH_MS` |
| `SVC_SIGNAL_EVENT/CLEAR_EVENT` | Uses `nn::os::SignalEvent` | Nora 2 must use raw svc wrappers `0x0D972C` / `0x0D9734` (take a u32 handle) |

**Key pitfalls encountered at the time (fixed, documented for the record)**

- `SVC_QUERY_MEM` return value is only 32 bits (pageinfo writeback must be read as 32 bits).
- Misusing `SVC_SIGNAL_EVENT` as `nn::os::SignalEvent(EventType*)` writes to the wrong address.
- `ClearEvent` only clears signaled, not generation (`+0x14` generation increment is normal behavior).
- Thread priority: official `main.bin`'s `CreateThread` uses `w5=0x10`; the ROP path defaults to 0 (adjustable with `ChangeThreadPriority`, `OS_CHANGE_PRIO 0x0AD790`).
- alias stack: `WaitThread` discards the result of `UnmapAliasStack`; `svcQueryMemory` verifies whether the alias region is still mapped — failure makes the next `CreateAliasStackUnsafe` go to `AbortImpl`.
- `s2_rt` stack base at `chain + 0x1E000` (`run_chain` stack overflow fix).
- `r2`'s `pthreadJoin` stub caused `op=5 0x1759` (`!pm.completed`), fixed by restoring the real `PTHREAD_JOIN`.
- IO pitfalls: `io.open` on `sdmc:/` crashes; in Y mode `package.path` must be prefixed with `save:/?.lua;save:/lib/?.lua;` before `require` (otherwise the relative `./s2_ui.lua` path crashes on `io.open` too).
- Screen does not refresh during synchronous `/eval` → frame runner splits frames / network trace.

---

## 6.x v1.4.0 Clean exit, canonical endpoint park & kaiHEN 1.0.0

- **Bootstrap ABI**: kaiHEN 1.0.0 keeps `BootstrapArgs` at 432 bytes with identical field offsets, `packagePath="@Sdcard:/kaihen/bin/hen/exefs.nsp"`, `flags=0x14`, `storageId=3`, and final completion `op=10`. Bootstrap now delegates boot plugins to HEN via `TakeBootPlugins` (HEN cmd 26) when HEN 1.0.0 runs it; HEN protocol version is 15.
- **Endpoint retained on success (clean retire)**: HEN's `GameArm` and `LayeredFsHeapChannel` use `MemoryWriter::RetainedStorage` over `input.memory.storage` (`candidateHandle`), `pointer_offset = dataEntryOffset + 0x20` and `data_offset = dataOffset` for subsequent R-launch gate/memory work. Therefore on verified `READY` the loader parks the pointer at canonical `ep.array` (`owner` count stays 0, `owner` header intact), commits save write-through and leaves handles/endpoint live — instead of invalidating offset 0 or writing 16×`0x42` into it (that legacy behavior is retained only when `_G.S2_KH_CLEAN_RETIRE ~= true`).
- **Auto-close (press-`A` delivery path only by default)**: `request_clean_exit` verifies the machine-code signatures of `sdk+0x1E7010` (`nn::oe::ExitApplication`) and `sdk+0xF1260` (`ISelfController::_nn_sf_sync_ExitEv`, cmd 0, returns Result without `AbortImpl`) and checks `g_Interfaces` (`sdk+0xB0C410` → `+0x3A8` `selfController`, `vptr+0x20 == sdk+0xF1260`). It then calls `0xF1260` on a separate `nn::os` child thread (`rt.write_worker_frame` + `rt.create_thread_with_frame`). Non-zero result returns to Lua (child parks in `SleepThread`, never blocks main thread in join); `0` lets AM close the process normally. Skipped unless bootstrap pthread exit is confirmed via non-blocking `svcWaitSynchronization` on its KThread handle, `apiWorkerHandleFree == false`, clean retire succeeded and `_G.S2_KH_NO_CLOSE ~= true`.

## 7. Stage D: After `READY` (R-Launch → hbmenu)

At `READY`, the HEN process (PID around `213`) is resident and LayeredFS is `phase=10 Ready` (binding table installed, e.g. `0x2dc680b000`), with no saved policy (`policy_ready_=false`).

When launching any game while holding **`R`** (kaiHEN 20261219.1's `game_arm.cpp:514 waitForInput()`):

1. Detects R held and no application running → `State::ParkGate` → `gate_->park()` (`loader_gate.hpp`): `inspectForPark` → `replaceWaitForPark` → **`cancelWorkers()` calls `svcCancelSynchronization` on each of the 7 FS workers** → `replaceAndCancel(parent+SelectionOffset, …)`.
2. Loader receives the CodeFS mount request → title switches to the 0x01 path → `GameRequest::Switch1Game` → `publishHomebrewProgram(title)` (writes the binding table via LayeredFsHeapChannel).
3. `restoreGate(0, WaitProcess)` → LayeredFS rtld treats nx-hbloader as an rtld service → **hbmenu**.

If bootstrap was given 7 fake cancel-workers inside the Nora 2 process (handle-free fallback): after returning HOME and closing Nora 2, those KThreads all end, so HEN's ParkGate `cancelWorkers`/`replaceAndCancel` fails on orphaned handles → `restoreGate` spins → **full-console black-screen freeze** (observed in rounds 12–15; after switching to real FS worker handles, rounds 16+ worked normally for `READY → hold R → hbmenu`, and from round 17 launching without R also worked normally).

---

## 8. Module Reference (`lua/`)

| File | Lines | Responsibility |
| --- | ---: | --- |
| `inject2.lua` | 188 | Updated launcher: console layer, A/B/Y menu, `launch(mode)` (priority `<mode>2.lua` → `<mode>.lua`), recovery key handling (skipped by `inject.iet` layer) |
| `exploita.lua` | 98 | Slot A delivery entry: delivery config block (v1.3.4–v1.3.8 switches in CHANGELOG) + `S2_AUTORUN_MAIN = true` + `require("s2_main")` |
| `exploita2.lua` | 45 | Alternate entry (same config block, `dofile("save:/s2_main.lua")`) |
| `core2.lua` | 58 | Alternate safe bootstrap wrapper (same config block) |
| `fsdirect.lua` | — | Direct calls to `FileSystemAccessor` member functions (`find_mount`, etc.); dependency of `s2_race`/`s2_kaihen` |
| `s2_prim.lua` | 904 | 64-bit arithmetic, HIPC/CMIF packing and parsing, `M.OFFSETS`, `build_worker_frame` ROP frames |
| `s2_fs.lua` | 621 | signed-cache plans (`build_signed_cache_plan`/`encode_signed_cache_offset`), lower-window plans, candidate/pool grouping (`derive_pool_bounds`/`choose_pool_refinement_start`), `retune_wave_schedule`, `nul_writes` |
| `s2_fshlp.lua` | 611 | High-level wrapper for `fsp-srv`/`IFileSystem`/`IStorage`/reservation groups (`open_fsp_session`, `open_content_storage`, `ipc_*`, `send_packet`, etc.), `S2_USE_FSDIRECT` debug fallback |
| `s2_rt.lua` | 1062 | Host memory read/write and allocation tracking, `create_thread_with_frame` / `join_thread`, ROP frame backup/restore, `query_memory`, `sd_read_file`, `bind_kh_api_workers`, `prepare_kh_workers_and_donor` |
| `s2_aim.lua` | 712 | Phase 2 geometry math (CivSwitchFS 1.7.0 port, pure functions): `predict_marker_offset`/`is_safe_dose`/`plan_aim_ladder`/`plan_shot_composition`/`resolve_burst_pages`/`build_shot_plan`/`decide_next_shot`, `format_regime_line`/`format_regime_gate_lines`, etc. (default on since v1.3.0) |
| `s2_det.lua` | 1042 | Phase 2 deterministic wave helpers: `learn_pin_cost`, class-2 burst pages, readback verdicts (`classify_readback_slot`, etc.), shot loop (`shot_loop_init`/`build_shot_outcome`/`shot_loop_after_attempt`), regime gate (`regime_gate_run`/`format_regime_attempt_line`); post-`analyze_pin_wave` join queries use cached reads when `_G.S2_WAVE_READ_BATCH == true` (v1.3.7) (default on since v1.3.0) |
| `s2_race.lua` | 1215 | `create_config` (including `DET_SHOT`/shot loop config), `setup_attempt` (dual sessions, request packets, gate, `Heap baseline:`), `build_wave_infrastructure` (13 worker frames), `execute_wave` (ARM/SIGNAL/JOIN), `cleanup_leftover_scratch`, `read_logical_result` / `new_logical_reader` (post-wave result block cached reader, v1.3.7); Phase 2 wiring (default on since v1.3.0) |
| `s2_wave.lua` | 1255 | `run_control_wave_loop` (abort-control → … → positive; det branch runs 0 control waves), `analyze_wave` (`q-*` quiet gate labels, copy counts; post-join queries use cached reads + single `rt.rd` of `roleDoneFlags` when `_G.S2_WAVE_READ_BATCH == true`, v1.3.7), `prepare_and_install_alias` (7 steps / 5 buckets; pin mini wave, burst alignment, readback verdict), `install_address_header`; Phase 2 wiring (default on since v1.3.0) |
| `s2_scan.lua` | 678 | Single-pass pre-filter scan of `fsp-srv` root domain table and retained cache, link/pool analysis, metadata anchor refinement; `retire_and_cleanup_attempt` (including held burst page release, `REGIME:` line) |
| `s2_promote.lua` | 915 | neighbor release, candidate address qualification (`qualify_cache_bucket_period`), `qualify_and_promote` (promotion + endpoint retention; v1.1.0 skip switches `S2_SKIP_PERIOD_PROBE` / `S2_SKIP_ALIAS_REQUAL`), `retire_and_cleanup_attempt` |
| `s2_kaihen.lua` | 1162 | `SD_MANIFEST`, Stage C preflight, SD manifest verification, RO replacement (Terminate/Start), LoadNRO, bootstrap NRO and `BootstrapArgs` assembly helpers, alias retire; endpoint storage layer `M._endpoint_layer` (`set_pointer`/`read_fs`/`write_fs`/`compare_write_fs`/`arm_endpoint`; when `_G.S2_KH_READ_FAST == true`, `read_fs` on pointer changes uses `pointer_and_read` combined descriptor + data in a single storage read, v1.3.8) |
| `s2_kh_ro.lua` | 2153 | Stage C main flow `run_kaihen`: notifier, API worker binding, hen status probe (`hen_ctl_acquire`), donor, gate controller (`wake_gate_event`/`retire_workers`; when `_G.S2_KH_READ_FAST == true`, `gate_read_state` / `gate_read_request` combine selections + session row window reads and reuse the 0x100 request block, `g.step` 29 → 17 IPC, v1.3.8), RO takeover order, bootstrap monitor (`bootstrap_monitor_observe`), `=== HEN IS RUNNING ===` / `=== READY! ===` |
| `s2_main.lua` | 911 | `run_single_attempt` (single Stage B round), `run`, `start_frame_runner`/`s2_step_frame` (press-A frame runner; `regime` → `setup` → … phases, shot loop), `append_sd_log` (v1.3.2 limit + single-generation rotation; pure functions `log_should_rotate` / `log_max_bytes`), `BASE_ATTEMPTS=10` |

---

## 9. Key Constants Quick Reference

| Constant | Value | Location |
| --- | --- | --- |
| `BASE_ATTEMPTS` (max in-process attempts) | 10 | `s2_main.lua` |
| `WAVE_READ_SIZE` | `0x180000` | `s2_race.create_config` |
| `HOLE_READ_SIZE` (delivery) | `0xC0000` (default `0xE0000`) | `exploita.lua` / `s2_race` |
| `DIRTY_FILE_SIZE` | `0x700000` (7 MiB) | `s2_race` |
| `MAX_CONTROL_WAVES` | 13 | `s2_race` |
| `ALIAS_BUCKETS` | `0x14A0000, 0x13B0000, 0x1450000, 0x1400000, 0x1360000` | `s2_race` |
| `MARKER_OFFSET` | `0x2340` (overridden by `payloadBytesForAim` as aim under `S2_DET_WAVE`, e.g. rung1 `0x1670`) | `s2_race` |
| `CONTROL_SIZE` / `CACHE_READ_SIZE` | `0x4000` / `0x200000` | `s2_race` |
| `CANARY_LENGTH` / `EXTENT_SIZE` | `0x5A0` / `0x2440` | `s2_race` |
| `ROOT_CAPTURE_SIZE/BACK/GAP/CHUNK` | `0x4D8000` / `0x500000` / `0x28000` / `0x28000` | `s2_race` |
| `PROMOTE MATCH` criterion | `hdr=8 strength=3` | `s2_promote` |
| FS API worker ring | `fsp-srv sdk + 0x830` (25 nodes → 7 workers) | `s2_kaihen` / `s2_rt` |
| FS worker `ThreadType` fields | `+0x1B0` handle, `+0x1B8` tid | `s2_kaihen` / `s2_rt` |
| SD log | `sdmc:/kaihen/nora2_run.log` (+ `.1` single-generation rotation) | `s2_main` |
| `LOG_MAX_BYTES_DEFAULT` (SD log cap) | `524288` (512 KiB; override via `_G.S2_LOG_MAX_BYTES`, `<= 0` disables) | `s2_main` |

---

## 10. References

- [`OFFSETS.md`](OFFSETS.md) — Nora 2 offset table and line-by-line static evidence
- [`TESTING.md`](TESTING.md) — offline gates and on-console testing / acceptance
- [`CHANGELOG.md`](CHANGELOG.md) — timeline of 18 on-console iteration rounds
- [`INSTALL.md`](INSTALL.md) — installation, upload, and troubleshooting quick reference
