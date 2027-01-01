# Installation and Usage (INSTALL)

## 0. Requirements

| Item | Requirement |
| --- | --- |
| Console | Nintendo Switch 2 (Ounce) with *Nora 2 Demo* (`010012900d38a000`) installed |
| microSD card | Contains the `sdcard/` contents of **kaiHEN 20261219.1** ([`SeanHeuc/kaihen` release 20261219.1](https://github.com/SeanHeuc/kaihen/releases/tag/20261219.1)) + `hbmenu.nro` |
| Save data | Import [`release/nora2-semi-untethered-v1.4.0.zip`](../release/nora2-semi-untethered-v1.4.0.zip) with JKSV (or upload via HTTP, see §2; v1.3.8 was verified on device with a single-variable `/eval` round, 2026-12-24); previous version is `release/nora2-semi-untethered-v1.3.7.zip` |
| PC | Optional, only for the first installation / updates / fetching logs; daily use **does not need** a PC |

> Verified combination: Switch 2 (Ounce) console + *Nora 2 Demo* `010012900d38a000` + kaiHEN 20261219.1 + `v1.3.8` save package (2026-12-24 on-device `/eval` single-variable round; uploaded `s2_kaihen.lua` 53,077 B + `s2_kh_ro.lua` 108,453 B (v1.3.7's `s2_det.lua` 51,092 B + `s2_race.lua` 54,785 B + `s2_wave.lua` 65,543 B + v1.3.6's `s2_rt.lua` 48,740 B + `s2_promote.lua` 46,961 B + `s2_scan.lua` 39,064 B were already on the device), `exploita.lua` not uploaded: clean boot `level=0x4000` → attempt 1 `DISCOVERY FAIL` (blind search) → attempt 2 READY in one pass, `Total=34480ms`, `TIMING[#2] AttemptTotal=14556ms` (`Prep=739 Race=7287 Promote=6411`); `ro_takeover` 10920 → 8839 ms (−19.1%; same-day control round 11244 ms); the most recent re-verification of the press-`A` delivery path is v1.3.2, 2026-12-21 20:42/20:43).
> `v1.3.8`: `release/nora2-semi-untethered-v1.4.0.zip` (SHA-256 `880744f1…b9d0d406`, 180,778 bytes) — v1.3.7 + Stage C read batching `_G.S2_KH_READ_FAST = true` (`s2_kaihen.lua` extracts `_endpoint_layer`: pointer-changing `read_fs` 3 → 2 IPCs, pointer write + one `ipc_storage_read(dataEntryOffset, head_len + len)` merged read of descriptor and data with the same assertions, `arm_endpoint` 7 → 6 IPCs; `s2_kh_ro.lua` gate state read merges selections + session row window into one read when the geometry allows, request header read once as 0x100 and reused as the request body on the success path; `g.step` 29 → 17 IPCs per step; read path only, writes/assertions/default path unchanged); offline gates all pass, on-device `/eval` single-variable round verified (attempt 1 blind search → attempt 2 READY); press-`A` delivery path not re-verified.
> `v1.3.7`: `release/nora2-semi-untethered-v1.3.7.zip` (SHA-256 `8a6d0c18…0a1e28e3c`, 179,519 bytes) — v1.3.6 + post-wave read batching `_G.S2_WAVE_READ_BATCH = true` (`s2_race.new_logical_reader` caches the `(nativeCalls + 2) × 8` result block with one `rt.rd` per worker + post-join queries in `analyze_wave`/`analyze_pin_wave` go through the cache + `roleDoneFlags` single `rt.rd`; in-wave polling of `execute_wave` unchanged; read path only, result semantics unchanged); offline gates all pass, on-device `/eval` single-variable round verified (attempt 1 straight to READY); press-`A` delivery path not re-verified.
> `v1.3.6`: `release/nora2-semi-untethered-v1.3.6.zip` (SHA-256 `96a06658…2d65bc00e`, 178,479 bytes) — v1.3.5 + read-side batching `_G.S2_FAST_READ = true` (`rt.str_all_equal` string poisoning check + `read_fs_address_bytes` single rd + `scan_diff` 0x40000 bulk read + `inspect_fsp_identity_targets` pure `string.find`/inline u64 pre-filter + `domain_entries` 0x4000 whole-table read; read path only, candidate set/log lines unchanged); offline gates all pass, on-device `/eval` single-variable round verified; press-`A` delivery path not re-verified.
> `v1.3.5`: `release/nora2-semi-untethered-v1.3.5.zip` (SHA-256 `6f67a489…dde9aa7`, 176,533 bytes) — v1.3.4 + IPC fast path `_G.S2_IPC_FAST = true` (`rt.wr` caches `N.str_addr(s)` + `fs.send_packet` zero-pads and does one `rt.wr`, IPC bytes unchanged); offline gates all pass, on-device `/eval` single-variable two rounds verified; press-`A` delivery path not re-verified.
> `v1.3.4`: `release/nora2-semi-untethered-v1.3.4.zip` (SHA-256 `59f4bc5e…65da919`, 177,122 bytes) — v1.3.3 + `exploita.lua` adds `_G.S2_FIRST_WAVE_SETTLE_MS = 0` (disables the 500 ms `rt.wait_ms` at the start of each wave in `s2_race.execute_wave`; `s2_race.lua` default is still 500 ms); offline gates all pass, on-device `/eval` single-variable two rounds verified; press-`A` delivery path not re-verified.
> `v1.3.3`: `release/nora2-semi-untethered-v1.3.3.zip` (SHA-256 `3ad9dcc6…07b0afa`, 176,900 bytes) — v1.3.2 + 5 speedups + `hen_settle` probe P2 fix; offline gates all pass, on-device `/eval` single round verified (5 attempts → READY, `Total=117695ms`; same-basis single attempt ≈ 39.0 s, v1.3.2 42.5 s).
> Not verified: other kaiHEN versions, the retail game (if any), and other firmware versions.

---

## 1. microSD Card Layout

**v1.4.0 targets official kaiHEN 1.0.0 (`ouncebrew/kaihen` tag `1.0.0`).**

1. Download `kaihen_1_0_0.zip` from [the official release](https://github.com/ouncebrew/kaihen/releases/tag/1.0.0) and extract it.
2. **Important packaging quirk**: `bootstrap.bin` (35,016 bytes, SHA-256 `0b86a69235838b7b0372ab51e4e2260cac9d2147a777d76fd07141aae2c64911`) is at the ZIP root only, NOT inside `sdcard/`. Copy its `sdcard/` contents to the SD root AND place `bootstrap.bin` at `/kaihen/bin/bootstrap.bin`. The easiest way from a Mac/PC with the SD card mounted is:

   ```bash
   python3 tools/check_kaihen_sd.py --stage-kaihen /path/to/extracted/kaihen /Volumes/<SD_CARD>
   python3 tools/check_kaihen_sd.py /Volumes/<SD_CARD> --strict --kaihen-version 1.0.0
   ```

3. Ensure all 1.0.0 files are replaced consistently (`ro/main`, `hen/main`, `game/main`, `attach/subsdk`, `creport/rtld`, `kaihen/lib/*`, `system.json`) — do not mix 1.0.0 `bootstrap.bin` with 20261219.1 `hen/main` (plugin-start protocol differs). `--kaihen-version 1.0.0` checks the exact SHA-256 of the core binaries and `system.json` version.
4. **First R-launch after upgrading**: if `/kaihen/bin/game/main.npdm` (saved game policy) is not yet present, kaiHEN's `GameArm` intentionally runs the first R-held launch **stock** to capture the game's policy; after that game exits normally, the next R-held launch opens hbmenu (`ns2jb` README: "first launch captures the game's policy ... second launch you will get hbmenu").

Legacy reference layout (kaiHEN 20261219.1, used by v1.3.8 and earlier):

Extract the `sdcard/` contents of the kaiHEN 20261219.1 release to the microSD root. The SD manifest checked at Stage C runtime (`M.SD_MANIFEST` in `s2_kaihen.lua`):

| File | Required | Description |
| --- | --- | --- |
| `/kaihen/bin/bootstrap.bin` | Yes | kaiHEN bootstrap (20261219.1: 33,856 bytes, header `0c0e89d2ff632ccb024781d201008052`) |
| `/kaihen/bin/ro/main` | Yes | RO module (used to replace the RO service) |
| `/kaihen/bin/hen/main` | Yes | HEN module (started by `pm:shell`, `@Sdcard:/kaihen/bin/hen/exefs.nsp`) |
| `/kaihen/bin/game/main` | Yes | Game-side module |
| `/hbmenu.nro` | No | Menu entered by holding R at launch after `READY` |
| `/switch/ounceshell/ounceshell.nro` | No | FTP log retrieval, etc. |
| `/kaihen/lib/libounce.so.1` | No | kaiHEN shared library |
| `/kaihen/system.json` | No | kaiHEN system configuration |

```text
sdmc:/
├── hbmenu.nro
├── kaihen/
│   ├── system.json
│   ├── bin/
│   │   ├── bootstrap.bin
│   │   ├── ro/main
│   │   ├── hen/main
│   │   └── game/main
│   └── lib/
│       └── libounce.so.1
└── switch/
    └── ounceshell/ounceshell.nro
```

After inserting the card into a computer, verify offline:

```bash
python3 tools/check_kaihen_sd.py /Volumes/<SD_CARD>
python3 tools/check_kaihen_sd.py /Volumes/<SD_CARD> --strict   # also require all optional files
```

**Note**: the verified SD card does **not** contain `/kaihen/config/kaihen.ini`, `/kaihen/bin/game/main.npdm`, or `/kaihen/bin/game/exefs.nsp`. LayeredFS is enabled by default (`phase=10 Ready`). This port never modifies any kaiHEN file on the SD card.

---

## 2. Importing the Save Package

### 2.1 Recommended: JKSV import

1. Back up the existing *Nora 2 Demo* save with JKSV first (always do this).
2. Use JKSV's **save restore** function to import `release/nora2-semi-untethered-v1.4.0.zip` (SHA-256 `880744f1…b9d0d406`, 180,778 bytes; verified on device with a single-variable `/eval` round (2026-12-24); the most recent re-verification of the press-`A` delivery path is `release/nora2-semi-untethered-v1.3.2.zip`, SHA-256 `29ba5d30…7860657a`, 175,330 bytes).
   - The zip is in JKSV export format (flat directory + `.nx_save_meta.bin` metadata).
   - If your JKSV version only reads from the backup directory instead of selecting a zip directly, unzip it into the folder of the corresponding title in the JKSV backup directory, then restore.
3. Launch *Nora 2 Demo*; the black-background `A / B / Y` launch menu appearing means success.

**25 files inside the save package**

| Category | Files | Description |
| --- | --- | --- |
| Stock game save | `save9999.dat`, `saveg.dat`, `system.dat` | The game's original save slots (do not delete) |
| JKSV metadata | `.nx_save_meta.bin` | JKSV export metadata |
| Stock base package (alula `switch-artemis-launcher`) | `inject.iet`, `inject.lua`, `core.lua`, `http.lua`, `proggy.ttf` | Boot entry, stock launcher (recovery-mode fallback), n2h primitives (`_G.n2h`), HTTP server, console font |
| This port's entry | `inject2.lua`, `exploita.lua` | Updated menu (with the "Nora 2" title), press-A delivery entry (with delivery config block) |
| This port's payload | `s2_prim.lua`, `s2_fs.lua`, `s2_fshlp.lua`, `s2_rt.lua`, `s2_aim.lua`, `s2_det.lua`, `s2_race.lua`, `s2_wave.lua`, `s2_scan.lua`, `s2_promote.lua`, `s2_kaihen.lua`, `s2_kh_ro.lua`, `s2_main.lua` | The 13 modules of the whole chain (`s2_aim` / `s2_det` are Phase 2 modules, on by default since v1.3.0; `s2_race.lua` does `require("s2_det")` at load time, so it must ship in the package) |
| Runtime dependency | `fsdirect.lua` | Used by `s2_race.lua` / `s2_kaihen.lua` via `require("fsdirect")`; **must be kept** |

> The repository `lua/` also contains `exploita2.lua` and `core2.lua` (alternate entry points equivalent to `exploita.lua`, with the same delivery config block). They are **not** in the save package; pressing A actually runs `exploita.lua` (`inject2.lua` looks for `exploita2.lua` first, and falls back to `exploita.lua` if absent). The Phase 2 deterministic wave engine modules `s2_aim.lua` / `s2_det.lua` have shipped in the save package since v1.2.0; since v1.3.0 the delivery config block of `exploita.lua` enables `S2_DET_WAVE` / `S2_SHOT_LOOP` / `S2_SHOT_RUNG=1` / `S2_REGIME_GATE` by default; since v1.3.1 it also sets `S2_GROOM_ROUNDS=1` (discovery blind search runs only the two snapshots `initial-release` + `combined-0`; `s2_promote.lua` default is 3).

### 2.2 Alternative: HTTP upload (for updates / development)

1. Launch *Nora 2 Demo* and press **`Y`** in the launch menu → the stock HTTP server appears (port 8080; the console IP is in the console's network settings).
2. From the repository root, run the uploader (recommended `--chunk 65536`: one PUT per whole file; PUT truncates and rewrites, so retries are idempotent):

   ```bash
   python3 tools/upload_resume.py <SWITCH_IP> --chunk 65536
   ```

   The default manifest is 14 files (13 `s2_*` modules + `exploita.lua`, with `exploita.lua` last to avoid a half-installed state). To also refresh `inject2.lua` / `fsdirect.lua`:

   ```bash
   python3 tools/upload_resume.py <SWITCH_IP> --chunk 65536 \
       --files s2_prim.lua s2_fs.lua s2_fshlp.lua s2_rt.lua s2_aim.lua s2_det.lua \
               s2_race.lua s2_wave.lua s2_scan.lua s2_promote.lua s2_kaihen.lua \
               s2_kh_ro.lua s2_main.lua fsdirect.lua inject2.lua exploita.lua
   ```

   The uploader first writes the file to `tmp_<name>.lua`, runs a `loadstring` compile gate on the console, and after it passes uses `os.rename` to replace the live file; finally it calls `nn::fs::CommitSaveData("save")`, and only `COMMIT rc=0x0` counts as a successful persist.
3. After uploading, press HOME to close the game, reopen it, and press `A` to run.

> The upload window is limited: if it times out or disconnects midway, reopen the game, press `Y`, and rerun the same command; `tools/.upload_state.json` records progress (resumable upload). `--reset` clears the progress and starts over.

---

## 3. Daily Usage Flow

1. Open *Nora 2 Demo* → the launch menu shows `switch-artemis-launcher (Nora 2 + kaiHEN)`.
2. Press **`A`** → the frame runner advances the whole chain frame by frame (the screen keeps refreshing the log).
   - At the start of each attempt: `======== ATTEMPT n/10 ========`;
   - Stage B success: `STAGE B COMPLETE: fsp-srv promoted to PID=1 & endpoint retained!`;
   - Stage C in progress: `KH: …` lines; after HEN starts: `=== HEN IS RUNNING === waiting …s before retiring cache alias...`;
   - Finally: `=== READY! Close Nora 2 and hold R while launching a game ===`.
3. Once READY appears on screen: press `HOME` → close *Nora 2 Demo*.
4. **Hold `R`** while launching any installed game → **hbmenu**.
5. Afterwards, launching a game without holding `R` starts the game normally.

**Time reference**: the PC-driven full chain measured `Total≈97–98 s` (one attempt: `Prep≈1.0 s`, `Race≈39.6 s`, `Promote≈32.6 s`, `ro_takeover≈24.5 s`). On the press-A path, Stage B in attempt 1 takes about `55 s`. The Stage B race is probabilistic, so a single round may fail (`CAMPAIGN: canary did not flip`, `ALIAS FAIL`, `DISCOVERY FAIL`, `PROMOTE FAIL`, etc.) and automatically proceeds to the next attempt (up to 10 rounds, rotating the alias bucket start each round).

---

## 4. Failure Handling and Recovery

> [!CAUTION]
> **When any of the following appears, do NOT close the game from HOME and do NOT do a normal restart** — **hold the power button for 15 seconds for a hard power-off**:
> - `STOP: retry unsafe! DO NOT close game; hold Power 15s to power off`
> - `STOP: max attempts (10)! DO NOT close game; hold Power 15s to power off`
> - `STOP: Stage C failed! DO NOT close game; hold Power 15s to power off`
> - `STOP: promoted but Stage C did not complete! DO NOT close game; hold Power 15s to power off`
> - `STOP: cleanup failed! …` / `STOP: state unverified! …`
> - The whole console freezes (screen unresponsive, buttons do nothing).

- **In-process hang only** (the console still answers ping, but 8080 times out or the screen is stuck on the process screen): press `HOME` to return to the home screen and close the game — this is an in-process hang of *Nora 2*, not a whole-console deadlock.
- **HTTP connection reset**: reopen the game and press `Y` to continue.
- **Recovery mode (re-upload / diagnostics)**: while launching *Nora 2 Demo*, hold **`-` (Minus)** and then press **`Y`** to skip the update script `inject2.lua` and go through the stock `inject.lua` → stock HTTP server on 8080.
- The stock protected files are never modified: `save:/core.lua`, `save:/inject.iet`, `save:/inject.lua`, `save:/http.lua`, `save:/proggy.ttf`, `save:/save9999.dat`, `save:/saveg.dat`, `save:/system.dat`.

### Troubleshooting

| Symptom | Most likely cause | Action |
| --- | --- | --- |
| `KAIHEN ERROR: … Stage C remains fail-closed …` after pressing A | The entry lacks the delivery config block (`S2_KH_ALLOW_CHAIN=true` etc.) | Make sure you uploaded this repository's `lua/exploita.lua` (full list in §2.2) |
| `STOP: max attempts (10)` | All 10 Stage B race rounds failed | Follow the on-screen prompt: hold power 15 s for a hard power-off, then retry after reboot |
| `STOP: retry unsafe` / `cleanup failed` / `state unverified` | Cleanup after a failure could not be verified safe | Hold power 15 s for a hard power-off; do not close via HOME |
| `STOP: Stage C failed` / `promoted but Stage C did not complete` | Stage C failed after fsp-srv was promoted (PID=1) | Hold power 15 s for a hard power-off |
| `CAMPAIGN: canary did not flip` / `ALIAS FAIL` / `DISCOVERY FAIL` / `PROMOTE FAIL` | Single-round race/heap layout miss (probabilistic) | Wait for the automatic next attempt; if it fails repeatedly, hard power-off and reboot |
| The screen is stuck on a `KH: …` step | In-process hang | Close the game via HOME, reopen, and press A again |
| Stage C reports `KH: SD manifest …` missing files | The SD card lacks kaiHEN 20261219.1 files | Check with `tools/check_kaihen_sd.py` and fill in per §1 |
| Compile gate fails after upload: `SYNTAX_ERR …` | Transfer was truncated / appended twice | Re-upload the whole file in one PUT with `--chunk 65536` (`--force` forces a re-upload) |
| Black-screen freeze when launching with R held after `READY` | kaiHEN version too old / FS worker handles not bound | Make sure the SD card has kaiHEN **20261219.1** and that `s2_rt.lua`/`s2_kaihen.lua` are the current versions |
| `/eval` does not respond for a long time in Y mode | The Artemis screen not refreshing during a synchronous `/eval` is normal | Wait for the return; do not run a concurrent `/eval` while the chain is running |

---

## 5. Diagnostic Logs

- **`sdmc:/kaihen/nora2_run.log`**: every run that reaches `READY` appends a timestamped log block at the end (each attempt's `TIMING`, `SUMMARY`, `KH:` lines, etc.).
  - Since v1.3.2 a single file is capped at 512 KiB (about the last 15–40 runs): when the next append would exceed the cap, the current file is renamed to `nora2_run.log.1` (one generation only) and a new file is written from offset 0; `_G.S2_LOG_MAX_BYTES` overrides the cap (`<= 0` or `false` disables rotation).
  - FTP retrieval: hbmenu → OunceShell → start FTP (1337) → `curl -s ftp://<SWITCH_IP>:1337/kaihen/nora2_run.log -o nora2_run.log`
  - Or copy `/kaihen/nora2_run.log` (and the previous generation `/kaihen/nora2_run.log.1`) directly from the SD card.
- **Y mode (HTTP)**: `/eval` can read `_G.S2_LAST_LOG` (the full log line array of the most recent run); the `--trace` mode of `tools/boot_watch.py` can stream log lines back to the PC over the `/eval` connection (`-trace.txt` files under `tools/raw_logs/`).

---

## 6. Development / Test Tools (Optional)

```bash
# PC-side stage tests (start HTTP with Y first; restart the game as prompted after each case)
python3 tools/boot_watch.py <SWITCH_IP> --case stage_c_full --boots 1
python3 tools/boot_watch.py <SWITCH_IP> --case stage_c_preflight --boots 1
python3 tools/boot_watch.py <SWITCH_IP> --case stage_b --boots 1

# Append one on-device test record to tools/test_log.md
python3 tools/log_test.py --state "fresh boot, N2_SETUP=nil" --variable "…" \
    --stage "…" --result "…" --last-line "…" --restart no
```

`boot_watch.py` loads `s2_prim` on the console over HTTP `/eval` and runs the specified stage (the `stage_c_full` template sets the same delivery config block as `exploita.lua`). For test discipline, the single-variable principle and acceptance criteria, see [`docs/TESTING.md`](TESTING.md).

---

## 7. Uninstall / Restore

Just restore the save backup you made before importing this package with JKSV (or restore the stock `nora2_save.zip` base package). The kaiHEN files on the SD card are unrelated to this port and can be kept or deleted.
