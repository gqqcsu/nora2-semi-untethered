# Nora 2 Semi-Untethered — on-console `fsp-srv` + `kaiHEN` semi-untethered port for Switch 2《Nora 2 Demo》

**On the Nintendo Switch 2 (Ounce), using only the console itself, open《Nora 2 Demo》（`010012900d38a000`）and press `A` at the launcher menu to one-press start `kaiHEN` — no PC, no Wi-Fi, no TCP RPC.**

This project is a complete port of [`seedsow-semi-untethered`](https://gitlab.com/rushinz/seedsow-semi-untethered) v1.0.2 (*Seedsow Lullaby*)'s full `ns2jb` approach — `fsp-srv` privilege escalation + the `kaiHEN` bootstrap chain — to *Nora 2 Demo* (`010012900d38a000`). The entire chain runs in the game's bundled Artemis Engine Lua 5.1 VM, and all payloads reside in `save:/`, so daily use is **100% offline**.

> [!WARNING]
> **Disclaimer — Use at your own risk**
> This project is experimental software and is **not guaranteed to be 100% safe**. It is provided "as is", without warranty of any kind. The authors and contributors are **not** responsible for any save corruption, data loss, or console issues — please back up your save with JKSV before use. Running this chain repeatedly frequently triggers `fsp-srv` race and system-service replacement (the RO service will be terminated and replaced by `pm:shell`), so assess the risk yourself.

> [!IMPORTANT]
> **v1.4.0 (2027-01-01, full press-`A` delivery chain verified on device with kaiHEN 1.0.0: press `A` → auto-closes to HOME → hold `R` → hbmenu)**: `release/nora2-semi-untethered-v1.4.0.zip` (SHA-256 `7209edcfbfeb49154c8e24b6e9f9afda2b1621631ffb9de6ef43fe0c27764e02`, 190,005 bytes) — adapts official **kaiHEN 1.0.0** (note: official `kaihen_1_0_0.zip` puts `bootstrap.bin` at the ZIP root; copy it to `/kaihen/bin/bootstrap.bin` on SD — use `tools/check_kaihen_sd.py --stage-kaihen` or `--kaihen-version 1.0.0` to stage/verify) and ports Civ-Autoloader v1.7.8-beta reliability/speed improvements plus automatic return to HOME after verified `READY`. On-device results (2027-01-01): `/eval` `stage_c_full` reached `READY` on attempt 1 (`Total=23362ms`, `ro_takeover=8104ms`) with 1.0.0 `bootstrap.bin` + a post-1.0.0-tag `hen/main` (`proto=16`, 286,319 B); direct `request_clean_exit` closed Nora 2 to HOME cleanly and the user confirmed hold-`R` launch then opened hbmenu. After fixing an inverted `want_exit` guard (found on the first press-`A` run), the uninterrupted **press-`A` delivery path was verified end-to-end on device: hard power-off → press `A` → auto-closes to HOME → hold `R` → hbmenu**. See `docs/CHANGELOG.md` v1.4.0 and `docs/INSTALL.md` for exact flags, safety gates (real FS worker handles only, non-blocking KThread exit check, canonical endpoint park, `ISelfController::Exit` wrapper `sdk+0xF1260` with full signature/vtable precheck, `S2_KH_NO_CLOSE=true` opt-out) and the kaiHEN 1.0.0 first-R-launch policy-capture note. v1.3.8 and older versions were verified against **kaiHEN 20261219.1**, not 1.0.0.
>
> **v1.3.8 (2026-12-24, verified on device via `/eval` single-variable round, kaiHEN 20261219.1)**: `release/nora2-semi-untethered-v1.3.8.zip` (SHA-256 `880744f1…b9d0d406`, 180,778 bytes) — v1.3.7 + Stage C read batching `_G.S2_KH_READ_FAST = true` (`s2_kaihen.lua` extracts `_endpoint_layer`: pointer-changing `read_fs` dropped from 3 IPC to 2 IPC — write pointer + one `ipc_storage_read(dataEntryOffset, (dataOffset - dataEntryOffset) + len)` covering both descriptor and data simultaneously and executing the same assertions; `arm_endpoint` owner read 7→6 IPC; `s2_kh_ro.lua` gate-state read merges selections + session row window into one read when geometry is satisfied, request header read once at 0x100 and reused as request body on the success path; `g.step` 29→17 IPC/step; read path only, write/assert/default paths unchanged). Offline gates all pass (`test_kh_read_fast.lua` 4 segments equivalent PASS, `verify_nora_offline.lua` 148 items OK); real-device `/eval` single-variable round (`port/build/eval_khread.py`, device uploads `s2_kaihen.lua` 53,077 B + `s2_kh_ro.lua` 108,453 B, clean boot `REGIME GATE level=0x4000`): attempt 1 `DISCOVERY FAIL` (blind search) → attempt 2 READY on first try (`Total=34480ms`, `TIMING[#2] Prep=739 Race=7287 Promote=6411 AttemptTotal=14556ms`); `ro_takeover` 10920 → 8839 ms (−19.1%; same-day control round 11244 ms → −21.4%), `launch.drain` 251 → 178 ms/step, `launch.loop` 2824 → 2010 ms, `derive_layout` 577 → 433 ms, `bind_sessions` 211 → 148 ms, gate core −1836 ms; all 20 waves across two attempts `waves=1 ok=true`. Press-`A` delivery path not re-verified (most recent press-`A` re-verification was v1.3.2).
> **v1.3.7 (2026-12-23, verified on device via `/eval` single-variable round)**: `release/nora2-semi-untethered-v1.3.7.zip` (SHA-256 `8a6d0c18…0a1e28e3c`, 179,519 bytes) — v1.3.6 + post-wave read batching `_G.S2_WAVE_READ_BATCH = true` (`s2_race.new_logical_reader` caches a `(nativeCalls + 2) × 8` result block via one `rt.rd` per worker, `analyze_wave` / `analyze_pin_wave` post-join queries go through the cache, `roleDoneFlags` merged into one `rt.rd`; `execute_wave` in-wave polling unchanged; read path only, result semantics unchanged). Offline gates all pass (`test_wave_read_batch.lua` 3 segments equivalent PASS); real-device `/eval` single-variable round (`port/build/eval_wavebatch.py`, device uploads `s2_det.lua` 51,092 B + `s2_race.lua` 54,785 B + `s2_wave.lua` 65,543 B, clean boot `REGIME GATE level=0x4000`): attempt 1 straight to → READY (`Total=25724ms`); `TIMING[#1] Prep=900 Race=7384 Promote=6391 AttemptTotal=14758ms` (v1.3.6 attempt 3 15400 ms, −4.2%; qual 5038 → 4702 ms); in-wave analyze `a`: alias 7 waves mean ≈51 ms (v1.3.6 ≈102 ms), PIN 70 (172), promote 3 waves 34/74/34 (103/106/106). Press-`A` delivery path not re-verified (most recent press-`A` re-verification was v1.3.2).
> **v1.3.6 (2026-12-23, verified on device via `/eval` single-variable round)**: `release/nora2-semi-untethered-v1.3.6.zip` (SHA-256 `96a06658…2d65bc00e`, 178,479 bytes) — v1.3.5 + read-side batching `_G.S2_FAST_READ = true` (`rt.str_all_equal` string-based poison check; `read_fs_address_bytes` single rd; `scan_diff` 0x40000 bulk read; `inspect_fsp_identity_targets` pure `string.find` + inline u64 pre-filter; `domain_entries` 0x4000 full-table read; read path only, candidate set and log lines unchanged). Offline gates all pass; real-device `/eval` single-variable round (`port/build/eval_fastread.py`, device uploads `s2_rt.lua` 48,740 B + `s2_promote.lua` 46,961 B + `s2_scan.lua` 39,064 B + `s2_kh_ro.lua` 106,798 B, clean boot `REGIME GATE level=0x4000`): 3 attempts (first two `changedBlocks=0` blind search → RETIRE, same type as v1.3.5 round 1), 3rd → READY (`Total=49718ms`, including 2 failed attempts); `TIMING[#3] Promote=6763ms` (v1.3.5 8229 ms, −17.8%: disc 2252→1722 −23.5%, qual 5975→5038 −15.7%), `AttemptTotal` 16993 → 15400 ms (−9.4%); failed-attempt disc 2256/2261 → 1673/1658 ms (−26%); `ro_takeover` 11296 vs 11154 ms (noise). Press-`A` delivery path not re-verified (most recent press-`A` re-verification was v1.3.2).
> **v1.3.5 (2026-12-23, verified on device via `/eval` single-variable round)**: `release/nora2-semi-untethered-v1.3.5.zip` (SHA-256 `6f67a489…dde9aa7`, 176,533 bytes) — v1.3.4 + IPC fast path `_G.S2_IPC_FAST = true` (`s2_rt.rt.wr` caches `N.str_addr(s)`, `s2_fshlp.fs.send_packet` zero-pads to 0x200 on the Lua side then does a single `rt.wr`, saving 1–2 ROP round trips per packet, IPC bytes unchanged). Offline gates all pass; real-device `/eval` single-variable two rounds (`port/build/eval_ipcfast.py`, device uploads `s2_rt.lua`+`s2_fshlp.lua`, clean boot `REGIME GATE level=0x4000`): 20:19 round 3 attempts → READY (`Total=52328ms`), 20:23 confirmation round 1 attempt straight → READY (`Total=28191ms`); `AttemptTotal` 21354 → 17082 / 16993 ms (−20.0% / −20.4%), alias single wave ≈955–967 ms (v1.3.4 ≈1184), `ro_takeover` 12665 → 11136 / 11154 ms, all 40 waves safe join. Press-`A` delivery path not re-verified (most recent press-`A` re-verification was v1.3.2).
> **v1.3.4 (2026-12-23, verified on device via `/eval` single-variable round)**: `release/nora2-semi-untethered-v1.3.4.zip` (SHA-256 `59f4bc5e…65da919`, 177,122 bytes) — v1.3.3 + `exploita.lua` new `_G.S2_FIRST_WAVE_SETTLE_MS = 0` (disables the 500 ms `rt.wait_ms` at the start of each wave in `s2_race.execute_wave`; PIN + 7 alias + 3 promote = 11 waves/attempt). Offline gates all pass; real-device `/eval` single-variable two rounds (`port/build/eval_settle.py`, device engine kept at v1.3.3, clean boot `REGIME GATE level=0x4000`): 19:45 round 4 attempts → READY (`Total=76250ms`, attempt 2 `short` safe-recovered then raised to config=2 hit), 19:52 confirmation round 2 attempts both hit → READY (`Total=48688ms`); both rounds combined 6 attempts 5 hit / 1 short, all 59 waves safe join. Per-wave `xs c=` 617–661 → 115–128, 9-wave hit attempt `AttemptTotal` 19212 → 14529 ms (−4683), 11-wave success-path wave total −5521 ms, same basis single attempt −4784 console ≈ −3.0 s wall clock. Press-`A` delivery path not re-verified (most recent press-`A` re-verification was v1.3.2).
> **v1.3.3 (2026-12-23, verified on device via `/eval`)**: `release/nora2-semi-untethered-v1.3.3.zip` (SHA-256 `3ad9dcc6…07b0afa`, 176,900 bytes) — v1.3.2 + 5 speedups (`s2_rt.lua` thread buffer pool, `s2_race.lua` reset single `wr`, `s2_kh_ro.lua` launch loop reusing walk / drain-to-quiet / `bs.settle500` polling, `S2_EW_DIAG=false`, STOP message prefix) + `hen_settle` probe P2 fix (retire waits 500 ms only when `lfPhase >= 10`, otherwise 2000 ms). Offline gates all pass; real-device `/eval` single round (clean boot `REGIME GATE level=0x4000`): attempts 1–4 hit but discovery 0 candidates (blind search), attempt 5 `PROMOTE MATCH` → `PROMOTION all 3 objects verified with PID=1` → READY, `Total=117695ms` (5 attempts); same-basis single attempt ≈ 39.0 s (v1.3.2 42.5 s, −8.3%: `retire_wait` 2005→506 ms, `bs.settle500` 508→8 ms, `launch.loop` 4080→3540 ms, 11-worker single wave 1825→1700 ms, `ro_takeover` 15438→12929 ms). Press-`A` delivery path not re-verified (most recent press-`A` re-verification was v1.3.2, next item).
> **v1.3.2 archive package (2026-12-21)**: Switch 2 (Ounce) real device, *Nora 2 Demo* `010012900d38a000`, microSD **kaiHEN 20261219.1** ([`SeanHeuc/kaihen` release 20261219.1](https://github.com/SeanHeuc/kaihen/releases/tag/20261219.1)), `release/nora2-semi-untethered-v1.3.2.zip` archive package (`exploita.lua` enables Phase 2 deterministic wave engine switches `S2_DET_WAVE` / `S2_SHOT_LOOP` / `S2_SHOT_RUNG=1` / `S2_REGIME_GATE` and `S2_GROOM_ROUNDS=1` by default; `s2_main.lua` adds SD log 512 KiB limit + single-generation rotation `.1`). Most recent real-device re-verification of the press-`A` delivery path is v1.3.2 (2026-12-21 20:42/20:43: press `A` → READY → HOME → close Nora 2 → hold `R` → hbmenu; default 512 KiB limit, no PC/HTTP); v1.3.1's `S2_GROOM_ROUNDS=1` was verified in `/eval` single-variable round (19:55 / 19:58 READY); v1.3.2's SD log limit + single-generation rotation was verified in `/eval` single-variable round (2026-12-21 20:39, `_G.S2_LOG_MAX_BYTES=4096`: clean boot `level=0x4000` → attempt 1 READY on first try, `Total=42533ms`; old accumulated log rotated to `nora2_run.log.1` 594,528 B, new `nora2_run.log` 12,903 B). Real-device records in `docs/CHANGELOG.md` and `docs/TESTING.md`. Other kaiHEN versions and firmware not verified.

---

## Features

- **Truly semi-untethered**: all 18 Lua 5.1 modules + entry points live in `save:/`. After importing the archive package once, just open *Nora 2 Demo* and press **`A`** at the launcher menu.
- **Zero TCP round trips**: no longer relies on a PC sending RPC over Wi-Fi; instead 13 in-console worker threads run the ROP frames (`pthread` + `longjmp` frame switching) with RAM frame snapshots to run the `fsp-srv` race entirely on the console.
- **Hybrid heap grooming and cache promotion**: `CivSwitchFS`-style neighbor release/handle close + signed-cache planning + `0x4000` cache-chunk pinning, finally verified by metadata anchor check to promote `fsp-srv` to PID=1 and retain the endpoint.
- **Accelerated promote (v1.1.0)**: skips the always-failing `0x28000` bucket period probe (4 waves) and the post-discovery alias re-install (6 waves, auto-fallback to the original path when readback verification mismatches); press `A` → `READY` measured **51.7 seconds** (single-attempt hit; v1.0.0 ≈ 80–98 seconds).
- **Phase 2 deterministic wave engine (on by default since v1.3.0)**: `s2_aim.lua` / `s2_det.lua` port of CivSwitchFS 1.7.0's deterministic shot (pin mini waves, class-2 burst pages, readback adjudication, shot loop) and regime gate; the delivery config block in `exploita.lua` (and alternate entry points `exploita2.lua` / `core2.lua`) enables `_G.S2_DET_WAVE` / `_G.S2_SHOT_LOOP` / `_G.S2_SHOT_RUNG=1` / `_G.S2_REGIME_GATE` — clearing the switches reverts to v1.1.0 behavior; real-device verification records in `docs/TESTING.md` and `docs/CHANGELOG.md`.
- **Discovery blind-search speedup (v1.3.1)**: the delivery config block adds `_G.S2_GROOM_ROUNDS = 1` (`s2_promote.lua` existing switch, default 3). In the 44 executions logged on 2026-12-21, the `combined-1` / `combined-2` discovery rounds never produced a changed block; all candidates came from `combined-0`; set to 1, blind search (0 candidates) only runs the `initial-release` + `combined-0` snapshots (`disc` ≈ 2.6 s vs. original ≈ 6.8 s, saving ~4.2 s per blind search); success path behavior unchanged.
- **SD log limit and rotation (v1.3.2)**: SD log writing in `s2_main.lua` (`sdmc:/kaihen/nora2_run.log`) gets a 512 KiB limit (`_G.S2_LOG_MAX_BYTES` can override, `<= 0` or `false` disables): when the next append would exceed the limit, the current file is renamed to `nora2_run.log.1` (single-generation backup) and the new file starts writing from offset 0; if any rotation step fails it automatically falls back to continuing appends. Total footprint constant at ≤ about 1 MiB + one run, no longer grows unbounded.
- **Per-wave settle disabled (v1.3.4)**: `exploita.lua` delivery config block adds `_G.S2_FIRST_WAVE_SETTLE_MS = 0` — `s2_race.execute_wave` originally had a fixed `rt.wait_ms(FIRST_WAVE_SETTLE_MS)` at the start of each wave (default 500 ms; PIN + 7 alias + 3 promote = 11 waves/attempt, about 5.5 s); the default in `s2_race.lua` is still 500 ms (non-delivery path unchanged), `0` is truthy in Lua so setting it to 0 skips the wait. Real-device `/eval` single-variable two rounds (2026-12-23, 6 attempts 5 hit / 1 short, all READY) verified: ~500 ms saved per wave, 9-wave hit attempt `AttemptTotal` 19212 → 14529 ms, 11-wave success path −5521 ms.
- **IPC fast path (v1.3.5)**: `exploita.lua` delivery config block adds `_G.S2_IPC_FAST = true` (off by default). Each `fs.send_packet` packet was 5 native ROP round trips (`rt.memset(0x200)` + `N.str_addr` + `MEMCPY` + `rt.send_ipc` + `rt.rd`, ≈6.8 ms/packet) → now the 256 B packet is zero-padded to 0x200 on the Lua side then sent with a single `rt.wr` (final 0x200 bytes identical byte-for-byte to `memset+wr`), and `rt.wr` caches `N.str_addr(s)+0x18` by string content (cap 2048 entries / 256 KiB / single entry ≤ 16 KiB; Lua 5.1 strings immutable, GC does not move them), so repeated packets drop to 3 round trips. IPC sequence/content and game heap allocation geometry unchanged; real-device `/eval` single-variable two rounds (2026-12-23) verified: single attempt −20% (`AttemptTotal` 21354 → 17082 / 16993 ms), alias single wave ≈955–967 ms, `g` segment (`open_reservation_group` 59-packet group + reset/configure cache hits) −~175 ms/wave, `launch.loop`/`launch.drain` each −~0.5 s.
- **Read-side batching (v1.3.6)**: `exploita.lua` delivery config block adds `_G.S2_FAST_READ = true` (off by default). `rt.str_all_equal` uses a cached 0xA5-filled string for a single string comparison poison check (`read_fs_address_bytes` / inspect capture blocks each changed from 4 KiB chunked scanning to 1 `rt.rd` + string comparison); `scan_diff` reads 0x40000 bulk into before/after buffers, only slicing back to the original `scan_block` when a block differs; `inspect_fsp_identity_targets` owner tail/array head use pure `string.find`, domain candidates use inline u64 pre-filter; `domain_entries` reads the 0x4000 domain table once, row by row with `str_sub` (out-of-ring nodes fall back to `read_fs`). Read path only (fewer IPC calls, bytes/candidates/logs unchanged); offline equivalence test `tools/test_fast_read.lua` 6 items; real-device `/eval` single-variable round verified: Promote 8229 → 6763 ms (−17.8%), `AttemptTotal` 16993 → 15400 ms (−9.4%).
- **Post-wave read batching (v1.3.7)**: `exploita.lua` delivery config block adds `_G.S2_WAVE_READ_BATCH = true` (engine default off). `s2_race.new_logical_reader` issues a single `rt.rd(worker.base + worker.proof.resultsOffset, (nativeCalls + 2) * 8)` after each worker's wave join to cache the whole result block, then decodes by `proof.logicalResultIndices` slices (SENTINEL → nil, missing logical index → nil, same values as `read_logical_result`); the 10 post-join queries in `s2_wave.analyze_wave` and 8 in `s2_det.analyze_pin_wave` go through the cache, and the 11 `rd_u8` calls for `roleDoneFlags` merge into 1 `rt.rd(max_rid + 1)`; `execute_wave` in-wave live polling stays per-read. About 38 `call_deep` saved per wave (analyze ≈102 → ≈51 ms); offline equivalence test `tools/test_wave_read_batch.lua`; real-device `/eval` single-variable round verified: attempt 1 straight READY, `AttemptTotal` 15400 → 14758 ms (−4.2%), `Total=25724ms`.
- **Stage C read batching (v1.3.8)**: `exploita.lua` delivery config block adds `_G.S2_KH_READ_FAST = true` (engine default off). `s2_kaihen.lua` factors the endpoint storage layer into `M._endpoint_layer`: pointer-changing `read_fs` was 3 storage IPC (write pointer + read 0x30 descriptor verification + read 0x4000 data) → 2 (write pointer + one `ipc_storage_read(dataEntryOffset, head_len + len)` merged read, `head_len = dataOffset - dataEntryOffset = 0x3F70`, running the exact same three assertions on the same buffer), pointer unchanged still 1 IPC, write path unchanged, `arm_endpoint` first owner read 7 → 6 IPC; `s2_kh_ro.lua` gate-state read merges selections (`0x668`) with session row (`0x88`) into one read when `row_off >= 0x668` and `row_off + 0x88 <= 0x4000` (otherwise falls back to two reads), request header read once via `read_fs(request_addr, 0x100)` and reused as request body on the success path; `gate.step` 29 → 17 IPC per step (21 on fallback). Offline equivalence test `tools/test_kh_read_fast.lua` 4 segments (6 assertion-failure texts identical, window boundary 0x3650/0x3651); real-device `/eval` single-variable round verified: `ro_takeover` 10920 → 8839 ms (−19.1%), `launch.drain` 251 → 178 ms/step, gate core −1836 ms, single hit ≈23.3 s.
- **Stage C with real FS worker handles**: in-console SD manifest verification, notifier, `pm:shell`/`pm:dmnt`, Loader root clone, donor staging, gate exchange (Park/Mount/Exchange/Restore), RO takeover, `LoadNRO` booting `bootstrap.bin`, bootstrap argument assembly (KThread handles of 7 real FS API workers) and retire.
- **In-process auto-retry**: a single press of A automatically tries up to 10 rounds (each round changes an alias bucket start), no need to restart the game.
- **Hardware fault-recovery mode**: never modifies original protected files (`save:/core.lua`, `save:/inject.iet`, `save:/inject.lua`, `save:/http.lua`, `save:/proggy.ttf`, the three `.dat`). Hold **`-` (Minus)** then press **`Y`** at boot to always return to the original HTTP server (8080).
- **Does not break normal gameplay**: after `READY`, hold **`R`** and launch any game → enters **hbmenu**; launch without holding `R` → boots the game normally.
- **Automatic telemetry**: the phase timings and logs of every run that reaches `READY` are appended to microSD `sdmc:/kaihen/nora2_run.log` (512 KiB limit + single-generation rotation to `nora2_run.log.1` since v1.3.2).

---

## Validation results (v1.3.8 / v1.3.7 / v1.3.6 / v1.3.5 / v1.3.4 / v1.3.3 / v1.3.2 / v1.3.1 / v1.3.0 / v1.2.0 / v1.1.0)

| Acceptance item | Result |
| --- | --- |
| Clean boot → press **`A`** at launcher menu (no PC, no HTTP) → frame runner runs the full chain → `=== READY! Close Nora 2 and hold R while launching a game ===` | ✅ 2026-12-20 R32 (v1.1.0, `Total=51739ms`, attempt 1 hit); ✅ v1.2.0 15:15 and v1.3.0 (Phase 2 enabled) 15:26 press-`A` delivery path re-verified to READY (Total not recorded); ✅ v1.3.2 (with v1.3.1 `S2_GROOM_ROUNDS=1` + default 512 KiB log limit) 2026-12-21 20:42 press-`A` delivery path re-verified to READY (Total not recorded); ✅ 2026-12-19 round 18 (v1.0.0) |
| `READY` → HOME → close *Nora 2* → **hold `R`** launch game → enter hbmenu | ✅ 2026-12-20 R32 re-verified; ✅ v1.2.0 15:16 and v1.3.0 15:27 re-verified; ✅ v1.3.2 2026-12-21 20:43 re-verified; ✅ rounds 16 / 18 |
| `READY` → HOME → close *Nora 2* → **without `R`** launch game → boot game normally | ✅ round 17 (v1.1.0 did not change that path) |
| PC-driven (`boot_watch.py`, via `/eval`) full chain passes | ✅ rounds 8 / 16; ✅ 2026-12-20 R28–R31 (`bootstrap record: op=10 result=0x0 …` → `=== HEN IS RUNNING ===` → `=== READY! ===`); ✅ 13:56 (v1.2.0 default path, `Total=66667ms`) and 12:59 (Phase 2.5 switches all on, `Total=41914ms`); ✅ 2026-12-21 `S2_GROOM_ROUNDS=1` single-variable round: 19:55 READY on first try (`Total=47928ms`), 19:58 blind search + replay → READY (`Total=66614ms`, blind search `disc=2617ms`, default mean 6780 ms); ✅ 2026-12-21 20:39 v1.3.2 log rotation round (`_G.S2_LOG_MAX_BYTES=4096`, clean boot `level=0x4000`, attempt 1 READY on first try, `Total=42533ms`) |
| SD log limit and rotation (v1.3.2) | ✅ 2026-12-21 20:39 `/eval` single-variable round (`_G.S2_LOG_MAX_BYTES=4096`): old accumulated log 594,528 B rotated to `nora2_run.log.1`, new `nora2_run.log` 12,903 B written from 0 (SD probe `SDLOG` line); offline unit test `test_log_rotation.lua` 20 items; default 512 KiB limit press-`A` delivery path re-verified 2026-12-21 20:42/20:43: press `A` → READY → hold `R` → hbmenu (this round did not trigger rotation, normal append) |
| Per-wave settle disabled (v1.3.4) | ✅ 2026-12-23 `/eval` single-variable two rounds (`_G.S2_FIRST_WAVE_SETTLE_MS=0`, device engine v1.3.3, clean boot `level=0x4000`): 19:45 round 4 attempts → READY (`Total=76250ms`, 1 `short` safe-recovered then raised to config=2 hit), 19:52 confirmation round 2 attempts → READY (`Total=48688ms`); per-wave `xs c=` 617–661 → 115–128, 9-wave hit attempt `AttemptTotal` 19212 → 14529 ms; offline assertions `verify_nora_offline.lua` (`exploita.lua` assignments before `require "s2_main"`, `s2_race.lua` 500 ms default unchanged) |
| IPC fast path (v1.3.5) | ✅ 2026-12-23 `/eval` single-variable two rounds (`_G.S2_IPC_FAST=true` + v1.3.4 settle=0, device uploads `s2_rt.lua` 47,491 B + `s2_fshlp.lua` 27,461 B, clean boot `level=0x4000`): 20:19 round 3 attempts → READY (`Total=52328ms`, `TIMING[#3] AttemptTotal=17082ms`), 20:23 confirmation round 1 attempt → READY (`Total=28191ms`, `TIMING[#1] AttemptTotal=16993ms`); v1.3.4 round 2 success attempt 21354 ms (−20.0% / −20.4%); alias single wave `ms=955–967(d=131–142 g=327–332 w=391–394 a=102)` (v1.3.4 `1184(d=157 g=505 w=412 a=106)`), `ro_takeover` 12665 → 11136/11154; all 40 waves `created=11/11` (PIN 3/3) `joined safe=true`; offline assertions `verify_nora_offline.lua` (5 items: two gates, `P.packet` 256 B, zero-pad equivalence, `exploita.lua` assignment position) |
| Read-side batching (v1.3.6) | ✅ 2026-12-23 `/eval` single-variable round (`_G.S2_FAST_READ=true` + v1.3.5 switches, device uploads `s2_rt.lua` 48,740 B + `s2_promote.lua` 46,961 B + `s2_scan.lua` 39,064 B + `s2_kh_ro.lua` 106,798 B, clean boot `level=0x4000`): 3 attempts (1/2 `changedBlocks=0` blind search → RETIRE, same type as v1.3.5 round 1), 3rd → READY (`Total=49718ms`, `TIMING[#3] AttemptTotal=15400ms`, `Prep=749 Race=7769 Promote=6763`); vs v1.3.5 round 2 success attempt 16993 ms (`Promote=8229`, disc=2252 qual=5975): Promote −17.8% (disc −23.5%, qual −15.7%), `AttemptTotal` −9.4%; failed-attempt disc 2256/2261 → 1673/1658 ms; `ro_takeover` 11296 vs 11154 ms (noise); offline `verify_nora_offline.lua` (8 new assertions) + `test_fast_read.lua` 6 items equivalent PASS |
| Post-wave read batching (v1.3.7) | ✅ 2026-12-23 `/eval` single-variable round (`_G.S2_WAVE_READ_BATCH=true` + v1.3.6 switches, device uploads `s2_det.lua` 51,092 B + `s2_race.lua` 54,785 B + `s2_wave.lua` 65,543 B, clean boot `level=0x4000`): attempt 1 straight → READY (`Total=25724ms`, `TIMING[#1] Prep=900 Race=7384 Promote=6391 AttemptTotal=14758ms`, `disc=1687 qual=4702`); vs v1.3.6 attempt 3 15400 ms: `AttemptTotal` −4.2% (Race −5.0%, Promote −5.5%); in-wave analyze `a`: alias 7 waves 70/34/38/71/34/37/73 (mean ≈51 ms, v1.3.6 ≈102 ms), PIN 70 (172), promote 3 waves 34/74/34 (103/106/106); offline `verify_nora_offline.lua` (5 new assertions + `delivery v1.3.7`) + `test_wave_read_batch.lua` 3 segments equivalent PASS |
| Stage C read batching (v1.3.8) | ✅ 2026-12-24 `/eval` single-variable round (`_G.S2_KH_READ_FAST=true` + v1.3.7 switches, device uploads `s2_kaihen.lua` 53,077 B + `s2_kh_ro.lua` 108,453 B, clean boot `level=0x4000`; 17:43 control round invalid because the device actually ran the v1.3.7 default path due to a missed file upload): attempt 1 `DISCOVERY FAIL` (`changedBlocks=0` blind search) → attempt 2 first try → READY (`Total=34480ms`, `TIMING[#2] Prep=739 Race=7287 Promote=6411 AttemptTotal=14556ms`); `ro_takeover` 8839 vs 10920 / same-day control 11244 ms (−19.1% / −21.4%); T2C vs control: `launch.drain` 3016 → 2137 ms (n=12, 251 → 178 ms/step), `launch.loop` 2824 → 2010 ms (iters=9), `derive_layout` 577 → 433, `bind_sessions` 211 → 148, `launch.park` 402 → 311, `gate_restore` 176 → 124, `arm_endpoint` 79 → 74, gate core −1836 ms; all 20 waves `waves=1 ok=true`, no retry/STOP; offline `verify_nora_offline.lua` 148 items (3 `kh read fast` + `delivery v1.3.8`) + `test_kh_read_fast.lua` 4 segments equivalent PASS |
| Full-chain timing (press-`A` delivery path) | **About 52 seconds** (v1.1.0/v1.2.0 default path, single-attempt hit; R32 `SUMMARY: Prep=975ms Race=24608ms Promote=11439ms ro_takeover=14521ms / Total=51739ms`); v1.3.0 Phase 2 enabled: 2.5-round `/eval` same-switch combination `Total=41914ms` (`Race=14280ms Promote=11307ms ro_takeover=15114ms`, press-`A` measured to READY but Total not recorded); v1.0.0 baseline about 80–98 seconds (`Race≈39.6s Promote≈32.6s ro_takeover≈24.5s` order of magnitude); v1.3.4 per-wave settle disabled measured in `/eval` single-variable round: 11-wave success-path wave total 12317 ms (v1.3.3 17838 ms, −5521 ms), 9-wave hit attempt `AttemptTotal` 14529 ms (v1.3.3 19212 ms); v1.3.5 IPC fast path (+ v1.3.4 settle=0) measured in `/eval` single-variable round: success attempt `AttemptTotal` 17082 / 16993 ms (v1.3.4 21354 ms, −20%), single-attempt hit `Total=28191ms`; v1.3.6 read-side batching (+ v1.3.5 switches) measured in `/eval` single-variable round: success attempt `AttemptTotal` 15400 ms (v1.3.5 16993 ms, −9.4%; Promote 8229 → 6763 ms, −17.8%), press-`A` not re-verified; v1.3.7 post-wave read batching (+ v1.3.6 switches) measured in `/eval` single-variable round: attempt 1 straight READY, `Total=25724ms`, `AttemptTotal` 14758 ms (v1.3.6 15400 ms, −4.2%), press-`A` not re-verified; v1.3.8 Stage C read batching (+ v1.3.7 switches) measured in `/eval` single-variable round: attempt 1 blind-search failed → attempt 2 READY on first try, `Total=34480ms`, `ro_takeover` 10920 → 8839 ms (−19.1%; same-day control 11244 ms → −21.4%), single hit ≈23.3 s, press-`A` not re-verified |

> v1.2.0 default path (Phase 2 switches all off, release `lua/` 14 files) was re-verified on real device on 2026-12-20 13:56 with `/eval` `stage_c_full max_attempts=2`: attempt 1 first try `ok=true` (campaign 6 waves → alias 7+7 waves → discovery 1 candidate → `PROMOTION … PID=1` → `READY`, `Total=66667ms`). Same day 15:15 re-verified the press-`A` delivery path (frame runner, no PC/HTTP): press `A` → `READY` → HOME → close Nora 2 → hold `R` launch → hbmenu. Since v1.3.0 the delivery entry `exploita.lua` enables the Phase 2 switches by default (same combination as the 2.5-round `/eval`), and the press-`A` delivery path was re-verified at 15:26/15:27: press `A` → `READY` → HOME → close Nora 2 → hold `R` launch → hbmenu (on-screen Total not recorded). v1.3.2 (with `S2_GROOM_ROUNDS=1` and the default 512 KiB log limit) press-`A` delivery path was re-verified 2026-12-21 20:42/20:43: press `A` → `READY` → HOME → close Nora 2 → hold `R` launch → hbmenu (on-screen Total not recorded). v1.3.4 (per-wave settle disabled) currently only has `/eval` single-variable two-round verification; the press-`A` delivery path was not re-verified. v1.3.5 (IPC fast path) likewise only has `/eval` single-variable two-round verification (success attempt `AttemptTotal` −20%); the press-`A` delivery path was not re-verified. v1.3.6 (read-side batching) likewise only has `/eval` single-variable one-round verification (Promote −17.8%, `AttemptTotal` −9.4%); the press-`A` delivery path was not re-verified. v1.3.7 (post-wave read batching) likewise only has `/eval` single-variable one-round verification (attempt 1 straight READY, `AttemptTotal` −4.2%); the press-`A` delivery path was not re-verified. v1.3.8 (Stage C read batching) likewise only has `/eval` single-variable one-round verification (attempt 1 blind-search failed → attempt 2 READY, `ro_takeover` −19.1%); the press-`A` delivery path was not re-verified. Note: after `READY`, kaiHEN remains resident; before the next test you must hard power off for 15 seconds (using only HOME-close and reopen can leave the default path stuck at `extent-present` and not promoting).

> v1.1.0 enables `S2_SKIP_PERIOD_PROBE` and `S2_SKIP_ALIAS_REQUAL` in `exploita.lua`'s delivery config block (both have readback verification and fall back to the original path on mismatch), bringing Promote from ~31 s down to ~11 s and Stage C from ~24.5 s down to ~14.5 s. The Stage B race is still probabilistic: when a single attempt does not pass it cleans up automatically and proceeds to the next round in the same process (up to 10 times); one failed attempt adds about 35–39 seconds.

---

## 1. One-time installation

### Step A — microSD card layout

For **kaiHEN 1.0.0** (v1.4.0 target): download [`ouncebrew/kaihen` 1.0.0](https://github.com/ouncebrew/kaihen/releases/tag/1.0.0) (`kaihen_1_0_0.zip`), extract it, and run:

```bash
python3 tools/check_kaihen_sd.py --stage-kaihen /path/to/extracted/kaihen /Volumes/<SD_CARD>
python3 tools/check_kaihen_sd.py /Volumes/<SD_CARD> --strict --kaihen-version 1.0.0
```

(`kaihen_1_0_0.zip` places `bootstrap.bin` at the zip root only — `--stage-kaihen` copies `sdcard/*` to the card and places `bootstrap.bin` at `kaihen/bin/bootstrap.bin`.) For **kaiHEN 20261219.1** (v1.3.8 and earlier), extract `sdcard/` from [`SeanHeuc/kaihen` 20261219.1](https://github.com/SeanHeuc/kaihen/releases/tag/20261219.1) to the microSD root. At minimum you need:

```text
sdmc:/
├── hbmenu.nro
├── kaihen/
│   ├── system.json
│   └── bin/
│       ├── bootstrap.bin
│       ├── ro/main
│       ├── hen/main
│       └── game/main
└── switch/
    └── ounceshell/ounceshell.nro      (optional, for FTP log retrieval, etc.)
```

Check the SD layout:

```bash
python3 tools/check_kaihen_sd.py /Volumes/<SD_CARD> --strict
```

### Step B — Import the archive package (JKSV)

1. First back up the existing *Nora 2 Demo* save with JKSV (using your own save as an example: JKSV export yields a same-format zip).
2. Use JKSV's **save-restore** feature to import [`release/nora2-semi-untethered-v1.4.0.zip`](release/nora2-semi-untethered-v1.4.0.zip) (SHA-256 `880744f1…b9d0d406`, 180,778 bytes; v1.3.8 verified on device with `/eval` single-variable (2026-12-24), press-`A` delivery path not re-verified; previous version was `release/nora2-semi-untethered-v1.3.7.zip`, 179,519 bytes). The package contains 25 files: the game's native save (`save9999.dat`/`saveg.dat`/`system.dat`), JKSV metadata (`.nx_save_meta.bin`), the original `switch-artemis-launcher` base package (`inject.iet`/`inject.lua`/`core.lua`/`http.lua`/`proggy.ttf`), and this port's 16 Lua files (entry points `exploita.lua`/`inject2.lua`, `fsdirect.lua`, and 13 `s2_*` modules).
   > If your JKSV version only recognizes directories rather than zips, extract the zip into the backup directory under the corresponding title's folder, then restore.
3. Launch *Nora 2 Demo*; you should see the black launcher menu:

   ```text
   ==============================================
    switch-artemis-launcher (Nora 2 + kaiHEN)
   ==============================================
    Press a button on the controller to launch:
    A : Run semi-untethered kaiHEN (exploita2.lua)
    B : Slot 2 (exploitb.lua)
    Y : HTTP server (cpypwn :8080)
   ==============================================
   ```

> You can also upload over HTTP (instead of JKSV import): press **`Y`** at the launcher menu to start the HTTP server, then run
> `python3 tools/upload_resume.py <SWITCH_IP> --chunk 65536` at the repo root (see [`docs/INSTALL.md`](docs/INSTALL.md)).

### Step C — Daily use (100% offline / no PC)

1. Open *Nora 2 Demo* and press **`A`** at the launcher menu.
2. The screen starts scrolling logs (the frame runner advances the whole chain frame by frame). Wait about **1 minute** (single-attempt hit ≈ 52 seconds):
   - On success, the screen shows
     ```text
     === READY! Close Nora 2 and hold R while launching a game ===
     ```
   - If a single round's race does not hit, it automatically proceeds to the next round in-process (up to 10 rounds), and the screen shows `======== ATTEMPT n/10 ========`, `TIMING[#n] …`, etc.
3. Press **`HOME`** → **close *Nora 2 Demo***.
4. **Hold `R`** while launching any installed game → enter **hbmenu** (a freshly launched *Nora 2 Demo* itself works the same).
5. If you launch a game **without `R`** at this point, it boots normally.

---

## 2. Failure handling and recovery

- **Follow the on-screen messages.** When the following prompts appear, **do not** close the game from the HOME menu and do not restart with normal software; please **hold the power button for 15 seconds to hard power off**:
  - `STOP: retry unsafe! DO NOT close game; hold Power 15s to power off`
  - `STOP: max attempts (10)! DO NOT close game; hold Power 15s to power off`
  - `STOP: Stage C failed! DO NOT close game; hold Power 15s to power off`
  - `STOP: promoted but Stage C did not complete! DO NOT close game; hold Power 15s to power off`
  - Or the whole console is frozen / screen unresponsive.
- **Only stuck in-process** (the console still pings, but 8080 times out / screen frozen): first press `HOME` to return to the home screen and close the game, then reopen it.
- **Recovery mode**: while launching *Nora 2 Demo*, hold **`-` (Minus)** then press **`Y`** to skip the update script and start the original HTTP server (8080) for re-uploading/diagnostics.
- After an HTTP `/eval` connection reset: reopen the game and press `Y` to continue (`upload_resume.py` supports resumable transfer).

For the full troubleshooting table, see [`docs/INSTALL.md`](docs/INSTALL.md#troubleshooting).

---

## 3. Diagnostic logs

- Every run that reaches `READY` appends its phase timings and logs to **`sdmc:/kaihen/nora2_run.log`** (since v1.3.2, single-file cap 512 KiB, about the last 15–40 runs; when exceeded the old file rotates to `nora2_run.log.1`, keeping only one generation).
- Retrieve logs: in hbmenu launch OunceShell to enable FTP (1337), then `curl -s ftp://<SWITCH_IP>:1337/kaihen/nora2_run.log -o nora2_run.log`, or copy directly from the card.
- In Y mode (HTTP) you can also read `_G.S2_LAST_LOG` via `/eval` (the full log array of the most recent run).

---

## 4. Repository structure

> `port/build/...` paths appearing in the docs and changelogs are test-script paths in the author's local development workspace and are not in this repository.

```text
.
├── README.md
├── LICENSE                         # GNU GPL v2.0 (compatible with upstream ns2jb / seedsow-fs-kaihen)
├── lua/                            # On-console payload sources (save:/ content)
│   ├── inject2.lua                 # Updated launcher: menu, A/B/Y, recovery keys
│   ├── exploita.lua                # Slot A entry: the press-A delivery path (with delivery config block)
│   ├── exploita2.lua / core2.lua   # Alternate entry points (same config block)
│   ├── fsdirect.lua                # Direct FileSystemAccessor save-mount probing
│   ├── s2_prim.lua                 # 64-bit arithmetic, HIPC/CMIF packing, ROP worker frame construction
│   ├── s2_fs.lua                   # signed-cache planning, lower-window planning, candidate grouping
│   ├── s2_fshlp.lua                # fsp-srv / IFileSystem / IStorage high-level wrappers
│   ├── s2_rt.lua                   # Console memory read/write, allocation tracking, thread ROP frame runtime, SD files
│   ├── s2_aim.lua                  # Phase 2 geometry math: aim/dose ladder, shot planning, regime formatting (on by default since v1.3.0)
│   ├── s2_det.lua                  # Phase 2 deterministic wave helpers: pin mini waves, burst pages, readback, shot loop, regime gate (on by default since v1.3.0)
│   ├── s2_race.lua                 # setup, 13-worker wave engine, control waves/alias/cache
│   ├── s2_wave.lua                 # Payload config, wave analysis, campaign loop, alias install
│   ├── s2_scan.lua                 # Single-pass scan of fsp-srv root domain table and retained cache
│   ├── s2_promote.lua              # Neighbor release, address qualification, anchor verification and promotion
│   ├── s2_kaihen.lua               # Stage C: SD manifest, RO replacement, bootstrap NRO, alias retire
│   ├── s2_kh_ro.lua                # Stage C: API workers, donor, gate, RO launch, bootstrap
│   └── s2_main.lua                 # Multi-attempt orchestration, frame runner, sdmc logs (v1.3.2 cap + rotation)
├── tools/
│   ├── upload_resume.py            # HTTP resumable uploader (compile gate + CommitSaveData)
│   ├── verify_nora.sh              # One-click offline gate entry
│   ├── verify_nora_offline.lua     # Offline assertions (ROP frames, packet format, key guards, delivery config)
│   ├── test_combined_leak.lua      # Leak candidate scan regression
│   ├── test_bootstrap_monitor.lua  # Bootstrap state machine regression
│   ├── test_v140_upgrades.lua      # v1.4.0 offline tests (fnv, clean-exit precheck, commit stop, resweep)
│   ├── test_log_rotation.lua       # SD log limit/rotation assertions unit test (20 items)
│   ├── test_fast_read.lua          # Read-side batching (v1.3.6) offline equivalence test (6 items)
│   ├── test_wave_read_batch.lua    # Post-wave read batching (v1.3.7) offline equivalence test (3 segments)
│   ├── test_kh_read_fast.lua       # Stage C read batching (v1.3.8) offline equivalence test (4 segments)
│   ├── test_s2_aim.lua             # s2_aim offline unit tests (175 items)
│   ├── test_s2_det.lua             # s2_det offline unit tests (275 items)
│   ├── test_boot_watch.py          # Tester self-tests (29 items)
│   ├── boot_watch.py               # PC-side /eval tester (Y mode)
│   ├── check_ro_takeover.py        # LoadNRO order offline guard
│   ├── check_kaihen_sd.py          # SD card kaiHEN layout check
│   ├── test_upload_checks.py       # Uploader self-tests
│   └── log_test.py                 # Real-device test log appendix tool
├── release/
│   ├── nora2-semi-untethered-v1.3.8.zip   # Current version (verified on device with /eval single-variable one round): directly JKSV-importable archive package (25 files, 180,778 bytes)
│   ├── nora2-semi-untethered-v1.3.7.zip   # Previous version (verified on device with /eval single-variable one round; kept)
│   ├── nora2-semi-untethered-v1.3.6.zip   # Earlier version (verified on device with /eval single-variable one round; kept)
│   ├── nora2-semi-untethered-v1.3.5.zip   # Earlier version (verified on device with /eval single-variable two rounds; kept)
│   ├── nora2-semi-untethered-v1.3.4.zip   # Earlier version (verified on device with /eval single-variable two rounds; kept)
│   ├── nora2-semi-untethered-v1.3.3.zip   # Earlier version (verified on device with /eval; kept)
│   ├── nora2-semi-untethered-v1.3.2.zip   # Earlier version (most recent full re-verification of the press-`A` delivery path; kept)
│   ├── nora2-semi-untethered-v1.3.1.zip   # Earlier version (kept)
│   ├── nora2-semi-untethered-v1.3.0.zip   # Earlier version (kept)
│   ├── nora2-semi-untethered-v1.2.0.zip   # Earlier version (kept)
│   ├── nora2-semi-untethered-v1.1.0.zip   # Earlier version (kept)
│   └── nora2-semi-untethered-v1.0.0.zip   # Earlier version (kept)
└── docs/
    ├── INSTALL.md                  # Installation, uploading, recovery, troubleshooting
    ├── ARCHITECTURE.md             # Technical details: all chain stages, data structures and porting points
    ├── OFFSETS.md                  # Nora 2 offset tables (SDK / main / ROP gadgets / structures)
    ├── TESTING.md                  # Offline gates, real-device cases and acceptance recording method
    ├── CHANGELOG.md                # Development history (18-round real-device iteration summary)
    └── CREDITS.md                  # Upstream projects, licenses and acknowledgements
```

---

## 5. Offline validation (no console needed)

```bash
# All Lua / Python offline gates (Lua 5.1 + Python 3)
./tools/verify_nora.sh

# Uploader and local upload manifest
python3 tools/upload_resume.py --check
python3 tools/test_upload_checks.py

# Stage C RO takeover order guard
python3 tools/check_ro_takeover.py

# Python syntax
python3 -m py_compile tools/*.py

# SD card check (after inserting the card into the computer)
python3 tools/check_kaihen_sd.py /Volumes/<SD_CARD> --strict
```

`verify_nora.sh` runs in sequence `verify_nora_offline.lua` (syntax, CMIF packet format, ROP worker frame slots, key guards, entry delivery config), `test_combined_leak.lua`, `test_bootstrap_monitor.lua`, and `test_boot_watch.py` (29 items).

---

## 6. Technical overview

From pressing `A` to `READY` the whole chain divides into four stages (detailed theory, data structures and porting details in [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md)):

| Stage | Content | Key modules |
| --- | --- | --- |
| Entry | `inject.iet` → `inject2.lua` (A/B/Y menu) → press A → `exploita.lua` → `core.lua` (original n2h primitives, `_G.n2h`) → `require("s2_main")` auto-starts the frame runner | `inject2.lua` / `exploita.lua` / `s2_main.lua` |
| **Stage A** | setup: open `fsp-srv` sessions (root + pin dual sessions), find a borrowed domain session through the save mount object chain via `fsdirect`, allocate and track memory, build 13 workers' ROP frames and gating | `s2_rt` / `s2_race` / `fsdirect` |
| **Stage B** | 13-worker race waves → canary campaign (positive/abort control-wave flips) → alias 7-step install (5-bucket rotation) → neighbor release and leak candidate discovery → metadata anchor verification → **promote `fsp-srv` to PID=1 and retain the endpoint** | `s2_race` / `s2_wave` / `s2_promote` / `s2_scan` |
| **Stage C** | SD manifest verification → notifier clone and handle export (KThread handles of 7 real FS API workers, `ThreadType+0x1B0`) → `pm:shell`/`pm:dmnt` → Loader root clone → donor staging (`save:/main`, `save:/main.npdm`) → gate exchange (Park/Mount/Exchange/Restore) → **RO takeover** (terminate old RO process and start replacement) → `LoadNRO` boots `bootstrap.bin` → bootstrap 432-byte argument assembly → HEN record `op=10 result=0x0` → retire → **`=== READY! ===`** | `s2_kaihen` / `s2_kh_ro` |
| **Stage D** | after `READY`, hold `R` and launch a game: kaiHEN calls `svcCancelSynchronization` on the 7 FS workers at `ParkGate` → title switches to the 01 path → `publishHomebrewProgram` → LayeredFS rtld loads nx-hbloader → **hbmenu** | kaiHEN (SD card) |

**Key changes relative to the *Seedsow Lullaby* upstream port**

- **All offsets re-calibrated**: the SDK / main keys of `s2_prim.OFFSETS` are replaced wholesale with Nora 2 values; three ROP gadgets `G_LOAD_X8_CALL5` / `G_BRANCH_X2` / `G_BLR_X8_KEEP_X0` are added; `VCALL8_RESTORE` changed to `0x001334` (see [`docs/OFFSETS.md`](docs/OFFSETS.md)).
- **Calling-convention differences**: the return value of `svc #0x06` (QueryMemory) is parsed per the Nora 2 stub (writes only 32 bits); `svc #0x21/#0x22` (SendSyncRequest) argument order `(buf, size, handle)`; `svc #0x26` is actually `svcBreak`, and the Nora 2 SDK has no GetProcessId stub (goes through `pm:shell` cmd 12 / `pm:dmnt` cmd 2 instead).
- **No native threads in-game**: `pthread_create` is not directly usable; all 13 workers and all concurrency run in-console through `s2_rt.create_thread_with_frame`'s ROP frames + `longjmp` frame switching.
- **No CMIF session for save**: Nora 2's save mount has no clonable CMIF handle (`OpenSaveDataFileSystem` is refused), so `fsdirect.lua` directly reads the save mount object chain (`FileSystemServiceObjectAdapter` → `CmifProxy<IFileSystem>` → session manager → borrow a domain session).
- **Stage C layout from real-device measured values**: the fsp-srv thread ring is at `layout.sdk+0x830` (25 nodes → grouped by entry into 7 API workers), `holderVptr = rootVptr - 0x7D78`, the 7×0x110 waiter layout at `manager+0x410`, etc. (see [`docs/OFFSETS.md`](docs/OFFSETS.md) and `docs/ARCHITECTURE.md`).
- **FS worker handle offsets**: in fsp-srv (firmware SDK layout) `ThreadType+0x1B0` is the kernel handle and `+0x1B8` is the thread id (opposite of the game's own SDK layout); you must pass **real FS worker handles** to bootstrap, otherwise HEN canceling fake workers at the R-launch ParkGate stage freezes the whole console.
- **bootstrap wake protocol**: for `op∈{2,4}` the host (frame runner) drives the wake with a notifier event by marker, `S2_KH_WAKE_HOLD_MS=1`; `pthreadCreate`/`pthreadJoin` fill in real SDK entries, `pthreadTryWait=0` (not called by the 20261219.1 bootstrap).

---

## 7. Acknowledgements, sources and licenses

This project builds on the work of the Switch 2 homebrew community; nearly all of the underlying ideas come from the following upstream projects (full list and license statements in [`docs/CREDITS.md`](docs/CREDITS.md)):

- **`ns2jb`** — **pepsipu**, **kurumuz** (`fsp-srv` vulnerability, race primitives, signed-cache arithmetic; GPL-2.0)
- **`kaiHEN` & `libounce`** — **kurumuz** / `ouncebrew` (`ro_takeover`, `bootstrap.bin`, `hen`/`game` payloads, OUN0 toolchain)
- **`seedsow-semi-untethered`** — **rushinz** (the standalone Lua 5.1 port of *Seedsow Lullaby*; source of this project's port; GPL-2.0)
- **`CivSwitch`** — **Gezine**; **`CivSwitchFS`** — **Slapah**, **ItsNerisma** (MIT); **`CivSwitchFS-kaiHEN`** — **s8n** (**aveao**), **Netfreak25** (MIT)
- **`switch-artemis-launcher`** — **alula** (Artemis Engine Lua 5.1 ROP bootstrapping and the `http.lua` server)
- **`seedsow-fs-kaihen`** — **Malev0**, **manupear**, **McGlowSticks**, **TheCrazy8**
- **kaiHEN 20261219.1 build** — **SeanHeuc** fork (with upstream `fbe992f` and other fixes)

**LLM disclosure**: this port (Nora 2 offset re-calibration, Stage C adaptation, debug tooling and documentation) used LLM assistance during development; all offsets, IPC/ROP buffers and the final chain were verified on real Switch 2 hardware.

**Third-party files in the release package**: `release/*.zip` are JKSV archive packages; they carry the game's native save (`save9999.dat` / `saveg.dat` / `system.dat` / `.nx_save_meta.bin`), the original Artemis launcher base package (`inject.iet` / `inject.lua` / `core.lua` / `http.lua`) and the ProggyCleanTT font (`proggy.ttf`, Tristan Grimmer, MIT) as-is — rights belong to their respective authors / right holders, this project claims no rights over them; see [`docs/CREDITS.md`](docs/CREDITS.md). This project does not include the game itself or kaiHEN binaries.

Released under **GPL v2.0** (see [`LICENSE`](LICENSE), compatible with upstream `ns2jb`, `seedsow-fs-kaihen`, and `seedsow-semi-untethered`).
