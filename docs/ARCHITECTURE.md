# 技术细节（ARCHITECTURE）

本文档描述 `nora2-semi-untethered` 的完整工作原理：运行环境、入口链、Stage A/B/C/D 各阶段、关键数据结构与相对上游 *Seedsow Lullaby* 版本的移植要点。

> 偏移的逐条证据（符号名、反汇编）见 [`OFFSETS.md`](OFFSETS.md)；测试与验收方法见 [`TESTING.md`](TESTING.md)。

---

## 1. 运行环境与约束

| 项目 | 说明 |
| --- | --- |
| 主机 | Nintendo Switch 2（Ounce），Horizon OS |
| 目标标题 | *Nora 2 Demo* `010012900d38a000`（Artemis Engine 游戏） |
| 脚本 VM | Artemis Engine 内置的 Lua 5.1（luabind），与游戏逻辑同进程、同主线程 |
| 入口机制 | 存档里的 `inject.iet` 被引擎在启动时执行（`[lua] include_lua(engine) … [/lua]`） |
| 底包原语 | 原版 `core.lua`（alula / nere2hax 的 n2h）初始化 `_G.n2h`：ROP `call_deep`、JOP emitter (`new_emitter`)、`str_addr`、偏移表等 |
| 地址口径 | 所有偏移都是“文件偏移 == 运行时偏移”（image base 0）；`sdk_base` / `main_base` 由 `core.lua` 泄漏 |

### 1.1 执行模型

- **同步执行**：`/eval`（Y 模式的 HTTP 服务器）和帧运行器的每一步都在引擎主线程同步执行。
- **屏幕刷新时机**：Artemis 只在 Lua 返回引擎后刷新画面。因此：
  - 同步 `/eval` 长时间运行时屏幕不会刷新（线上实测：20 行相隔 1 秒的日志在 `/eval` 返回时一起出现）。调试长链用 `boot_watch.py --trace`：通过 `/eval` 的 TCP 连接把每行日志以 `@T <line>\n` 实时流回 PC。
  - 交付路径用**帧运行器**：每帧只推进一个子阶段（`e:setEventHandler{ onEnterFrame = "s2_step_frame" }`），阶段间日志立即刷屏。
- **`io.open` 约束**：`save:/` 的 `io.open` 可用；**`sdmc:/` 的 `io.open` 会直接让游戏进程崩溃**。SD 卡读写只能走 `SdCardFileSystem` 的 IPC 读（`s2_rt.sd_read_file`）或经 `pm` / FS 已打开的 `IFile` 写（`s2_main.append_sd_log`）。
- **存档配额**：Nora 2 Demo 的 `save:/` 可用空间约 31.42 MiB。链需要 `DIRTY_FILE_SIZE (7 MiB) + 0x400000 + 0x10000` 余量（见 §4.3）。
- **入口并发禁令**：同一进程不允许同时触发帧运行器与同步 `M.run()`（`M._frameRunnerActive` 守卫；`S2_AUTORUN_MAIN` 必须显式为 `true` 才自动启动）。

---

## 2. 入口链（按 `A` 到底发生了什么）

```text
游戏启动
  └─ inject.iet: include_lua(engine)
       ├─ 按住 MINUS  → 恢复模式：e:include("save:/inject.lua") → 原版启动器 → HTTP 8080
       └─ 否则若 save:/inject2.lua 存在 → e:include("save:/inject2.lua")
            └─ 控制台层初始化（lyc 黑底 1280x720、proggy.ttf、chgmsg 文本层）
            └─ 打印菜单：
                 switch-artemis-launcher (Nora 2 + kaiHEN)
                 A : Run semi-untethered kaiHEN (exploita2.lua)
                 B : Slot 2 (exploitb.lua)
                 Y : HTTP server (cpypwn :8080)
            ├─ 按 A → launch("exploita"):
            │     e:include(save:/core.lua)        -- 初始化 _G.n2h
            │     e:include(save:/exploita2.lua)   -- 若存在（本包未用）
            │     否则 e:include(save:/exploita.lua)
            │       └─ 设置 package.path + delivery 配置块 + _G.S2_AUTORUN_MAIN = true
            │       └─ pcall(require, "s2_main")
            │            └─ 尾部：S2_AUTORUN_MAIN == true and _G.n2h
            │                 → 消费 flag → start_frame_runner()（有 e:setEventHandler 时）
            │                   → 注册 onEnterFrame = "s2_step_frame"，逐帧跑整条链
            ├─ 按 Y → launch("http"): core.lua + http.lua → 原版 HTTP 服务器 :8080（/eval、/save、/delete、/status）
            └─ 按 B → launch("exploitb"): 需要 save:/exploitb.lua（本包不提供）
```

### 2.1 `inject2.lua`（更新版启动器）

- 创建全屏黑底 `lyc id="0"` 与控制台字体层（`fontinit` + `chgmsg id="debug_mw" stack="0"`），菜单文本通过 `print` 输出。
- `launch(mode)`：优先 `save:/<mode>2.lua`（如 `exploita2.lua`、`http2.lua`），否则 `save:/<mode>.lua`；`e:include("save:/core.lua")` 后再 `e:include(payload)`。
- 恢复键：`inject.iet` 层在检测到 MINUS 时跳过 `inject2.lua`。
- 本移植只把菜单标题行改为 `(Nora 2 + kaiHEN)`，逻辑与上游 `seedsow-semi-untethered` 的 `inject2.lua` 相同。

### 2.2 `exploita.lua`（Slot A 交付入口）

```lua
_G.S2_HOLE_READ_SIZE   = 0xC0000   -- 与 boot_watch 的 stage_c_full 模板一致
_G.S2_USE_PIN_SESSION  = true
_G.S2_VERIFY_THREAD_UNMAP = true
_G.S2_SKIP_ALIAS_HEALTH   = true
_G.S2_QUIET_THREAD_LOG    = true
_G.S2_KH_ALLOW_CHAIN   = true      -- Stage C 的 fail-closed 门
_G.S2_KH_WAKE_HOLD_MS  = 1
_G.S2_ALIAS_BUCKET_START = 1
_G.S2_EW_DIAG          = true
_G.S2_CURRENT_STAGE    = "full"

_G.S2_AUTORUN_MAIN = true
local ok, err = pcall(require, "s2_main")
```

`exploita2.lua` 与 `core2.lua` 是同一配置块的备用入口（`dofile("save:/s2_main.lua")`），随仓库提供但不在存档包内。

### 2.3 帧运行器（`s2_main.start_frame_runner`）

- 纯 `onEnterFrame` 状态机（无协程）：全局函数 `s2_step_frame` 每帧被引擎调用一次，每次推进一个子阶段并立刻 `flush_new_lines()` 刷屏：
  `setup → campaign → alias → discover → promote → [下一 attempt | kaihen] → [cleanup] → done`
- 日志：`buf_log` 累积到 `log_lines`；超过 22 行调用 `_G.n2h_clear()` 清屏重画（保持最新行可见）。`_G.S2_LAST_LOG` 指向最近一次运行的完整日志数组（Y 模式 `/eval` 可读）。
- 多 attempt：`BASE_ATTEMPTS = 10`；每轮 `RACE.create_config(attempt_idx)` 轮换 alias 桶起点（`S2_ALIAS_BUCKET_START + (attempt-1)`）；未成功时把上轮的 `timingSchedule` 带入下一轮（`FS.retune_wave_schedule` 的自适应）。
- 收尾：`finish_run()` 把整份日志经 `fs.clone_object(domainSession…)` → `OpenSdCardFileSystem` → `IFile::Write(offset, size, WriteOption=Flush)` 追加到 `sdmc:/kaihen/nora2_run.log`，然后 `e:setEventHandler{ onEnterFrame = "n2h_launcher_idle" }` 并清 `_G.S2_LAST_LOG` 之外的运行状态。v1.3.2 起 `append_sd_log` 追加前检查 `M.log_should_rotate(offset, #text, M.log_max_bytes())`：`offset + #text` 超过上限（默认 512 KiB，`_G.S2_LOG_MAX_BYTES` 可覆盖，`<= 0`/`false` 关闭）时把当前文件 `ipc_rename_file` 为 `nora2_run.log.1`（单代备份）并新建从偏移 0 写起，失败则回退为继续追加。
- 安全守卫：一旦 `cleanup`/`kaihen` 阶段发生未决异常，输出 `STOP: retry unsafe! / STOP: state unverified! / STOP: cleanup failed! / STOP: Stage C failed! … DO NOT close game; hold Power 15s to power off`，提示硬关机。
- 同步 `M.run()`（`/eval` / `boot_watch.py` 路径）与帧运行器共用同一条 `M.run_single_attempt`。

---

## 3. 运行时原语（`s2_prim.lua` / `s2_rt.lua`）

### 3.1 `s2_prim.lua`

- 64 位整数算术（拆成 32 位对：`u64_pair` / `u64s` / `signed32` 等，Lua 5.1 无原生 64 位整数）。
- HIPC/CMIF 打包：`M.packet(command, input, opts)` 生成请求头、描述符与缓冲描述（X 指针 / A 静态 / B 静态 / 接收列表 / `pid` 特殊块 / `copies`），`domain_packet` / `domain_control` / `domain_close_object` 带 CFUNC 上下文。
- 响应解析：`M.parse_response` 提取 `transport` / `result` / `moves`（out 句柄、拷贝句柄）等。
- `M.OFFSETS`：SDK / MAIN 偏移表（见 [`OFFSETS.md`](OFFSETS.md)）。
- `M.build_worker_frame(base, size, calls, sdk, main)`：构造 worker ROP 帧（见 §3.2）。

### 3.2 线程 ROP 帧运行时（`s2_rt.lua`）

Nora 2 的游戏进程里没有可直接用的原生 pthread 服务；所有并发执行都由 `s2_rt` 构造的 **ROP 帧线程**完成：

1. `rt.create_thread_with_frame(entry_calls, …)` 通过 `nn::os::CreateThread`（经 SDK 偏移 `0xAF630` 一带）创建真实内核线程（`ThreadManager::CreateThread`），线程在 `ThreadManagerImplByHorizon` 里被映射 alias stack，`svcCreateThread(entry=0xB3B50, arg=ThreadType*, …)`。
2. 线程入口被 ROP 帧接管：帧由 `G_LOAD_X0 → G_CALL2 → G_LOAD_X8_CALL5 → G_BLR_X8_KEEP_X0 → G_STORE` 这组 gadget 串起，用 `new_emitter`（`core.lua` 的 JOP emitter）把一串任意 SDK 函数调用（含返回值写回 `results` 单元格）编码进每 worker 独立分配的 scratch 区。
3. 帧执行完毕经 `SVC_EXIT_THREAD` 退出；主线程用 `PTHREAD_JOIN`（SDK `0x47B790`）等线程结束，并按 `S2_VERIFY_THREAD_UNMAP` 用 `svcQueryMemory` 验证 alias 区域已解除映射（防 alias stack 泄漏）。
4. 每次“波（wave）”前 `backup_frames` / `restore_frames` 把帧区恢复为初始快照，使同一组 13 个 worker 反复执行不同 IPC 序列。

关键偏移（详见 `OFFSETS.md`）：`PTHREAD_CREATE 0x47B784`、`PTHREAD_JOIN 0x47B790`、`PTHREAD_EXIT 0x47B780`、`LONGJMP 0x477EA4`、`SVC_EXIT_THREAD 0x0D96CC`、`OS_TICK 0x0ADAB0`、`OS_CHANGE_PRIO 0x0AD790`、`THREAD_IMPL_GET_PRIORITY 0xB3DC0`。

`rt` 其余能力：`alloc_page` / `free_raw`（经 `core.lua` 的 `n2h` 分配 Page 内存并做分配跟踪）、`rd` / `wr` / `safe_read`、`query_memory`（`svc #0x06`，Nora 2 返回值只写 32 位）、`now_ms`、`sd_read_file`、`bind_kh_api_workers`（§5.2）。

---

## 4. Stage B：`fsp-srv` 竞态、缓存 alias 与提权

Stage B 是整条链概率性最强的一段（详见 `s2_race.lua` / `s2_wave.lua` / `s2_promote.lua` / `s2_scan.lua`）。

### 4.1 Stage A — setup（`RACE.setup_attempt`）

1. `fs.open_fsp_session()` 打开 root 会话；`S2_USE_PIN_SESSION` 时再开一个独立的 **pin 会话**（不排在 hole 读的文件系统锁后面）。
2. 通过 `fsdirect.find_mount` 定位 `save` 挂载，沿对象链 `accessor+0x28 (impl) → impl+0x08 (CmifProxy<IFileSystem>) → +0x10 (session manager) → +0x40 (pool head) → 借用 domain 会话` 找到可用于 save 的 domain 会话（Nora 2 没有可克隆的 save CMIF 会话，见 §6）。
3. 清理上次中断残留的 `/hole` 与 `/NS2_GAP_*`；在 `save:/` 下建 scratch 目录树与 1 字节 canary 文件。
4. 打开 `IStorage`（`cmd 200 OpenContentStorage`）与 auxiliary storage 句柄，读 allocation counters（`cmd 1009`）作为基线。
5. 分配 13 个角色请求包（`REQ[1..13]`，各 0x2000 页）与各角色缓冲页、gate 同步块（`gate_block` 0x4000，含 pthread 槽 `13×16B`、completed/preset 标志、句柄槽等）。
6. `build_wave_infrastructure` 创建 13 个 worker 的 `ThreadType` 与 ROP 帧，`pthreadSlots` 记录各自线程句柄，gate 事件用 `nn::os::InitializeEvent` 家族（`EVENT_INIT 0x0AA260` 等）初始化。
7. 打日志 `SETUP: scratch tree & 13 pthread workers ready`。

### 4.2 13 个 worker 角色（`s2_race.create_config`）

`roleLabels = {commit, bottleneck, frag0, frag1, frag2, frag3, canary, filler0, filler1, release, guard0, guard1, trigger}`

- 各角色通过 `pthreadSlots` 的 gate 事件同步，按 `roleDelays`（默认 `{0, 300000, 350000, 450000, 550000, 650000, 1700000, 2000000, 2150000, 2800000}` ns 级）与 `guardDelays` 错峰发出各自的 IPC 请求：
  - role 0 `commit`：Commit（cmd 10）
  - role 1 `bottleneck`：`IStorage::Read`（hole 读，长度 `HOLE_READ_SIZE`，交付配置 `0xC0000`；WAVE_READ_SIZE 0x180000）
  - role 2–5 `frag0..3`：fragment cmd 1002
  - role 6 `canary`：canary `GetEntryType`
  - role 7–8 `filler0/1`：`RenameFile`
  - role 9 `release`：`CloseObject`（domain close，关掉 reservation group）
  - role 10–11 `guard0/1`：`RenameFile`
  - role 12 `trigger`：trigger `GetEntryType`
- `throughRoles / heldRoles / overlapRoles` 描述谁在锁内、谁持有、谁重叠，用于波形分析。

### 4.3 控制波循环（`s2_wave.run_control_wave_loop`）

最多 `MAX_CONTROL_WAVES = 13` 波。每波先向 dirty 文件写 `DIRTY_FILE_SIZE = 7 MiB`（`0x66`）再跑 13-worker 波，按 profile 顺序推进：

```text
abort-control → abort-hole-control → extent-absent → extent-present → negative → positive
```

- 每个 profile 用不同的 gate 预置（如 `abort-control` 置 `completedFlag=1`；`abort-hole-control` 置 `spacingPreset=1` 与 `bottleneckFinished=1`）并检查对应的不变量（`abortControl`、`abortHoleControl`、`extentQualified`、`negativeControl`），全部通过后进入 `positive`。
- `positive` 波以 `0x42` 填充并观察 canary 是否被**重定向**（`canaryRedirect = profile=="positive" and window_ok and observed_redirect and post_healthy`）：`canaryRedirect == true` 即 `canaryQualified`，campaign 通过（日志 `CAMPAIGN: qualified canary flip!`）。
- 失败：如果 canary 不翻转且 `shape < 10`，置 `workerStateSafe=false` 退出；否则 `FS.retune_wave_schedule` 微调 delay 表，本轮 attempt 返回失败后由 `s2_main` 清理并进入下一 attempt。
- `open_reservation_group(root_session, pktBuf, 59)` 预留 59 个对象，让 `candidateHandle` 复用 canary 槽位上方的精确间隙。

### 4.4 alias 安装（`s2_wave.prepare_and_install_alias`）

1. 基线：读 `storageHandle` 偏移 0 的 16 字节 `control_hex`；在预留组内 `open_content_storage` 打开 `candidate_handle`，读其头 16 字节 `prime_hex`，两者必须相等，否则 `candidate-prime-mismatch`。
2. 依次尝试 5 个桶 `ALIAS_BUCKETS = {0x14A0000, 0x13B0000, 0x1450000, 0x1400000, 0x1360000}`（起点由 `S2_ALIAS_BUCKET_START` 与 attempt 序号轮换）：先读 storage 在该桶偏移的 16 字节，若与 `control_hex` 不同，则按 signed-cache 计划（`s2_fs.build_signed_cache_plan` / `encode_signed_cache_offset`）用 7 步头覆盖（`install_address_header`，`nul_writes` 驱动）把一个 **cache alias 头**写入该位置，使 `candidate_handle` 读该偏移时返回 `prime_hex` —— 即把 `candidate_handle` 的缓存指向 alias 桶。
3. 读回 `candidate_handle` 在该偏移的值 == `prime_hex` 即 `aliasInstalled`；miss 时尝试恢复原头并轮换下一个桶。单轮最多试 3 个桶，之后靠下一 attempt 轮换。
4. 记录 `alias_res`（含 `retainedEndpointActive` 等）供后续 retire 使用。

### 4.5 leak 发现与提权（`s2_promote.lua` / `s2_scan.lua`）

1. `prepare_release_neighbors` + `release_neighbors_and_find_pointers`：释放 alias 邻接对象（post-alias 6-neighbor 顺序关闭句柄），对缓存做快照/diff，找**指针型候选**（`is_ptr` 下界 `0x100000000`；`kept=N`）。
2. `s2_scan.lua`：单遍预过滤扫描 `fsp-srv` root domain 表与 retained cache，沿候选链做链接/池分析（`links`/`pools`），再经 `s2_fs.derive_pool_bounds` / `choose_pool_refinement_start` 精化窗口。
3. metadata anchor：对每个候选读 metadata 窗口（`metadata_window_from_next`），校验 `next/prev/extent` 关系与 `rootVptr` 布局（`domain_delta` / `root_delta`，`make_domain_candidate` / `group_domain_candidates`），得到唯一 root 候选。
4. `qualify_cache_bucket_period` + `qualify_and_promote`：通过缓存桶周期质询确认 endpoint 保留，再把 `fsp-srv` **提升到 PID=1 并保留 endpoint**：
   - **v1.1.0 加速**：`_G.S2_SKIP_PERIOD_PROBE = true` 时跳过 `0x28000` 控制块读与 4 波探测（Nora 2 上恒为 `matchPrime=false`），直接走 `0x500000` 回退（invalidate → 校验 prime 读回 → `build_candidate_plans(0x500000)`）；`_G.S2_SKIP_ALIAS_REQUAL = true` 时先读 `candidate_handle@ALIAS_OFFSET` 16 字节，`== prime_hex` 才跳过 6 波 alias 重装，否则回退 `requalify_alias()`。两项默认关闭，交付配置块与 `stage_c_full` 模板开启（Promote ~31→~11 s）。
   - 日志：`PROMOTE MATCH: target=0x… hdr=8 strength=3`
   - `STAGE B COMPLETE: fsp-srv promoted to PID=1 & endpoint retained!`
   - 状态 `_G.fsKaihen` 写入 `domainSession`、`candidateHandle`、`endpoint`、`domainLayout` 等字段供 Stage C 使用。
5. `retire_and_cleanup_attempt`：未提权时清理 scratch / 关闭句柄 / 视情况 `ipc_storage_invalidate`，并判定 `safeToRetry`。

**实测数据（2026-12-18 晚 35 次运行漏斗）**：传输异常 4、整机冻结 4、正常返回 26；其中 campaign miss 4、alias 3 桶全 FAIL 1、到 leak 21；`kept>0` 7、anchor 通过 2。也就是说**单次 attempt 通过 Stage B 的概率约 10% 量级**，10 次进程内重试使交付路径可以达到 READY。

### 4.6 Phase 2 确定性波引擎（v1.3.0 起默认开启）与 discovery 盲搜提速（v1.3.1）

移植自 CivSwitchFS 1.7.0（`src/core/steps/*`），由环境开关门控；v1.2.0 及以前默认关闭 → 缺省路径与 v1.1.0 完全一致。**v1.3.0 起 `exploita.lua`（及备用入口 `exploita2.lua` / `core2.lua`）的 delivery 配置块默认开启 `S2_DET_WAVE` / `S2_SHOT_LOOP` / `S2_SHOT_RUNG=1` / `S2_REGIME_GATE`**，**v1.3.1 起另设 `S2_GROOM_ROUNDS=1`**（`s2_promote.lua` 既有开关，缺省 3；discovery 的 `combined-1` / `combined-2` 两轮在 2026-12-21 日志 44 次执行中 changedBlocks 恒为 0，盲搜只跑 `initial-release` + `combined-0` 两个 snapshot）；把开关清掉即回到 v1.1.0 行为（`verify_nora_offline.lua` 的静态断言 + `test_s2_det.lua` 门控用例覆盖）。

| 开关 | 步骤 | 内容 | 真机单轮结果（2026-12-20，Y 模式 `/eval`） |
| --- | --- | --- | --- |
| `_G.S2_DET_WAVE=true` | 2.2 / 2.3 | pin mini 波（3 worker，`learn_pin_cost` 动态学习 pin 代价）、class-2 burst 页持有（cmd 400 × 128 对象 = 1 页 `0x1000`，按 `S2_BURST_PAGE_SCHEDULE` 递进）、确定性 aim/guard dose（`payloadBytesForAim`、4 guard × 2 chunk，`_G.S2_SHOT_RUNG` 选档）并裁掉 campaign 的 5 个控制波；`prepare_and_install_alias` 用 readback 实测校验几何后裁决 `SHOT VERDICT`（hit/short/cross/unreadable） | 2.2：pin 1 波资格化 7440 B、burst 1 页、Race 29115 ms / Total 58945 ms；2.3：7 步 9 波、`SHOT VERDICT … verdict=hit`、Race 18691 ms / Total 46267 ms |
| `_G.S2_SHOT_LOOP=true`（+ `S2_DET_WAVE`） | 2.4 | shot loop：readback 裁决 → short 递进 config（burst 档位）/ hit 停止或重放（`searchBlind` 时 `attemptLimit += 2` 同配置重放）→ 重放武装与 `explain_config_hold` 文案（参考 `decideNextShot` / `runAttemptLoop` 尾段） | 2 次尝试：attempt 1 hit 但搜索盲 → 重放 → attempt 2 hit → READY；单次 Race 14368 ms、Total 66577 ms |
| `_G.S2_REGIME_GATE=true` | 2.5 | regime gate（log-only）：run 起始用自开 fsp 会话读 cmd 1009 counter[3]（水位）对照 `REGIME_TARGET_C3=0x40000`；每 attempt `Heap baseline:` 基线；cleanup 后按参考 `formatRegimeLine` 输出 `REGIME:` 行。参考的 drain（读填充 + write-park）未移植（Nora 2 fresh c3=0x4000 恒在带内） | 单轮 attempt 1 即 READY：gate `level=0x4000 target=0x40000, no phase to run.`；`REGIME: start=0x4000 before=0x4000 end=0x8000 pin=0x8000 · pages: candidate=0p slots=+4p · carve=one · alias=aliased miss=hit`；Race 14280 ms / Total 41914 ms |
| `_G.S2_GROOM_ROUNDS=1`（既有开关，缺省 3） | v1.3.1 | discovery groom 轮数：`release_neighbors_and_find_pointers` 在 `initial-release`（round 0）后只跑 `combined-0`，跳过 `combined-1` / `combined-2` | 2026-12-21 `/eval` 单变量轮：19:55 成功路径 `snapshots=2 changedBlocks=5`、`disc=2647ms`、`Total=47928ms`；19:58 盲搜仅 `round=0`/`round=1`、`snapshots=2 changed=0`、`disc=2617ms Promote=2621ms AttemptTotal=20205ms`（det 段 14 次盲搜均值 `snapshots=4 / disc=6780ms / Promote=6784ms / AttemptTotal=24881ms`）→ replay → attempt 2 hit → `Total=66614ms`；两轮均 READY |

- 交付路径 `exploita.lua`：v1.2.0 及以前未开启任何 Phase 2 开关（按 `A` 为 v1.1.0 行为）；**v1.3.0 起默认开启 `S2_DET_WAVE` / `S2_SHOT_LOOP` / `S2_SHOT_RUNG=1` / `S2_REGIME_GATE`**，按 `A` 交付路径已复核（2026-12-20 15:26/15:27）：READY → HOME → 关闭 Nora 2 → 按住 `R` → hbmenu（屏幕 Total 未记录；2.5 轮 `/eval` 同组合 `Total=41914ms`）。**v1.3.1 起同一配置块另设 `S2_GROOM_ROUNDS=1`**（已在 `/eval` 单变量轮验证，见上表）。
- 模块：`s2_aim.lua`（纯函数：几何、阶梯、shot 计划、regime 格式化）、`s2_det.lua`（pin/burst/readback/shot loop/regime 运行时）；接线在 `s2_race` / `s2_wave` / `s2_scan` / `s2_main`（两套 runner 均支持 `regime` → `setup` → `campaign`/`alias` … 相位）。
- 2.6（线程冻结）为条件项：2.1 只读探针显示 Nora 2 进程仅 3 个原生线程，默认不做。

---

## 5. Stage C：`kaiHEN` 引导（`s2_kaihen.lua` / `s2_kh_ro.lua`）

Stage C 由 `s2_kaihen.run_kaihen(rt, fs, log_fn)` 入口（`s2_kh_ro.lua` 提供 `M.run_kaihen`，`s2_kaihen.lua` 提供 RO 替换 / LoadNRO / bootstrap 辅助）。入口 fail-closed：`_G.S2_KH_ALLOW_CHAIN ~= true` 时直接 `error("… Stage C remains fail-closed …")`。

### 5.1 SD 清单与前置

- `M.SD_MANIFEST`：`/kaihen/bin/bootstrap.bin`、`/kaihen/bin/ro/main`、`/kaihen/bin/hen/main`、`/kaihen/bin/game/main`（必需）；`/hbmenu.nro`、`/switch/ounceshell/ounceshell.nro`、`/kaihen/lib/libounce.so.1`、`/kaihen/system.json`（可选）。启动时自动定位 `bootstrap.bin`（兼容解压到 `/kaihen/`、`/kaihen-…/` 子目录等情况）。
- 通过 `domain` 会话克隆出 plain root → `OpenSdCardFileSystem`（cmd 18）→ 校验 8 项清单，输出 `KH: SD manifest verified`。
- 标题 ID（8 字节 LE）：RO `0400000000000037`、HEN `040000000000003a`。
- `sd_evidence_snapshot()` 先只读记录 SD 现状（`layeredfs/status.txt`、`/kaihen/bin/game/main.npdm`、`exefs.nsp`、`plugin-status.txt`、`kaihen.ini`）。

### 5.2 API worker 与真实 KThread 句柄（`s2_rt.bind_kh_api_workers`）

- fsp-srv 的 `ThreadManager` 线程环在 `layout.sdk + 0x830`（`sdk` 为 fsp-srv 自己的 SDK 基址）。环中 25 个节点按 entry 分组，筛出 `state==3 && size==0xC000 && argument==0` 的 **7 个 FS API worker**。
- 节点字段：**`+0x1B0` = kernel handle，`+0x1B8` = 线程 id**（这是 fsp-srv / 固件 SDK 布局；Nora 2 游戏自身 SDK 的 `ThreadType` 布局是 `+0x1B0` 锁、`+0x1B8` handle —— 两者相反，这是 2026-12-19 的关键修正）。
- 句柄导出：克隆 notifier，把 backend `+0x24` 换成目标句柄，发 `cmd 0 GetEventHandle` 取拷贝句柄，再还原；候选须导出成功且 `svcGetThreadId` 返回非 0 才采用（先试 `+0x1B0` 再试 `+0x1B8`）。日志：
  `KH: API worker nodes (1b0/1b8): 0x2300d7/0x4f …`
  `KH: 7 API workers bound with KThread handles (+0x1b0, handle[1]=0x14781bf tid[1]=0x4f)`
- 全部失败时回退 handle-free 逻辑（用 7 个 Nora 2 进程内 `rt.create_thread_with_frame` 造 cancel-worker KThread 占位）—— 该回退只用于诊断；20261219.1 的 HEN 在 R 启动 ParkGate 阶段需要取消这些 worker，占位线程随 Nora 2 进程退出而失效，会导致整机冻结（见 §7）。

### 5.3 PM / Loader / donor / gate

- `pm:shell`（`cmd 12 pm:shell GetProcessId` 等）与 `pm:dmnt`（`cmd 2 GetProcessId`、`cmd 7` 扫描）用于查 RO PID、游戏 PID。
- **Loader root 克隆**：经 `rt.get_service_sm("ldr:ro")` 拿 `ldr:ro`，复制 Loader root 对象（`root 0xc8`），供 `LoadNRO` 使用。
- **donor 暂存**（`rt.prepare_kh_workers_and_donor` / `s2_rt`）：从当前游戏 CodeFS 读 `/main.npdm`（1,264 B），从 SD 读 `ro/main`（44,220 B，即 `M.SD_MANIFEST.ro.path`），写入 `save:/main` 与 `save:/main.npdm` 并回读校验（已存在且一致则复用）。
- **gate 控制器**（`s2_kh_ro`）：构造 432 字节 `BootstrapArgs`（waiters 64..、workers 120..、receive 148、wait 152、notifier.handle 156、serverCopy 160、eventRead 164、eventWrite 168、table 176、targetDomain 184、targetId 192、donor 200..、`0x040000000000003a` 232、shell 240、monitor 244、`0x040000000000003a` 248、`0x14` 256、3 260、`pthreadCreate` 264、`pthreadTryWait` 272、`pthreadJoin` 280、sm 288、mapped.handle 292、fsRoot 296、package path 300、fsProcess 396、notifierSession 400、loaderRoot 404）。其中：
  - `pthreadCreate = rt.SDK + P.OFFSETS.SDK.PTHREAD_CREATE`（`0x47B784`）
  - `pthreadJoin = rt.SDK + P.OFFSETS.SDK.PTHREAD_JOIN`（`0x47B790`）—— 必须是真实 `pthread_join`（第 8 轮验证：占位存根会使 `!pm.completed` 成立，bootstrap 在 `op=5` 以 `0x1759` 失败）
  - `pthreadTryWait = 0`（20261219.1 bootstrap 全树不读该槽）
  - 7 个 worker 槽填真实 FS worker KThread 句柄

### 5.4 bootstrap 执行序列与唤醒协议

- 通过 `pm:shell` 的 `StartProcess` 启一个 worker 线程运行 bootstrap NRO（`LoadNRO` 之后），主线程不 join 该 worker（bootstrap 自己会再 `pthread_join` PM 启动线程），并用 `S2_KH_WATCH_MS`（默认 20 s）看门狗限制 `op 5..9` 停留。
- 观察到的 `op` 序列（成功路径）：
  `0 → 16 → 17 → 11 → 2 → 3 → 4 → 7 → 10`（第 8 轮：`op 0→16→17→11→2→3→4（11 次 wake）→ 7（真实 join）→ 10`；第 16 轮首次 attempt 即 READY）
- 唤醒由 notifier 事件按 marker 驱动：bootstrap 进入 `op∈{2,4}`（Park / Mount step）时主循环（帧运行器的一步）看到 marker 后做一次 `SignalEvent`/`ClearEvent` pulse（`S2_KH_WAKE_HOLD_MS=1`，即 pulse 宽度 1 ms）；`op∈{3,5,10}` 立即 ClearEvent。日志：`bootstrap step marker op=%d wake #%d holdMs=%d`、`bootstrap wake clear #%d widthMs=%d`、`bootstrap mount mailbox reset`。
- 终态判据：`bootstrap record: op=10 result=0x0 pid=<HEN pid> gateRestore=0x0 chanRestore=0x0` → `bootstrap quiet-final op=10 pid=%d` → `=== HEN IS RUNNING === waiting <n>s before retiring cache alias...`。
- `hen_ctl_acquire("boot|settle|post-retire")` 通过 TIPC 找 `mig:usr` 的 HEN Control 会话，输出 `KH: hen-status[...] status(pid=… proto=… …) game(phase=3 …) layeredfs(phase=10 result=0x0 binding=0x…) launch(…)`（观测用，不参与判定）。

### 5.5 RO 接管（`s2_kaihen.lua` / `s2_kh_ro.lua`）

顺序严格为 **terminate → start → LoadNRO**（`tools/check_ro_takeover.py` 离线守卫）：

1. `pm:shell` 的 `TerminateProcess` 终止旧的 RO 服务进程（实测旧 RO PID=168）。
2. 经独立 worker（`rt.create_thread_with_frame`）调用 `StartProcess` 启动替换的 RO（新 PID=209）—— 避免同步阻塞；超时日志 `KH: pm:dmnt StartProcess timed out`。
3. `LoadNRO` 引导 `bootstrap.bin`（`ldr:ro` 的 Loader root）。
4. 随后 bootstrap 记录 `op=10`，retire 阶段：

   - 通过 `hen_ctl_acquire` 在 `settle` 窗口（≤20 s）观察 HEN / LayeredFS 状态直到终态；
   - `RETIRE: cache invalidated + alias neutralised tx=0x0 rc=0x0`（`retire_workers` / `retire_and_cleanup`）；
   - 输出 `=== READY! Close Nora 2 and hold R while launching a game ===`。

---

## 6. Nora 2 移植要点（相对 Seedsow 上游）

| 主题 | Seedsow v1.0.2 | Nora 2 移植 |
| --- | --- | --- |
| 偏移 | `M.OFFSETS` 为 Seedsow 值 | 整表替换为 Nora 2 值（`docs/OFFSETS.md`）：SDK 符号、svc 桩、`.bss` 单例、main 的 8 个 ROP gadget、`MALLOC/FREE` 等 |
| ROP gadget | 7 个 | 新增 `G_LOAD_X8_CALL5 (0x22391C)`、`G_BRANCH_X2 (0x1C35D4)`、`G_BLR_X8_KEEP_X0 (0x002F20)`；`VCALL8_RESTORE → 0x001334` |
| `svc #0x06` | `q_state` 0x10 字节 | 桩写回 32 位 pageinfo（`str w1,[x2]`），返回值按 32 位解析 |
| `svc #0x21/0x22` | — | `SendSyncRequest` / `SendSyncRequestWithUserBuffer` 参数 `(buf, size, handle)`；`svc #0x26` 是 `svcBreak`（无 GetProcessId 桩 → `pm:shell cmd 12` / `pm:dmnt cmd 2`） |
| 线程模型 | `pthread_create/join` 可用 | 游戏内不可直接用；13 worker + 所有并发走 `rt.create_thread_with_frame` 的 ROP 帧 + `longjmp` 帧快照 |
| save 会话 | `clone_object(save_mount.handle, save_mount.objId)` | 无 save CMIF 会话；`fsdirect.lua` 读 save 挂载对象链（`FileSystemServiceObjectAdapter` → `CmifProxy<IFileSystem>` → session manager pool head → 借用 domain 会话） |
| Stage C 布局 | Seedsow 进程布局常量 | 真机实测：fsp-srv 自己的 `sdk`（≠ 游戏 `gameSdk`）、线程环 `sdk+0x830`、7 个 API worker、`holderVptr = rootVptr - 0x7D78`、`manager+0x410` 7×0x110 waiter、`sdk+0x12a0` 候选 SM handle 等 |
| FS worker 句柄 | — | fsp-srv `ThreadType+0x1B0` = kernel handle、`+0x1B8` = tid（与 Nora 2 游戏 SDK 的 `+0x1B8=handle` 相反）；必须导出真实句柄 |
| bootstrap 唤醒 | 上游方案 | marker 驱动 notifier pulse（`S2_KH_WAKE_HOLD_MS=1`）、真实 `pthreadJoin`、看门狗 `S2_KH_WATCH_MS` |
| `SVC_SIGNAL_EVENT/CLEAR_EVENT` | 用 `nn::os::SignalEvent` | Nora 2 必须用裸 svc 包装 `0x0D972C` / `0x0D9734`（收 u32 handle） |

**当时踩过的关键坑（已修复，留档）**

- `SVC_QUERY_MEM` 返回值只有 32 位（写回 pageinfo 需按 32 位读）。
- `SVC_SIGNAL_EVENT` 若误用 `nn::os::SignalEvent(EventType*)` 会写错地址。
- `ClearEvent` 只清 signaled，不动 generation（`+0x14` 代数递增是正常行为）。
- 线程优先级：官方 `main.bin` 的 `CreateThread` 用 `w5=0x10`，ROP 路径默认 0（`ChangeThreadPriority`，`OS_CHANGE_PRIO 0x0AD790` 可调）。
- alias stack：`WaitThread` 丢弃 `UnmapAliasStack` 的结果；`svcQueryMemory` 校验 alias 区是否仍映射，失败会让下次 `CreateAliasStackUnsafe` 走 `AbortImpl`。
- `s2_rt` 的 `chain + 0x1E000` 栈基址（`run_chain` 栈溢出修复）。
- `r2` 的 `pthreadJoin` 存根曾导致 `op=5 0x1759`（`!pm.completed`），改回真实 `PTHREAD_JOIN`。
- IO 陷阱：`sdmc:/` 的 `io.open` 崩溃；Y 模式下 `require` 前必须先把 `package.path` 前置 `save:/?.lua;save:/lib/?.lua;`（否则 `./s2_ui.lua` 相对路径 `io.open` 同样崩）。
- 屏幕在同步 `/eval` 期间不刷新 → 帧运行器分帧 / 网络 trace。

---

## 7. Stage D：`READY` 之后（R 启动 → hbmenu）

`READY` 时 HEN 进程（`pid=213` 一类）常驻，LayeredFS `phase=10 Ready`（binding table 已装，如 `0x2dc680b000`），无 saved policy（`policy_ready_=false`）。

按住 **`R`** 启动任意游戏时（kaiHEN 20261219.1 的 `game_arm.cpp:514 waitForInput()`）：

1. 检测到 R 被按住且无应用在运行 → `State::ParkGate` → `gate_->park()`（`loader_gate.hpp`）：`inspectForPark` → `replaceWaitForPark` → **`cancelWorkers()` 对 7 个 FS worker 逐个 `svcCancelSynchronization`** → `replaceAndCancel(parent+SelectionOffset, …)`。
2. Loader 收到 CodeFS mount 请求 → 标题转为 0x01 路径 → `GameRequest::Switch1Game` → `publishHomebrewProgram(title)`（经 LayeredFsHeapChannel 写 binding table）。
3. `restoreGate(0, WaitProcess)` → LayeredFS rtld 把 nx-hbloader 当 rtld 服务 → **hbmenu**。

若 bootstrap 拿到的是 7 个 Nora 2 进程内的假 cancel-worker（handle-free 回退）：HOME 关闭 Nora 2 后这些 KThread 全部结束，HEN 的 ParkGate `cancelWorkers`/`replaceAndCancel` 作用于孤儿句柄失败 → `restoreGate` 打转 → **整机黑屏冻结**（第 12–15 轮的现象；换成真实 FS worker 句柄后第 16 轮起 `READY → 按住 R → hbmenu` 正常，第 17 轮起不按 R 启动也正常）。

---

## 8. 模块参考（`lua/`）

| 文件 | 行数 | 职责 |
| --- | ---: | --- |
| `inject2.lua` | 188 | 更新版启动器：控制台层、A/B/Y 菜单、`launch(mode)`（priority `<mode>2.lua` → `<mode>.lua`）、恢复键处理（由 `inject.iet` 层跳过） |
| `exploita.lua` | 98 | Slot A 交付入口：delivery 配置块（v1.3.4–v1.3.8 开关见 CHANGELOG）+ `S2_AUTORUN_MAIN = true` + `require("s2_main")` |
| `exploita2.lua` | 45 | 备用入口（同配置块，`dofile("save:/s2_main.lua")`） |
| `core2.lua` | 58 | 备用安全引导包装（同配置块） |
| `fsdirect.lua` | — | 直调 `FileSystemAccessor` 成员函数（`find_mount` 等）；`s2_race`/`s2_kaihen` 依赖 |
| `s2_prim.lua` | 904 | 64 位算术、HIPC/CMIF 打包与解析、`M.OFFSETS`、`build_worker_frame` ROP 帧 |
| `s2_fs.lua` | 621 | signed-cache 计划（`build_signed_cache_plan`/`encode_signed_cache_offset`）、lower-window 计划、candidate/pool 分组（`derive_pool_bounds`/`choose_pool_refinement_start`）、`retune_wave_schedule`、`nul_writes` |
| `s2_fshlp.lua` | 611 | `fsp-srv`/`IFileSystem`/`IStorage`/reservation group 高层封装（`open_fsp_session`、`open_content_storage`、`ipc_*`、`send_packet` 等），`S2_USE_FSDIRECT` 调试回退 |
| `s2_rt.lua` | 1062 | 主机内存读写与分配跟踪、`create_thread_with_frame` / `join_thread`、ROP 帧备份恢复、`query_memory`、`sd_read_file`、`bind_kh_api_workers`、`prepare_kh_workers_and_donor` |
| `s2_aim.lua` | 712 | Phase 2 几何数学（CivSwitchFS 1.7.0 移植，纯函数）：`predict_marker_offset`/`is_safe_dose`/`plan_aim_ladder`/`plan_shot_composition`/`resolve_burst_pages`/`build_shot_plan`/`decide_next_shot`、`format_regime_line`/`format_regime_gate_lines` 等（v1.3.0 起默认开启） |
| `s2_det.lua` | 1042 | Phase 2 确定性波辅助：`learn_pin_cost`、class-2 burst 页、readback 裁决（`classify_readback_slot` 等）、shot loop（`shot_loop_init`/`build_shot_outcome`/`shot_loop_after_attempt`）、regime gate（`regime_gate_run`/`format_regime_attempt_line`）；`analyze_pin_wave` 后 join 查询在 `_G.S2_WAVE_READ_BATCH == true` 时走缓存读取（v1.3.7）（v1.3.0 起默认开启） |
| `s2_race.lua` | 1215 | `create_config`（含 `DET_SHOT`/shot loop 配置）、`setup_attempt`（双会话、请求包、gate、`Heap baseline:`）、`build_wave_infrastructure`（13 worker 帧）、`execute_wave`（ARM/SIGNAL/JOIN）、`cleanup_leftover_scratch`、`read_logical_result` / `new_logical_reader`（v1.3.7 波后结果块缓存读取器）；Phase 2 接线（v1.3.0 起默认开启） |
| `s2_wave.lua` | 1255 | `run_control_wave_loop`（abort-control → … → positive；det 分支 0 控制波）、`analyze_wave`（`q-*` 静默门标签、拷贝计数；`_G.S2_WAVE_READ_BATCH == true` 时后 join 查询走缓存读取 + `roleDoneFlags` 单次 `rt.rd`，v1.3.7）、`prepare_and_install_alias`（7 步 / 5 桶；pin mini 波、burst 对齐、readback 裁决）、`install_address_header`；Phase 2 接线（v1.3.0 起默认开启） |
| `s2_scan.lua` | 678 | `fsp-srv` root domain 表与 retained cache 单遍预过滤扫描、链接/池分析、metadata anchor 精化；`retire_and_cleanup_attempt`（含 held burst 页释放、`REGIME:` 行） |
| `s2_promote.lua` | 915 | neighbor 释放、候选地址资格化（`qualify_cache_bucket_period`）、`qualify_and_promote`（提权 + endpoint 保留；v1.1.0 跳过开关 `S2_SKIP_PERIOD_PROBE` / `S2_SKIP_ALIAS_REQUAL`）、`retire_and_cleanup_attempt` |
| `s2_kaihen.lua` | 1162 | `SD_MANIFEST`、Stage C preflight、SD 清单校验、RO 替换（Terminate/Start）、LoadNRO、bootstrap NRO 与 `BootstrapArgs` 装配辅助、alias retire；endpoint 存储层 `M._endpoint_layer`（`set_pointer`/`read_fs`/`write_fs`/`compare_write_fs`/`arm_endpoint`；`_G.S2_KH_READ_FAST == true` 时指针变化的 `read_fs` 走 `pointer_and_read` 合并描述符 + 数据为一次存储读，v1.3.8） |
| `s2_kh_ro.lua` | 2153 | Stage C 主流程 `run_kaihen`：notifier、API worker 绑定、hen 状态探测（`hen_ctl_acquire`）、donor、gate 控制器（`wake_gate_event`/`retire_workers`；`gate_read_state` / `gate_read_request` 在 `_G.S2_KH_READ_FAST == true` 时合并 selections + session 行窗口读并复用 0x100 请求块，`g.step` 29 → 17 IPC，v1.3.8）、RO 接管顺序、bootstrap 监视器（`bootstrap_monitor_observe`）、`=== HEN IS RUNNING ===` / `=== READY! ===` |
| `s2_main.lua` | 911 | `run_single_attempt`（Stage B 单轮）、`run`、`start_frame_runner`/`s2_step_frame`（按 A 帧运行器；`regime` → `setup` → … 相位、shot loop）、`append_sd_log`（v1.3.2 上限 + 单代轮转；纯函数 `log_should_rotate` / `log_max_bytes`）、`BASE_ATTEMPTS=10` |

---

## 9. 关键常量速查

| 常量 | 值 | 位置 |
| --- | --- | --- |
| `BASE_ATTEMPTS`（进程内最多 attempt） | 10 | `s2_main.lua` |
| `WAVE_READ_SIZE` | `0x180000` | `s2_race.create_config` |
| `HOLE_READ_SIZE`（交付） | `0xC0000`（默认 `0xE0000`） | `exploita.lua` / `s2_race` |
| `DIRTY_FILE_SIZE` | `0x700000`（7 MiB） | `s2_race` |
| `MAX_CONTROL_WAVES` | 13 | `s2_race` |
| `ALIAS_BUCKETS` | `0x14A0000, 0x13B0000, 0x1450000, 0x1400000, 0x1360000` | `s2_race` |
| `MARKER_OFFSET` | `0x2340`（`S2_DET_WAVE` 下由 `payloadBytesForAim` 覆盖为 aim，如 rung1 `0x1670`） | `s2_race` |
| `CONTROL_SIZE` / `CACHE_READ_SIZE` | `0x4000` / `0x200000` | `s2_race` |
| `CANARY_LENGTH` / `EXTENT_SIZE` | `0x5A0` / `0x2440` | `s2_race` |
| `ROOT_CAPTURE_SIZE/BACK/GAP/CHUNK` | `0x4D8000` / `0x500000` / `0x28000` / `0x28000` | `s2_race` |
| `PROMOTE MATCH` 判据 | `hdr=8 strength=3` | `s2_promote` |
| FS API worker 环 | `fsp-srv sdk + 0x830`（25 节点 → 7 worker） | `s2_kaihen` / `s2_rt` |
| FS worker `ThreadType` 字段 | `+0x1B0` handle，`+0x1B8` tid | `s2_kaihen` / `s2_rt` |
| SD 日志 | `sdmc:/kaihen/nora2_run.log`（+ `.1` 单代轮转） | `s2_main` |
| `LOG_MAX_BYTES_DEFAULT`（SD 日志上限） | `524288`（512 KiB；`_G.S2_LOG_MAX_BYTES` 覆盖，`<= 0` 关闭） | `s2_main` |

---

## 10. 参考

- [`OFFSETS.md`](OFFSETS.md) — Nora 2 偏移表与逐条静态证据
- [`TESTING.md`](TESTING.md) — 离线门禁与真机测试/验收
- [`CHANGELOG.md`](CHANGELOG.md) — 18 轮真机迭代的时间线
- [`INSTALL.md`](INSTALL.md) — 安装、上传、故障速查
