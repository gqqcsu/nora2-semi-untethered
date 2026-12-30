# Nora 2 Semi-Untethered — Switch 2《Nora 2 Demo》主机端 `fsp-srv` + `kaiHEN` 半免卡移植

**在 Nintendo Switch 2（Ounce）上，只用主机本身，打开《Nora 2 Demo》（`010012900d38a000`），在启动菜单按 `A` 一键启动 `kaiHEN` —— 无需 PC、无需 Wi-Fi、无需 TCP RPC。**

本项目是把 [`seedsow-semi-untethered`](https://gitlab.com/rushinz/seedsow-semi-untethered) v1.0.2（*Seedsow Lullaby*）的整套 `ns2jb` 思路 `fsp-srv` 提权 + `kaiHEN` 引导链，完整移植到 *Nora 2 Demo*（`010012900d38a000`）的版本。整条链运行在游戏自带的 Artemis Engine Lua 5.1 VM 里，全部载荷驻留在 `save:/`，**日常使用 100% 离线**。

> [!WARNING]
> **免责声明 —— 风险自负**
> 本项目为实验性软件，**不保证 100% 安全**，按“现状”提供，不附带任何担保。作者与贡献者**不对**任何存档损坏、数据丢失或主机问题负责 —— 使用前请务必先用 JKSV 备份存档。反复运行本链会频繁触发 `fsp-srv` 竞态与系统服务替换（RO 服务会被 `pm:shell` 终止并替换），请自行评估风险。

> [!IMPORTANT]
> **v1.3.8（2026-12-24，已上机 `/eval` 单变量验证）**：`release/nora2-semi-untethered-v1.3.8.zip`（SHA-256 `9cb8296a…7736ad4a`，181,181 字节）——v1.3.7 + Stage C 读批量化 `_G.S2_KH_READ_FAST = true`（`s2_kaihen.lua` 抽出 `_endpoint_layer`：指针变化的 `read_fs` 由 3 IPC 降为 2 IPC——写指针 + 一次 `ipc_storage_read(dataEntryOffset, (dataOffset - dataEntryOffset) + len)` 同时覆盖描述符与数据并执行同样断言；`arm_endpoint` owner 读 7→6 IPC；`s2_kh_ro.lua` 的 gate 状态读在几何满足时合并 selections + session 行窗口为一次读、请求头一次读 0x100 并在成功路径复用为请求体；`g.step` 29→17 IPC/步；只改读路径，写入/断言/缺省路径不变）。离线门禁全过（`test_kh_read_fast.lua` 4 段等价 PASS，`verify_nora_offline.lua` 148 项 OK）；真机 `/eval` 单变量一轮（`port/build/eval_khread.py`，设备上传 `s2_kaihen.lua` 53,077 B + `s2_kh_ro.lua` 108,453 B，干净 boot `REGIME GATE level=0x4000`）：attempt 1 `DISCOVERY FAIL`（盲搜）→ attempt 2 一次 READY（`Total=34480ms`，`TIMING[#2] Prep=739 Race=7287 Promote=6411 AttemptTotal=14556ms`）；`ro_takeover` 10920 → 8839 ms（−19.1%；同日对照轮 11244 ms → −21.4%），`launch.drain` 251 → 178 ms/步、`launch.loop` 2824 → 2010 ms、`derive_layout` 577 → 433 ms、`bind_sessions` 211 → 148 ms，gate 核心 −1836 ms；两次 attempt 共 20 波全部 `waves=1 ok=true`。按 `A` 交付路径未复核（最近一次按 `A` 复核为 v1.3.2）。
> **v1.3.7（2026-12-23，已上机 `/eval` 单变量验证）**：`release/nora2-semi-untethered-v1.3.7.zip`（SHA-256 `e2578dcb…d91220c97`，179,921 字节）——v1.3.6 + 波后读批量化 `_G.S2_WAVE_READ_BATCH = true`（`s2_race.new_logical_reader` 每 worker 一次 `rt.rd` 缓存 `(nativeCalls + 2) × 8` 结果块，`analyze_wave` / `analyze_pin_wave` 的后 join 查询走缓存，`roleDoneFlags` 合并为一次 `rt.rd`；`execute_wave` 波内轮询不变；只改读路径，结果语义不变）。离线门禁全过（`test_wave_read_batch.lua` 3 段等价 PASS）；真机 `/eval` 单变量一轮（`port/build/eval_wavebatch.py`，设备上传 `s2_det.lua` 51,092 B + `s2_race.lua` 54,785 B + `s2_wave.lua` 65,543 B，干净 boot `REGIME GATE level=0x4000`）：attempt 1 直接 → READY（`Total=25724ms`）；`TIMING[#1] Prep=900 Race=7384 Promote=6391 AttemptTotal=14758ms`（v1.3.6 attempt 3 15400 ms，−4.2%；qual 5038 → 4702 ms）；波内 analyze `a`：alias 7 波均值 ≈51 ms（v1.3.6 ≈102 ms），PIN 70（172），promote 3 波 34/74/34（103/106/106）。按 `A` 交付路径未复核（最近一次按 `A` 复核为 v1.3.2）。
> **v1.3.6（2026-12-23，已上机 `/eval` 单变量验证）**：`release/nora2-semi-untethered-v1.3.6.zip`（SHA-256 `ddafa4a4…fd0c2073e`，178,881 字节）——v1.3.5 + 读侧批量化 `_G.S2_FAST_READ = true`（`rt.str_all_equal` 字符串判毒；`read_fs_address_bytes` 单次 rd；`scan_diff` 0x40000 大块读；`inspect_fsp_identity_targets` 纯 `string.find` + 内联 u64 预过滤；`domain_entries` 0x4000 整表读；只改读路径，候选集合与日志行不变）。离线门禁全过；真机 `/eval` 单变量一轮（`port/build/eval_fastread.py`，设备上传 `s2_rt.lua` 48,740 B + `s2_promote.lua` 46,961 B + `s2_scan.lua` 39,064 B + `s2_kh_ro.lua` 106,798 B，干净 boot `REGIME GATE level=0x4000`）：3 次 attempt（前两次 `changedBlocks=0` 盲搜 → RETIRE，与 v1.3.5 轮 1 同型），第 3 次 → READY（`Total=49718ms`，含 2 次失败 attempt）；`TIMING[#3] Promote=6763ms`（v1.3.5 8229 ms，−17.8%：disc 2252→1722 −23.5%、qual 5975→5038 −15.7%），`AttemptTotal` 16993 → 15400 ms（−9.4%）；失败 attempt 的 disc 2256/2261 → 1673/1658 ms（−26%）；`ro_takeover` 11296 vs 11154 ms（噪声）。按 `A` 交付路径未复核（最近一次按 `A` 复核为 v1.3.2）。
> **v1.3.5（2026-12-23，已上机 `/eval` 单变量验证）**：`release/nora2-semi-untethered-v1.3.5.zip`（SHA-256 `e0e8c6f3…835a2f7`，176,935 字节）——v1.3.4 + IPC 快路径 `_G.S2_IPC_FAST = true`（`s2_rt.rt.wr` 缓存 `N.str_addr(s)`、`s2_fshlp.fs.send_packet` 在 Lua 侧补零到 0x200 后单次 `rt.wr`，每包少 1–2 个 ROP 往返，IPC 字节不变）。离线门禁全过；真机 `/eval` 单变量两轮（`port/build/eval_ipcfast.py`，设备上传 `s2_rt.lua`+`s2_fshlp.lua`，干净 boot `REGIME GATE level=0x4000`）：20:19 轮 3 次 attempt → READY（`Total=52328ms`），20:23 确认轮 1 次 attempt 直接 → READY（`Total=28191ms`）；`AttemptTotal` 21354 → 17082 / 16993 ms（−20.0% / −20.4%），alias 单波 ≈955–967 ms（v1.3.4 ≈1184），`ro_takeover` 12665 → 11136 / 11154 ms，40 波全部安全 join。按 `A` 交付路径未复核（最近一次按 `A` 复核为 v1.3.2）。
> **v1.3.4（2026-12-23，已上机 `/eval` 单变量验证）**：`release/nora2-semi-untethered-v1.3.4.zip`（SHA-256 `e085e62d…daa6913`，177,522 字节）——v1.3.3 + `exploita.lua` 新增 `_G.S2_FIRST_WAVE_SETTLE_MS = 0`（关掉 `s2_race.execute_wave` 每波开头的 500 ms `rt.wait_ms`；PIN + 7 alias + 3 promote = 11 波/attempt）。离线门禁全过；真机 `/eval` 单变量两轮（`port/build/eval_settle.py`，设备引擎保持 v1.3.3，干净 boot `REGIME GATE level=0x4000`）：19:45 轮 4 次 attempt → READY（`Total=76250ms`，attempt 2 `short` 安全恢复后升 config=2 命中），19:52 确认轮 2 次 attempt 均 hit → READY（`Total=48688ms`）；两轮累计 6 次 attempt 5 hit / 1 short，59 波全部安全 join。每波 `xs c=` 617–661 → 115–128，9 波 hit attempt `AttemptTotal` 19212 → 14529 ms（−4683），11 波成功路径波合计 −5521 ms，同口径单 attempt −4784 console ≈ −3.0 s 墙钟。按 `A` 交付路径未复核（最近一次按 `A` 复核为 v1.3.2）。
> **v1.3.3（2026-12-23，已上机 `/eval` 验证）**：`release/nora2-semi-untethered-v1.3.3.zip`（SHA-256 `9c47b6fa…ec3c1dd`，177,300 字节）——v1.3.2 + 5 处提速（`s2_rt.lua` 线程缓冲池、`s2_race.lua` reset 单次 `wr`、`s2_kh_ro.lua` launch loop 复用 walk / drain-to-quiet / `bs.settle500` 轮询、`S2_EW_DIAG=false`、STOP 文案前缀）+ `hen_settle` 探针 P2 修复（仅 `lfPhase >= 10` 时 retire 等待 500 ms，否则 2000 ms）。离线门禁全过；真机 `/eval` 单轮（干净 boot `REGIME GATE level=0x4000`）：attempt 1–4 hit 但 discovery 0 候选（盲搜），attempt 5 `PROMOTE MATCH` → `PROMOTION all 3 objects verified with PID=1` → READY，`Total=117695ms`（5 attempts）；同口径单 attempt ≈ 39.0 s（v1.3.2 42.5 s，−8.3%：`retire_wait` 2005→506 ms、`bs.settle500` 508→8 ms、`launch.loop` 4080→3540 ms、11-worker 单波 1825→1700 ms、`ro_takeover` 15438→12929 ms）。按 `A` 交付路径未复核（最近一次按 `A` 复核为 v1.3.2，下条）。
> **v1.3.2 存档包（2026-12-21）**：Switch 2（Ounce）实机、*Nora 2 Demo* `010012900d38a000`、microSD 上的 **kaiHEN 20261219.1**（[`SeanHeuc/kaihen` release 20261219.1](https://github.com/SeanHeuc/kaihen/releases/tag/20261219.1)）、`release/nora2-semi-untethered-v1.3.2.zip` 存档包（`exploita.lua` 默认开启 Phase 2 确定性波引擎开关 `S2_DET_WAVE` / `S2_SHOT_LOOP` / `S2_SHOT_RUNG=1` / `S2_REGIME_GATE` 与 `S2_GROOM_ROUNDS=1`；`s2_main.lua` 新增 SD 日志 512 KiB 上限 + 单代轮转 `.1`）。按 `A` 交付路径的最近一次真机复核为 v1.3.2（2026-12-21 20:42/20:43：按 `A` → READY → HOME → 关闭 Nora 2 → 按住 `R` → hbmenu；默认 512 KiB 上限，无 PC/HTTP）；v1.3.1 的 `S2_GROOM_ROUNDS=1` 已在 `/eval` 单变量轮验证（19:55 / 19:58 READY）；v1.3.2 的 SD 日志上限 + 单代轮转已在 `/eval` 单变量轮验证（2026-12-21 20:39，`_G.S2_LOG_MAX_BYTES=4096`：干净 boot `level=0x4000` → attempt 1 一次 READY，`Total=42533ms`；旧累积日志轮转为 `nora2_run.log.1` 594,528 B，新 `nora2_run.log` 12,903 B）。真机记录见 `docs/CHANGELOG.md` 与 `docs/TESTING.md`。其他 kaiHEN 版本与固件未验证。

---

## 特性

- **真正半免卡（semi-untethered）**：18 个 Lua 5.1 模块 + 入口全部在 `save:/` 中。一次性导入存档包之后，只需打开 *Nora 2 Demo*，在启动菜单按 **`A`**。
- **零 TCP 往返**：不再依赖 PC 经 Wi-Fi 发 RPC，而是用主机内 13 个 worker 线程的 ROP 帧执行（`pthread` + `longjmp` 帧切换）与 RAM 帧快照，在主机上跑完 `fsp-srv` 竞态。
- **混合堆整理与缓存提升**：`CivSwitchFS` 风格的 neighor 释放/句柄关闭 + signed-cache 计划 + `0x4000` 缓存块 pinning，最后经 metadata anchor 校验把 `fsp-srv` 提升到 PID=1 并保留 endpoint。
- **加速 promote（v1.1.0）**：跳过恒失败的 `0x28000` 桶周期探测（4 波）与 discovery 后的 alias 重装（6 波，读回校验不符时自动回退原路径），按 `A` → `READY` 实测 **51.7 秒**（单次 attempt 命中；v1.0.0 约 80–98 秒）。
- **Phase 2 确定性波引擎（v1.3.0 起默认开启）**：`s2_aim.lua` / `s2_det.lua` 移植了 CivSwitchFS 1.7.0 的确定性 shot（pin mini 波、class-2 burst 页、readback 裁决、shot loop）与 regime gate；`exploita.lua`（及备用入口 `exploita2.lua` / `core2.lua`）的 delivery 配置块开启 `_G.S2_DET_WAVE` / `_G.S2_SHOT_LOOP` / `_G.S2_SHOT_RUNG=1` / `_G.S2_REGIME_GATE`——把开关清掉即回到 v1.1.0 行为；真机验证记录见 `docs/TESTING.md` 与 `docs/CHANGELOG.md`。
- **discovery 盲搜提速（v1.3.1）**：delivery 配置块新增 `_G.S2_GROOM_ROUNDS = 1`（`s2_promote.lua` 既有开关，默认 3）。discovery 的 `combined-1` / `combined-2` 两轮在 2026-12-21 日志的 44 次执行中从未产生 changed block，候选全部来自 `combined-0`；设为 1 后盲搜（0 候选）只跑 `initial-release` + `combined-0` 两个 snapshot（`disc` ≈ 2.6 s，原 ≈ 6.8 s，每次盲搜省 ~4.2 s）；成功路径行为不变。
- **SD 日志上限与轮转（v1.3.2）**：`s2_main.lua` 的 SD 日志写入（`sdmc:/kaihen/nora2_run.log`）加 512 KiB 上限（`_G.S2_LOG_MAX_BYTES` 可覆盖，`<= 0` 或 `false` 关闭）：下次追加会超过上限时，当前文件改名为 `nora2_run.log.1`（单代备份），新文件从偏移 0 写起；轮转任一步失败自动回退为继续追加。总占用恒定 ≤ 约 1 MiB + 一次运行，不再无限增长。
- **每波 settle 关闭（v1.3.4）**：`exploita.lua` delivery 配置块新增 `_G.S2_FIRST_WAVE_SETTLE_MS = 0`——`s2_race.execute_wave` 每波开头原本固定 `rt.wait_ms(FIRST_WAVE_SETTLE_MS)`（缺省 500 ms，PIN + 7 alias + 3 promote = 11 波/attempt，约 5.5 s）；`s2_race.lua` 的缺省仍为 500 ms（非交付路径不变），`0` 在 Lua 中为真值，置 0 即跳过等待。真机 `/eval` 单变量两轮（2026-12-23，6 次 attempt 5 hit / 1 short，均 READY）验证：单波省 ~500 ms，9 波 hit attempt `AttemptTotal` 19212 → 14529 ms，11 波成功路径 −5521 ms。
- **IPC 快路径（v1.3.5）**：`exploita.lua` delivery 配置块新增 `_G.S2_IPC_FAST = true`（默认关闭）。`fs.send_packet` 每次发包 5 个原生 ROP 往返（`rt.memset(0x200)` + `N.str_addr` + `MEMCPY` + `rt.send_ipc` + `rt.rd`，≈6.8 ms/包）→ 在 Lua 侧把 256 B 包补零到 0x200 后单次 `rt.wr`（最终 0x200 字节与 `memset+wr` 逐字节相同），`rt.wr` 再按字符串内容缓存 `N.str_addr(s)+0x18`（上限 2048 条 / 256 KiB / 单条 ≤ 16 KiB；Lua 5.1 字符串不可变、GC 不搬移），重复包降到 3 个往返。IPC 序列/内容与游戏堆分配几何不变；真机 `/eval` 单变量两轮（2026-12-23）验证：单 attempt −20%（`AttemptTotal` 21354 → 17082 / 16993 ms），alias 单波 ≈955–967 ms、`g` 段（`open_reservation_group` 59 包组 + reset/configure 缓存命中）−~175 ms/波、`launch.loop`/`launch.drain` 各 −~0.5 s。
- **读侧批量化（v1.3.6）**：`exploita.lua` delivery 配置块新增 `_G.S2_FAST_READ = true`（默认关闭）。`rt.str_all_equal` 用缓存的 0xA5 填充串做一次字符串比较判毒（`read_fs_address_bytes` / inspect 捕获块各从 4 KiB 分块扫描改为 1 次 `rt.rd` + 字符串比较）；`scan_diff` 以 0x40000 大块读前后缓冲、仅块不同时再切片走原 `scan_block`；`inspect_fsp_identity_targets` 的 owner 尾/数组头用 `string.find` 纯查找、domain 候选用内联 u64 预过滤；`domain_entries` 一次读 0x4000 域表逐行 `str_sub`（环外节点回退 `read_fs`）。只改读路径（IPC 次数减少，字节/候选/日志不变）；离线等价测试 `tools/test_fast_read.lua` 6 项；真机 `/eval` 单变量一轮验证：Promote 8229 → 6763 ms（−17.8%）、`AttemptTotal` 16993 → 15400 ms（−9.4%）。
- **波后读批量化（v1.3.7）**：`exploita.lua` delivery 配置块新增 `_G.S2_WAVE_READ_BATCH = true`（引擎缺省关闭）。`s2_race.new_logical_reader` 在每个 worker 的波 join 后只发一次 `rt.rd(worker.base + worker.proof.resultsOffset, (nativeCalls + 2) * 8)` 缓存整块结果，之后按 `proof.logicalResultIndices` 切片解码（SENTINEL → nil、缺失逻辑索引 → nil，与 `read_logical_result` 同值）；`s2_wave.analyze_wave` 的 10 处、`s2_det.analyze_pin_wave` 的 8 处后 join 查询改走缓存，`roleDoneFlags` 的 11 次 `rd_u8` 合并为 1 次 `rt.rd(max_rid + 1)`；`execute_wave` 波内实时轮询保持逐次读。每波约少 38 次 call_deep（analyze ≈102 → ≈51 ms）；离线等价测试 `tools/test_wave_read_batch.lua`；真机 `/eval` 单变量一轮验证：attempt 1 直接 READY，`AttemptTotal` 15400 → 14758 ms（−4.2%），`Total=25724ms`。
- **Stage C 读批量化（v1.3.8）**：`exploita.lua` delivery 配置块新增 `_G.S2_KH_READ_FAST = true`（引擎缺省关闭）。`s2_kaihen.lua` 把 endpoint 存储层抽为 `M._endpoint_layer`：指针变化的 `read_fs` 原本 3 次存储 IPC（写指针 + 读 0x30 描述符校验 + 读 0x4000 数据）→ 2 次（写指针 + 一次 `ipc_storage_read(dataEntryOffset, head_len + len)` 合并读，`head_len = dataOffset - dataEntryOffset = 0x3F70`，在同一缓冲上执行完全相同的三条断言），指针未变仍 1 IPC，写入路径不变，`arm_endpoint` 首次 owner 读 7 → 6 IPC；`s2_kh_ro.lua` 的 gate 状态读在 `row_off >= 0x668` 且 `row_off + 0x88 <= 0x4000` 时把 selections（`0x668`）与 session 行（`0x88`）合并为一次读（否则回退两次读），请求头一次 `read_fs(request_addr, 0x100)` 并在成功路径复用为请求体；`gate.step` 每步 29 → 17 IPC（回退时 21）。离线等价测试 `tools/test_kh_read_fast.lua` 4 段（含 6 种断言故障文本一致、窗口边界 0x3650/0x3651）；真机 `/eval` 单变量一轮验证：`ro_takeover` 10920 → 8839 ms（−19.1%），`launch.drain` 251 → 178 ms/步，gate 核心 −1836 ms，单次命中 ≈23.3 s。
- **Stage C 带真实 FS worker 句柄**：在主机内完成 SD 清单校验、notifier、`pm:shell`/`pm:dmnt`、Loader root 克隆、donor 暂存、gate 交换（Park/Mount/Exchange/Restore）、RO 接管、`LoadNRO` 引导 `bootstrap.bin`、bootstrap 参数装配（7 个真实 FS API worker 的 KThread 句柄）与 retire。
- **进程内自动重试**：单次按 A 最多自动尝试 10 轮（每轮换一个 alias 桶起点），无需重启游戏。
- **硬件故障恢复模式**：从不修改原版受保护文件（`save:/core.lua`、`save:/inject.iet`、`save:/inject.lua`、`save:/http.lua`、`save:/proggy.ttf`、三个 `.dat`）。启动时按住 **`-`（Minus）** 再按 **`Y`** 永远回到原版 HTTP 服务器（8080）。
- **不破坏正常游戏**：`READY` 后按住 **`R`** 启动任意游戏 → 进入 **hbmenu**；不按 `R` 直接启动 → 正常进入游戏。
- **自动遥测**：每次成功跑到 `READY` 的运行的阶段耗时与日志会追加到 microSD 卡 `sdmc:/kaihen/nora2_run.log`（v1.3.2 起 512 KiB 上限 + 单代轮转 `nora2_run.log.1`）。

---

## 验证结果（v1.3.8 / v1.3.7 / v1.3.6 / v1.3.5 / v1.3.4 / v1.3.3 / v1.3.2 / v1.3.1 / v1.3.0 / v1.2.0 / v1.1.0）

| 验收项 | 结果 |
| --- | --- |
| 干净启动 → 启动菜单**按 `A`**（无 PC、无 HTTP）→ 帧运行器跑完整条链 → `=== READY! Close Nora 2 and hold R while launching a game ===` | ✅ 2026-12-20 R32（v1.1.0，`Total=51739ms`，attempt 1 命中）；✅ v1.2.0 15:15 与 v1.3.0（Phase 2 开启）15:26 按 `A` 交付路径复核到 READY（Total 未记录）；✅ v1.3.2（含 v1.3.1 `S2_GROOM_ROUNDS=1` + 默认 512 KiB 日志上限）2026-12-21 20:42 按 `A` 交付路径复核到 READY（Total 未记录）；✅ 2026-12-19 第 18 轮（v1.0.0） |
| `READY` → HOME → 关闭 *Nora 2* → **按住 `R`** 启动游戏 → 进入 hbmenu | ✅ 2026-12-20 R32 复核；✅ v1.2.0 15:16 与 v1.3.0 15:27 复核；✅ v1.3.2 2026-12-21 20:43 复核；✅ 第 16 / 18 轮 |
| `READY` → HOME → 关闭 *Nora 2* → **不按 `R`** 启动游戏 → 正常进入游戏 | ✅ 第 17 轮（v1.1.0 未改该路径） |
| PC 驱动（`boot_watch.py`，经 `/eval`）完整链通过 | ✅ 第 8 / 16 轮；✅ 2026-12-20 R28–R31（`bootstrap record: op=10 result=0x0 …` → `=== HEN IS RUNNING ===` → `=== READY! ===`）；✅ 13:56（v1.2.0 默认路径，`Total=66667ms`）与 12:59（Phase 2.5 开关全开，`Total=41914ms`）；✅ 2026-12-21 `S2_GROOM_ROUNDS=1` 单变量轮：19:55 一次 READY（`Total=47928ms`）、19:58 盲搜 + replay → READY（`Total=66614ms`，盲搜 `disc=2617ms`，默认均值 6780 ms）；✅ 2026-12-21 20:39 v1.3.2 日志轮转轮（`_G.S2_LOG_MAX_BYTES=4096`，干净 boot `level=0x4000`，attempt 1 一次 READY，`Total=42533ms`） |
| SD 日志上限与轮转（v1.3.2） | ✅ 2026-12-21 20:39 `/eval` 单变量轮（`_G.S2_LOG_MAX_BYTES=4096`）：旧累积日志 594,528 B 轮转为 `nora2_run.log.1`，新 `nora2_run.log` 12,903 B 从 0 写起（SD 探针 `SDLOG` 行）；离线单测 `test_log_rotation.lua` 20 项；默认 512 KiB 上限按 `A` 交付路径 2026-12-21 20:42/20:43 复核：按 `A` → READY → 按住 `R` → hbmenu（本轮未触发轮转，普通追加） |
| 每波 settle 关闭（v1.3.4） | ✅ 2026-12-23 `/eval` 单变量两轮（`_G.S2_FIRST_WAVE_SETTLE_MS=0`，设备引擎 v1.3.3，干净 boot `level=0x4000`）：19:45 轮 4 次 attempt → READY（`Total=76250ms`，1 次 `short` 安全恢复后升 config=2 命中），19:52 确认轮 2 次 attempt → READY（`Total=48688ms`）；每波 `xs c=` 617–661 → 115–128，9 波 hit attempt `AttemptTotal` 19212 → 14529 ms；离线断言 `verify_nora_offline.lua`（`exploita.lua` 赋值在 `require "s2_main"` 之前、`s2_race.lua` 缺省 500 ms 不变） |
| IPC 快路径（v1.3.5） | ✅ 2026-12-23 `/eval` 单变量两轮（`_G.S2_IPC_FAST=true` + v1.3.4 settle=0，设备上传 `s2_rt.lua` 47,491 B + `s2_fshlp.lua` 27,461 B，干净 boot `level=0x4000`）：20:19 轮 3 次 attempt → READY（`Total=52328ms`，`TIMING[#3] AttemptTotal=17082ms`），20:23 确认轮 1 次 attempt → READY（`Total=28191ms`，`TIMING[#1] AttemptTotal=16993ms`）；v1.3.4 round 2 成功 attempt 21354 ms（−20.0% / −20.4%）；alias 单波 `ms=955–967(d=131–142 g=327–332 w=391–394 a=102)`（v1.3.4 `1184(d=157 g=505 w=412 a=106)`），`ro_takeover` 12665 → 11136/11154；40 波全部 `created=11/11`（PIN 3/3）`joined safe=true`；离线断言 `verify_nora_offline.lua`（5 条：两处门控、`P.packet` 256 B、补零等价、`exploita.lua` 赋值位置） |
| 读侧批量化（v1.3.6） | ✅ 2026-12-23 `/eval` 单变量一轮（`_G.S2_FAST_READ=true` + v1.3.5 开关，设备上传 `s2_rt.lua` 48,740 B + `s2_promote.lua` 46,961 B + `s2_scan.lua` 39,064 B + `s2_kh_ro.lua` 106,798 B，干净 boot `level=0x4000`）：3 次 attempt（1/2 `changedBlocks=0` 盲搜 → RETIRE，与 v1.3.5 轮 1 同型），第 3 次 → READY（`Total=49718ms`，`TIMING[#3] AttemptTotal=15400ms`，`Prep=749 Race=7769 Promote=6763`）；vs v1.3.5 round 2 成功 attempt 16993 ms（`Promote=8229`，disc=2252 qual=5975）：Promote −17.8%（disc −23.5%、qual −15.7%），`AttemptTotal` −9.4%；失败 attempt disc 2256/2261 → 1673/1658 ms；`ro_takeover` 11296 vs 11154 ms（噪声）；离线 `verify_nora_offline.lua`（8 条新断言）+ `test_fast_read.lua` 6 项等价 PASS |
| 波后读批量化（v1.3.7） | ✅ 2026-12-23 `/eval` 单变量一轮（`_G.S2_WAVE_READ_BATCH=true` + v1.3.6 开关，设备上传 `s2_det.lua` 51,092 B + `s2_race.lua` 54,785 B + `s2_wave.lua` 65,543 B，干净 boot `level=0x4000`）：attempt 1 直接 → READY（`Total=25724ms`，`TIMING[#1] Prep=900 Race=7384 Promote=6391 AttemptTotal=14758ms`，`disc=1687 qual=4702`）；vs v1.3.6 attempt 3 15400 ms：`AttemptTotal` −4.2%（Race −5.0%，Promote −5.5%）；波内 analyze `a`：alias 7 波 70/34/38/71/34/37/73（均值 ≈51 ms，v1.3.6 ≈102 ms），PIN 70（172），promote 3 波 34/74/34（103/106/106）；离线 `verify_nora_offline.lua`（5 条新断言 + `delivery v1.3.7`）+ `test_wave_read_batch.lua` 3 段等价 PASS |
| Stage C 读批量化（v1.3.8） | ✅ 2026-12-24 `/eval` 单变量一轮（`_G.S2_KH_READ_FAST=true` + v1.3.7 开关，设备上传 `s2_kaihen.lua` 53,077 B + `s2_kh_ro.lua` 108,453 B，干净 boot `level=0x4000`；17:43 对照轮因漏传文件设备实际跑 v1.3.7 缺省路径，记为无效）：attempt 1 `DISCOVERY FAIL`（`changedBlocks=0` 盲搜）→ attempt 2 一次 → READY（`Total=34480ms`，`TIMING[#2] Prep=739 Race=7287 Promote=6411 AttemptTotal=14556ms`）；`ro_takeover` 8839 vs 10920 / 同日对照 11244 ms（−19.1% / −21.4%）；T2C vs 对照：`launch.drain` 3016 → 2137 ms（n=12，251 → 178 ms/步）、`launch.loop` 2824 → 2010 ms（iters=9）、`derive_layout` 577 → 433、`bind_sessions` 211 → 148、`launch.park` 402 → 311、`gate_restore` 176 → 124、`arm_endpoint` 79 → 74，gate 核心 −1836 ms；20 波全部 `waves=1 ok=true`，无重试/STOP；离线 `verify_nora_offline.lua` 148 项（3 条 `kh read fast` + `delivery v1.3.8`）+ `test_kh_read_fast.lua` 4 段等价 PASS |
| 全链耗时（按 `A` 交付路径） | **约 52 秒**（v1.1.0/v1.2.0 默认路径，单次 attempt 命中；R32 `SUMMARY: Prep=975ms Race=24608ms Promote=11439ms ro_takeover=14521ms / Total=51739ms`）；v1.3.0 Phase 2 开启：2.5 轮 `/eval` 同开关组合 `Total=41914ms`（`Race=14280ms Promote=11307ms ro_takeover=15114ms`，按 `A` 实测到 READY 但 Total 未记录）；v1.0.0 基线约 80–98 秒（`Race≈39.6s Promote≈32.6s ro_takeover≈24.5s` 量级）；v1.3.4 每波 settle 关闭在 `/eval` 单变量轮实测：11 波成功路径波合计 12317 ms（v1.3.3 17838 ms，−5521 ms），9 波 hit attempt `AttemptTotal` 14529 ms（v1.3.3 19212 ms）；v1.3.5 IPC 快路径（+ v1.3.4 settle=0）`/eval` 单变量轮实测：成功 attempt `AttemptTotal` 17082 / 16993 ms（v1.3.4 21354 ms，−20%），单次 attempt 命中 `Total=28191ms`；v1.3.6 读侧批量化（+ v1.3.5 开关）`/eval` 单变量轮实测：成功 attempt `AttemptTotal` 15400 ms（v1.3.5 16993 ms，−9.4%；Promote 8229 → 6763 ms，−17.8%），按 `A` 未复核；v1.3.7 波后读批量化（+ v1.3.6 开关）`/eval` 单变量轮实测：attempt 1 直接 READY，`Total=25724ms`，`AttemptTotal` 14758 ms（v1.3.6 15400 ms，−4.2%），按 `A` 未复核；v1.3.8 Stage C 读批量化（+ v1.3.7 开关）`/eval` 单变量轮实测：attempt 1 盲搜失败 → attempt 2 一次 READY，`Total=34480ms`，`ro_takeover` 10920 → 8839 ms（−19.1%；同日对照 11244 ms → −21.4%），单次命中 ≈23.3 s，按 `A` 未复核 |

> v1.2.0 默认路径（Phase 2 开关全关，发布版 `lua/` 14 文件）已于 2026-12-20 13:56 在实机用 `/eval` `stage_c_full max_attempts=2` 复核：attempt 1 一次 `ok=true`（campaign 6 波 → alias 7+7 波 → discovery 1 候选 → `PROMOTION … PID=1` → `READY`，`Total=66667ms`）。同日 15:15 复核按 `A` 交付路径（帧运行器，无 PC/HTTP）：按 `A` → `READY` → HOME → 关闭 Nora 2 → 按住 `R` 启动 → hbmenu。v1.3.0 起交付入口 `exploita.lua` 默认开启 Phase 2 开关（与 2.5 轮 `/eval` 同组合），按 `A` 交付路径已于 15:26/15:27 复核：按 `A` → `READY` → HOME → 关闭 Nora 2 → 按住 `R` 启动 → hbmenu（屏幕 Total 未记录）。v1.3.2（含 `S2_GROOM_ROUNDS=1` 与默认 512 KiB 日志上限）按 `A` 交付路径已于 2026-12-21 20:42/20:43 复核：按 `A` → `READY` → HOME → 关闭 Nora 2 → 按住 `R` 启动 → hbmenu（屏幕 Total 未记录）。v1.3.4（每波 settle 关闭）目前只有 `/eval` 单变量两轮验证，按 `A` 交付路径未复核。v1.3.5（IPC 快路径）同样只有 `/eval` 单变量两轮验证（成功 attempt `AttemptTotal` −20%），按 `A` 交付路径未复核。v1.3.6（读侧批量化）同样只有 `/eval` 单变量一轮验证（Promote −17.8%、`AttemptTotal` −9.4%），按 `A` 交付路径未复核。v1.3.7（波后读批量化）同样只有 `/eval` 单变量一轮验证（attempt 1 直接 READY，`AttemptTotal` −4.2%），按 `A` 交付路径未复核。v1.3.8（Stage C 读批量化）同样只有 `/eval` 单变量一轮验证（attempt 1 盲搜失败 → attempt 2 READY，`ro_takeover` −19.1%），按 `A` 交付路径未复核。注意：`READY` 之后 kaiHEN 会驻留，下一次测试前须硬关机 15 秒（仅用 HOME 关闭重开会让默认路径卡在 `extent-present` 不晋级）。

> v1.1.0 在 `exploita.lua` 的 delivery 配置块中开启 `S2_SKIP_PERIOD_PROBE` 与 `S2_SKIP_ALIAS_REQUAL`（两处都有读回校验，不符时回退原路径），使 Promote 从 ~31 s 降到 ~11 s、Stage C 从 ~24.5 s 降到 ~14.5 s。Stage B 的竞态仍是概率性的：单次 attempt 不通过时会自动清理并在同一进程内进入下一轮（最多 10 次）；一次失败 attempt 约增加 35–39 秒。

---

## 1. 一次性安装

### Step A — microSD 卡布局

下载 kaiHEN **20261219.1**（[`SeanHeuc/kaihen` releases](https://github.com/SeanHeuc/kaihen/releases/tag/20261219.1)），把 release 的 `sdcard/` 内容解到 microSD 根目录，至少需要：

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
    └── ounceshell/ounceshell.nro      (可选，用于 FTP 取日志等)
```

检查 SD 布局：

```bash
python3 tools/check_kaihen_sd.py /Volumes/<SD_CARD> --strict
```

### Step B — 导入存档包（JKSV）

1. 先用 JKSV 备份 *Nora 2 Demo* 的现有存档（以自身存档为例：JKSV 导出即得同格式的 zip）。
2. 用 JKSV 的**存档恢复**功能导入 [`release/nora2-semi-untethered-v1.3.8.zip`](release/nora2-semi-untethered-v1.3.8.zip)（SHA-256 `9cb8296a…7736ad4a`，181,181 字节；v1.3.8 已上机 `/eval` 单变量验证（2026-12-24），按 `A` 交付路径未复核；上一版为 `release/nora2-semi-untethered-v1.3.7.zip`，179,921 字节）。包内共 25 个文件：游戏原生存档（`save9999.dat`/`saveg.dat`/`system.dat`）、JKSV 元数据（`.nx_save_meta.bin`）、原版 `switch-artemis-launcher` 底包（`inject.iet`/`inject.lua`/`core.lua`/`http.lua`/`proggy.ttf`）、本移植的 16 个 Lua 文件（入口 `exploita.lua`/`inject2.lua`、`fsdirect.lua` 与 13 个 `s2_*` 模块）。
   > 若你的 JKSV 版本只识别目录而非 zip，将 zip 解压到 JKSV 的备份目录下对应标题的文件夹后再恢复即可。
3. 启动 *Nora 2 Demo*，应看到黑底启动菜单：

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

> 也可以通过 HTTP 上传（替代 JKSV 导入）：启动菜单按 **`Y`** 起 HTTP 服务器后，在仓库根目录运行
> `python3 tools/upload_resume.py <SWITCH_IP> --chunk 65536`（见 [`docs/INSTALL.md`](docs/INSTALL.md)）。

### Step C — 日常使用（100% 离线 / 无 PC）

1. 打开 *Nora 2 Demo*，在启动菜单按 **`A`**。
2. 屏幕开始滚动日志（帧运行器逐帧推进整条链）。等待约 **1 分钟**（单次 attempt 命中约 52 秒）：
   - 成功：屏幕出现
     ```text
     === READY! Close Nora 2 and hold R while launching a game ===
     ```
   - 单轮竞态未命中时会在进程内自动进入下一轮（最多 10 轮），屏幕会显示 `======== ATTEMPT n/10 ========`、`TIMING[#n] …` 等。
3. 按 **`HOME`** → **关闭 *Nora 2 Demo***。
4. **按住 `R`** 的同时启动任意已装游戏 → 进入 **hbmenu**（新启动的 *Nora 2 Demo* 本身也一样）。
5. 若此时**不按 `R`** 启动游戏，则正常进入游戏。

---

## 2. 失败处理与恢复

- **按屏幕提示为准**。出现以下提示时，**不要**从 HOME 菜单关闭游戏、不要用普通软件重启，请**长按电源键 15 秒硬关机**：
  - `STOP: retry unsafe! DO NOT close game; hold Power 15s to power off`
  - `STOP: max attempts (10)! DO NOT close game; hold Power 15s to power off`
  - `STOP: Stage C failed! DO NOT close game; hold Power 15s to power off`
  - `STOP: promoted but Stage C did not complete! DO NOT close game; hold Power 15s to power off`
  - 或整机卡死、画面无响应。
- **只是进程内卡住**（主机还能 ping 通，但 8080 超时/画面停住）：先按 `HOME` 回主界面并关闭游戏，再重新打开。
- **恢复模式**：启动 *Nora 2 Demo* 时按住 **`-`（Minus）** 再按 **`Y`**，会跳过更新脚本，启动原版 HTTP 服务器（8080），用于重新上传/诊断。
- HTTP `/eval` 连接重置后：重开游戏按 `Y` 即可继续（`upload_resume.py` 支持断点续传）。

完整故障速查表见 [`docs/INSTALL.md`](docs/INSTALL.md#故障速查)。

---

## 3. 诊断日志

- 跑到 `READY` 的每次运行都会把阶段耗时与日志追加到 **`sdmc:/kaihen/nora2_run.log`**（v1.3.2 起单个文件上限 512 KiB，约最近 15–40 次运行；超过时旧文件轮转为 `nora2_run.log.1`，只保留一代）。
- 取日志：在 hbmenu 里启动 OunceShell 开 FTP（1337）后 `curl -s ftp://<SWITCH_IP>:1337/kaihen/nora2_run.log -o nora2_run.log`，或直接插卡拷贝。
- Y 模式（HTTP）下还可用 `/eval` 读取 `_G.S2_LAST_LOG`（最近一次运行的完整日志数组）。

---

## 4. 仓库结构

> 文档与变更记录中出现的 `port/build/...` 为作者本地开发工作区的测试脚本路径，不在本仓库内。

```text
.
├── README.md
├── LICENSE                         # GNU GPL v2.0（与上游 ns2jb / seedsow-fs-kaihen 兼容）
├── lua/                            # 主机端载荷源码（save:/ 内容）
│   ├── inject2.lua                 # 更新版启动器：菜单、A/B/Y、恢复键
│   ├── exploita.lua                # Slot A 入口：按 A 的交付路径（带 delivery 配置块）
│   ├── exploita2.lua / core2.lua   # 备用入口（同一配置块）
│   ├── fsdirect.lua                # 直调 FileSystemAccessor 的 save 挂载探测
│   ├── s2_prim.lua                 # 64 位算术、HIPC/CMIF 打包、ROP worker 帧构造
│   ├── s2_fs.lua                   # signed-cache 计划、lower-window 计划、候选分组
│   ├── s2_fshlp.lua                # fsp-srv / IFileSystem / IStorage 高层封装
│   ├── s2_rt.lua                   # 主机内存读写、分配跟踪、线程 ROP 帧运行时、SD 文件
│   ├── s2_aim.lua                  # Phase 2 几何数学：aim/dose 阶梯、shot 计划、regime 格式化（v1.3.0 起默认开启）
│   ├── s2_det.lua                  # Phase 2 确定性波辅助：pin mini 波、burst 页、readback、shot loop、regime gate（v1.3.0 起默认开启）
│   ├── s2_race.lua                 # setup、13-worker 波次引擎、控制波/alias/缓存
│   ├── s2_wave.lua                 # 载荷配置、波次分析、campaign 循环、alias 安装
│   ├── s2_scan.lua                 # fsp-srv root domain 表与 retained cache 单遍扫描
│   ├── s2_promote.lua              # neighbor 释放、地址资格化、anchor 校验与提权
│   ├── s2_kaihen.lua               # Stage C：SD 清单、RO 替换、bootstrap NRO、alias retire
│   ├── s2_kh_ro.lua                # Stage C：API worker、donor、gate、RO 启动、bootstrap
│   └── s2_main.lua                 # 多 attempt 编排、帧运行器、sdmc 日志（v1.3.2 上限 + 轮转）
├── tools/
│   ├── upload_resume.py            # HTTP 断点续传上传器（编译门禁 + CommitSaveData）
│   ├── verify_nora.sh              # 离线门禁一键入口
│   ├── verify_nora_offline.lua     # 离线断言（ROP 帧、包格式、关键守卫、交付配置）
│   ├── test_combined_leak.lua      # leak 候选扫描回归
│   ├── test_bootstrap_monitor.lua  # bootstrap 状态机回归
│   ├── test_log_rotation.lua       # SD 日志上限/轮转判定单测（20 项）
│   ├── test_fast_read.lua          # 读侧批量化（v1.3.6）离线等价测试（6 项）
│   ├── test_wave_read_batch.lua    # 波后读批量化（v1.3.7）离线等价测试（3 段）
│   ├── test_kh_read_fast.lua       # Stage C 读批量化（v1.3.8）离线等价测试（4 段）
│   ├── test_s2_aim.lua             # s2_aim 离线单测（175 项）
│   ├── test_s2_det.lua             # s2_det 离线单测（275 项）
│   ├── test_boot_watch.py          # 测试器自测（29 项）
│   ├── boot_watch.py               # PC 端 /eval 测试器（Y 模式）
│   ├── check_ro_takeover.py        # LoadNRO 顺序离线守卫
│   ├── check_kaihen_sd.py          # SD 卡 kaiHEN 布局检查
│   ├── test_upload_checks.py       # 上传器自测
│   └── log_test.py                 # 真机测试日志追加工具
├── release/
│   ├── nora2-semi-untethered-v1.3.8.zip   # 当前版本（已上机 /eval 单变量一轮验证）：可直接 JKSV 导入的存档包（25 文件，181,181 字节）
│   ├── nora2-semi-untethered-v1.3.7.zip   # 上一版（已上机 /eval 单变量一轮验证；保留）
│   ├── nora2-semi-untethered-v1.3.6.zip   # 更早版本（已上机 /eval 单变量一轮验证；保留）
│   ├── nora2-semi-untethered-v1.3.5.zip   # 更早版本（已上机 /eval 单变量两轮验证；保留）
│   ├── nora2-semi-untethered-v1.3.4.zip   # 更早版本（已上机 /eval 单变量两轮验证；保留）
│   ├── nora2-semi-untethered-v1.3.3.zip   # 更早版本（已上机 /eval 验证；保留）
│   ├── nora2-semi-untethered-v1.3.2.zip   # 更早版本（按 `A` 交付路径最近一次完整复核；保留）
│   ├── nora2-semi-untethered-v1.3.1.zip   # 更早版本（保留）
│   ├── nora2-semi-untethered-v1.3.0.zip   # 更早版本（保留）
│   ├── nora2-semi-untethered-v1.2.0.zip   # 更早版本（保留）
│   ├── nora2-semi-untethered-v1.1.0.zip   # 更早版本（保留）
│   └── nora2-semi-untethered-v1.0.0.zip   # 更早版本（保留）
└── docs/
    ├── INSTALL.md                  # 安装、上传、恢复、故障速查
    ├── ARCHITECTURE.md             # 技术细节：整条链的阶段、数据结构与移植要点
    ├── OFFSETS.md                  # Nora 2 偏移表（SDK / main / ROP gadget / 结构）
    ├── TESTING.md                  # 离线门禁、真机用例与验收记录方式
    ├── CHANGELOG.md                # 开发历程（18 轮真机迭代摘要）
    └── CREDITS.md                  # 上游项目、许可与致谢
```

---

## 5. 离线校验（无需主机）

```bash
# 全部 Lua / Python 离线门禁（Lua 5.1 + Python 3）
./tools/verify_nora.sh

# 上传器与本地上传清单
python3 tools/upload_resume.py --check
python3 tools/test_upload_checks.py

# Stage C RO 接管顺序守卫
python3 tools/check_ro_takeover.py

# Python 语法
python3 -m py_compile tools/*.py

# SD 卡检查（插卡到电脑后）
python3 tools/check_kaihen_sd.py /Volumes/<SD_CARD> --strict
```

`verify_nora.sh` 会依次运行 `verify_nora_offline.lua`（语法、CMIF 包格式、ROP worker 帧槽位、关键守卫、入口 delivery 配置）、`test_combined_leak.lua`、`test_bootstrap_monitor.lua` 与 `test_boot_watch.py`（29 项）。

---

## 6. 技术概览

整条链从按 `A` 到 `READY` 分为四个阶段（详细原理、数据结构与移植细节见 [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md)）：

| 阶段 | 内容 | 关键模块 |
| --- | --- | --- |
| 入口 | `inject.iet` → `inject2.lua`（A/B/Y 菜单）→ 按 A → `exploita.lua` → `core.lua`（原版 n2h 原语，`_G.n2h`）→ `require("s2_main")` 自动启动帧运行器 | `inject2.lua` / `exploita.lua` / `s2_main.lua` |
| **Stage A** | setup：打开 `fsp-srv` 会话（root + pin 双会话）、通过 `fsdirect` 从 save 挂载对象链找到借用的 domain 会话、分配与跟踪内存、构建 13 个 worker 的 ROP 帧与门控 | `s2_rt` / `s2_race` / `fsdirect` |
| **Stage B** | 13-worker 竞态波 → canary campaign（positive/abort 控制波翻转）→ alias 7 步安装（5 个桶轮转）→ neighbor 释放与 leak 候选发现 → metadata anchor 校验 → **将 `fsp-srv` 提升到 PID=1 并保留 endpoint** | `s2_race` / `s2_wave` / `s2_promote` / `s2_scan` |
| **Stage C** | SD 清单校验 → notifier 克隆与句柄导出（7 个真实 FS API worker 的 KThread 句柄，`ThreadType+0x1B0`）→ `pm:shell`/`pm:dmnt` → Loader root 克隆 → donor 暂存（`save:/main`、`save:/main.npdm`）→ gate 交换（Park/Mount/Exchange/Restore）→ **RO 接管**（终止旧 RO 进程并启动替换进程）→ `LoadNRO` 引导 `bootstrap.bin` → bootstrap 432 字节参数装配 → HEN 记录 `op=10 result=0x0` → retire → **`=== READY! ===`** | `s2_kaihen` / `s2_kh_ro` |
| **Stage D** | `READY` 后按住 `R` 启动游戏：kaiHEN 在 `ParkGate` 对 7 个 FS worker 调 `svcCancelSynchronization` → 标题切到 01 路径 → `publishHomebrewProgram` → LayeredFS rtld 加载 nx-hbloader → **hbmenu** | kaiHEN（SD 卡） |

**相对 *Seedsow Lullaby* 上游移植的关键改动**

- **偏移全部重标定**：`s2_prim.OFFSETS` 的 SDK / main 键整表换成 Nora 2 值；新增 `G_LOAD_X8_CALL5` / `G_BRANCH_X2` / `G_BLR_X8_KEEP_X0` 三个 ROP gadget；`VCALL8_RESTORE` 改为 `0x001334`（见 [`docs/OFFSETS.md`](docs/OFFSETS.md)）。
- **调用约定差异**：`svc #0x06`（QueryMemory）的返回值解析按 Nora 2 桩实现（只写 32 位）；`svc #0x21/#0x22`（SendSyncRequest）参数顺序 `(buf, size, handle)`；`svc #0x26` 实为 `svcBreak`，Nora 2 SDK 无 GetProcessId 桩（改走 `pm:shell` cmd 12 / `pm:dmnt` cmd 2）。
- **游戏内无原生线程**：`pthread_create` 不会直接可用，13 个 worker 与所有并发都通过 `s2_rt.create_thread_with_frame` 的 ROP 帧 + `longjmp` 帧切换在主机内完成。
- **save 无 CMIF 会话**：Nora 2 的 save 挂载没有可克隆的 CMIF 句柄（`OpenSaveDataFileSystem` 被拒），改用 `fsdirect.lua` 直接读 save 挂载对象链（`FileSystemServiceObjectAdapter` → `CmifProxy<IFileSystem>` → session manager → 借用 domain 会话）。
- **Stage C 布局为真机实测值**：fsp-srv 线程环在 `layout.sdk+0x830`（25 节点 → 按 entry 分组得 7 个 API worker）、`holderVptr = rootVptr - 0x7D78`、`manager+0x410` 的 7×0x110 waiter 布局等（见 [`docs/OFFSETS.md`](docs/OFFSETS.md) 与 `docs/ARCHITECTURE.md`）。
- **FS worker 句柄偏移**：fsp-srv（固件 SDK 布局）的 `ThreadType+0x1B0` 是 kernel handle、`+0x1B8` 是线程 id（与游戏自身 SDK 布局相反）；必须给 bootstrap 传**真实 FS worker 句柄**，否则 HEN 在 R 启动的 ParkGate 阶段取消假 worker 会导致整机冻结。
- **bootstrap 唤醒协议**：`op∈{2,4}` 时由主机（帧运行器）用 notifier 事件按 marker 驱动唤醒，`S2_KH_WAKE_HOLD_MS=1`；`pthreadCreate`/`pthreadJoin` 填真实 SDK 入口，`pthreadTryWait=0`（20261219.1 bootstrap 不调用）。

---

## 7. 致谢、来源与许可

本项目建立在 Switch 2 自制软件社区的工作之上，几乎所有底层思路都来自下列上游项目（完整列表与许可声明见 [`docs/CREDITS.md`](docs/CREDITS.md)）：

- **`ns2jb`** — **pepsipu**、**kurumuz**（`fsp-srv` 漏洞、竞态原语、signed-cache 算术；GPL-2.0）
- **`kaiHEN` & `libounce`** — **kurumuz** / `ouncebrew`（`ro_takeover`、`bootstrap.bin`、`hen`/`game` 载荷、OUN0 工具链）
- **`seedsow-semi-untethered`** — **rushinz**（*Seedsow Lullaby* 的独立 Lua 5.1 移植；本项目移植的来源；GPL-2.0）
- **`CivSwitch`** — **Gezine**；**`CivSwitchFS`** — **Slapah**、**ItsNerisma**（MIT）；**`CivSwitchFS-kaiHEN`** — **s8n**（**aveao**）、**Netfreak25**（MIT）
- **`switch-artemis-launcher`** — **alula**（Artemis Engine Lua 5.1 ROP 引导与 `http.lua` 服务器）
- **`seedsow-fs-kaihen`** — **Malev0**、**manupear**、**McGlowSticks**、**TheCrazy8**
- **kaiHEN 20261219.1 构建** — **SeanHeuc** fork（含 upstream `fbe992f` 等修复）

**LLM 披露**：本移植（Nora 2 偏移重标定、Stage C 适配、调试工具与文档）在开发过程中使用了 LLM 辅助；所有偏移、IPC/ROP 缓冲与最终链均在实机 Switch 2 上验证。

**发布包中的第三方文件**：`release/*.zip` 是 JKSV 存档包，包内原样携带游戏原生存档（`save9999.dat` / `saveg.dat` / `system.dat` / `.nx_save_meta.bin`）、原版 Artemis 启动器底包（`inject.iet` / `inject.lua` / `core.lua` / `http.lua`）与 ProggyCleanTT 字体（`proggy.ttf`，Tristan Grimmer，MIT）——权利归各自作者 / 权利方所有，本项目不主张权利，详见 [`docs/CREDITS.md`](docs/CREDITS.md)。本项目不包含游戏本体或 kaiHEN 二进制。

基于 **GPL v2.0** 许可发布（见 [`LICENSE`](LICENSE)，与上游 `ns2jb`、`seedsow-fs-kaihen`、`seedsow-semi-untethered` 兼容）。
