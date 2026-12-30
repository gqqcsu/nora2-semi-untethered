# 更新日志（CHANGELOG）

## v1.3.8 — 2026-12-24

Stage C 读批量化 `_G.S2_KH_READ_FAST = true`（相对 v1.3.7 只改 3 个 zip 成员：`exploita.lua`、`s2_kaihen.lua`、`s2_kh_ro.lua`；其余 22 个成员逐字节相同）。Stage C 的 endpoint 存储访问每步约 29 次 IPC（`gate.step` 主循环 12 轮 × 约 25 ms sleep + 7 次 `SVC_CANCEL_SYNC` call_deep），本版只把**读路径**的多次存储 IPC 合并为单次，所有断言、写入序列、波时序与缺省路径不变（标志未设置时走原路径，默认关闭）。

- `lua/s2_kaihen.lua`：把 endpoint 存储层从 `M.run_kaihen` 抽出为模块级 `M._endpoint_layer(ctx, fs, rt, arena_alloc, log_fn)`（导出供离线测试；`run_kaihen` 改为调用它取 `ep` / `read_fs` / `write_fs` / `write_fs_unverified` / `compare_write_fs` / `arm_endpoint`）。`_G.S2_KH_READ_FAST == true` 且 `dataOffset > dataEntryOffset` 时额外分配合并缓冲 `ep_combined_buf = arena_alloc((dataOffset - dataEntryOffset) + 0x4000)`（Nora 2 几何下 `head_len = 0x4000 - 0x90 = 0x3F70`，合计 0x7F70，由 arena 对齐）；新增 `pointer_and_read(addr, len)`：写指针（`ep_storage_write(dataEntryOffset + 0x20, t8)`）后发一次 `fs.ipc_storage_read(candidateHandle, dataEntryOffset, head_len + len, ep_combined_buf)`，在同一缓冲上执行与 `set_pointer` 完全相同的三条断言（`P.u64(entry_s,0) == dataOffset`、`P.u64(entry_s,8) == 0x4000`、`str_byte(entry_s,0x11) == 1`、`str_sub(entry_s,0x21,0x28) == t8`），再返回 `rt.rd(ep_combined_buf + head_len, len)`——指针变化的 `read_fs` 由 3 IPC（指针写 + 0x30 描述符读 + 0x4000 数据读）降为 2 IPC。指针未变的 `read_fs` 仍走 `set_pointer`（no-op）+ 数据读（1 IPC）；`write_fs` / `write_fs_unverified` / `compare_write_fs` 写入路径逐字节不变（`compare_write_fs` 因内含两次 `read_fs` 自动少 1 IPC）；`arm_endpoint` 首次 owner 读在 `ep.owner ~= ep.pointer` 时走 `pointer_and_read(ep.owner, 0x78)`（7 → 6 IPC）。跨 0x4000 块边界的读逐块处理，每块重新校验描述符。
- `lua/s2_kh_ro.lua`：新增 `gate_parse_selections(b)`（7 个 slot，步长 0x110）、`gate_parse_inspect(b)`（`parent`/`state`/`receiveResult`）、`gate_read_state(read_fs, row_address, waiters)`（`sel_base = waiters[1] + 0x10`，`sel_len = 6*0x110 + 8 = 0x668`，`row_off = row_address - sel_base`；标志开启且 `row_off >= sel_len` 且 `row_off + 0x88 <= 0x4000` 时用一次 `read_fs(sel_base, row_off + 0x88)` 同时取 selections 与 session 行，否则回退原来的两次读）、`gate_read_request(read_fs, request_addr)`（标志开启时一次 `read_fs(request_addr, 0x100)` 返回 `(hdr, b)`，`b` 在成功路径直接复用为 `req_bytes`，省掉原来 4 字节头读之后的那次 0x100 请求体读；缺省路径仍读 4 字节头、成功路径再读 0x100），并导出 `R._gate_read_state` / `R._gate_read_request` 供测试。`g.step` 每步 29 → 17 IPC（窗口不满足几何时 21 IPC；状态读 2→1、请求头 1、成功路径请求体 1→0、其余不变）。
- `lua/exploita.lua`：delivery 配置块在 `_G.S2_WAVE_READ_BATCH = true` 之后新增 `_G.S2_KH_READ_FAST = true`（4,554 → 5,372 B）。
- `tools/test_kh_read_fast.lua`（新，已接入 `tools/verify_nora.sh`）：4 段离线等价测试——(1) `ENDPOINT_LAYER_EQUIV_TEST_PASS`：默认 / 快路径逐字节一致且 IPC 计数符合预期（默认 arm 7 / same 1 / newptr 3 / multi 6 / multi2 6 / write_fs 4 / read_scratch 1 / write_unverified 3 / read_scratch2 1 / compare_write 6 / read_scratch3 1 / big 6；快路径 arm 6 / same 1 / newptr 2 / multi 4 / multi2 4 / write_fs 4 / read_scratch 1 / write_unverified 3 / read_scratch2 1 / compare_write 5 / read_scratch3 1 / big 4）；(2) `ENDPOINT_LAYER_ERROR_TEST_PASS`：6 种故障模式（描述符字段变、指针回读不符、读写 transport/error 失败等）两种模式抛出相同 `KH: ...` 断言文本；(3) `GATE_READ_STATE_EQUIV_TEST_PASS`：7 种几何（含边界 `off=0x3650` 窗口内合并读 0x4000 字节、`off=0x3651` 回退两次读、行在 selections 之前回退等）两路径返回相同的 selections/inspect；(4) `GATE_READ_REQUEST_EQUIV_TEST_PASS`：4 个头字（0x12345678 / 0xFFFFFFFF / 0 / 0x80000001）下头字一致且快路径返回完整 0x100 块。变异测试（`pointer_and_read` 偏移 +1、gate `str_sub` 偏移 +1 → 立即 FAIL）确认测试灵敏度。
- `tools/verify_nora_offline.lua`：新增 3 条 `kh read fast` 断言（endpoint layer 抽出且门控于 `S2_KH_READ_FAST`、缺省 `set_pointer` 路径不变、gate 读辅助门控于 `S2_KH_READ_FAST`）+ 1 条交付断言 `delivery v1.3.8: exploita.lua enables kh read fast`（`_G.S2_KH_READ_FAST = true` 在 `require "s2_main"` 之前、`_G.S2_WAVE_READ_BATCH = true` 之后且只出现一次）；共 148 项 OK。

### 交付物

- `release/nora2-semi-untethered-v1.3.8.zip`（JKSV 存档包，25 文件，181,181 字节，SHA-256 `9cb8296a79f6788d5d36ae8255975adc68c4d1fa409eabcb0fd1d73d7736ad4a`）——相对 v1.3.7 仅 `exploita.lua`（4,554 → 5,372 B）、`s2_kaihen.lua`（50,441 → 53,077 B）、`s2_kh_ro.lua`（106,798 → 108,453 B）变化，其余 22 个成员逐字节相同；成员顺序与 v1.3.7 相同，时间戳统一为打包时刻 2026-12-24 17:49:20（`create_system=0` / `ext_attr=0x01800000` / deflate）。
- `lua/`：上述 3 个文件；`tools/test_kh_read_fast.lua`、`tools/verify_nora_offline.lua`、`tools/verify_nora.sh`；文档更新（CHANGELOG / README / INSTALL / TESTING / ARCHITECTURE）。

### 验证

- 离线门禁全过：`luac5.1 -p`（`exploita.lua`、`s2_kaihen.lua`、`s2_kh_ro.lua`、`verify_nora_offline.lua` 与 zip 内 19 个 lua）；`tools/verify_nora.sh` exit 0（`verify_nora_offline.lua` 148 项 OK 含 3 条 `kh read fast` + `delivery v1.3.8`、`test_s2_aim` 175、`test_s2_det` 275、`test_combined_leak`、`test_fast_read` 6 项 PASS、`test_wave_read_batch` 3 段 PASS、`test_kh_read_fast` 4 段 PASS、`test_bootstrap_monitor`、`test_log_rotation` 20、`test_boot_watch.py` 29）；`upload_resume.py --check` 14 文件、`test_upload_checks.py`、`check_ro_takeover.py`、`py_compile`；解包 v1.3.8 zip 叠加 `lua/` 后再跑 `verify_nora_offline.lua` → 148 项 OK `ALL OFFLINE CHECKS PASSED`。
- 真机单变量验证（2026-12-24，Y 模式 `/eval`，脚本 `port/build/eval_khread.py`：`eval_wavebatch.build(10)` 脚本 + **仅多一行** `_G.S2_KH_READ_FAST = true`（+147 B）；`build()` 断言去掉该行后与 v1.3.7 脚本逐字节一致；设备上传 `s2_kaihen.lua` 53,077 B（sha256 `64f4817f…`）+ `s2_kh_ro.lua` 108,453 B（`b56faaa6…`），`upload_resume.py --chunk 65536` `COMMIT rc=0x0`，回读尺寸一致；`exploita.lua` 保持 v1.3.3 2,218 B 未动；设备上其余引擎模块即 v1.3.7 版本）。硬关机 15 s 后重开、fresh Y 模式、干净 boot（`REGIME GATE level=0x4000`）：
  - 无效轮（17:43，raw `raw_logs/20261224-174348-060076-khread.txt`）：上传遗漏，设备仍跑 v1.3.7 的 `s2_kaihen.lua` 50,441 B / `s2_kh_ro.lua` 106,798 B，标志被忽略 → 即 v1.3.7 缺省路径：attempt 1 一次 READY（`Total=25966ms`，`TIMING[#1] Prep=863 Race=7313 Promote=6362 AttemptTotal=14660ms`，`ro_takeover=11244ms`，`launch.drain` 3016 ms / 251 ms/步 = 旧 29 IPC 路径）。该轮不计入候选验证，仅作同日对照基线。
  - 17:46 有效轮（traced ≈22 s 无 stall，trace 596 行，raw `raw_logs/20261224-174624-738384-khread.txt` 245 行，trace `raw_logs/20261224-174602-852433-khread-trace.txt`）：attempt 1 `DISCOVERY FAIL: no pointer candidates`（`changedBlocks=0` 盲搜已知概率失败，未进 Stage C，`AttemptTotal=10931ms`）→ RETIRE → attempt 2 一次 READY：`PROMOTE MATCH target=0xee5c18000 hdr=8 strength=3` → `PROMOTION all 3 objects verified with PID=1` → `HEN IS RUNNING` → READY（`CASE_RESULT STAGE_C_FULL ok=true promoted=true startup=true reason=nil`，`Total=34480ms` 含失败 attempt 1；单次命中 ≈23.3 s）。`TIMING[#2] Prep=739 Race=7287 Promote=6411 AttemptTotal=14556ms | waves=673 alias=6614 | disc=1683 qual=4725`。
  - `ro_takeover` 8839 ms vs v1.3.7（2026-12-23）10920 ms / 同日对照 11244 ms → −2081 / −2405 ms（−19.1% / −21.4%）。Stage C 分段（T2C，vs 17:43 对照）：`arm_endpoint` 79→74，`derive_layout` 577→433（−144），`notifier` 106→99，`loader_copy` 147→142，`bind_sessions` 211→148（−63），`launch.park` 402→311（−91），`launch.loop` 2824→2010（−814，iters=9 不变），`launch.drain` 3016→2137（−879，n=12 quiet=3 不变，251→178 ms/步；若窗口回退到两次读约 −44 ms/步 → 实测合并窗口生效），`launch.gate_restore` 176→124（−52）；gate 核心合计 −1836 ms；`workers_donor` 778→761、`hen_settle` 323→318、`retire_wait` 505→506、`bs.monitor` 566→589 不变；`bs.hen_probe_boot` 262→43 为探针噪声（与本标志无关）。
  - 稳定性：两次 attempt 共 20 波（attempt 1：PIN 1 + alias 7 + retire 1；attempt 2：PIN 1 + alias 7 + promote 3）全部 `waves=1 … ok=true`，无连接重置、无崩溃、无 `STOP:`、无重试波，无新断言触发（`KH: ep storage …` / `KH: retained …` 均未出现）。
  - 说明：`READY` 之后 kaiHEN 驻留，下一次测试前须硬关机 15 秒。只跑了一轮有效单变量验证；按 `A` 交付路径未复核（设备 `save:/exploita.lua` 仍为 v1.3.3 的 2,218 B，v1.3.8 的 5,372 B 未上传；最近一次按 `A` 复核为 v1.3.2）。设备上已上传 `s2_kaihen.lua` 53,077 B + `s2_kh_ro.lua` 108,453 B 即 v1.3.8 版本，其余引擎模块为 v1.3.7 / v1.3.6 版本。

## v1.3.7 — 2026-12-23

波后读批量化 `_G.S2_WAVE_READ_BATCH = true`（相对 v1.3.6 只改 4 个 zip 成员：`exploita.lua`、`s2_det.lua`、`s2_race.lua`、`s2_wave.lua`；其余 21 个成员逐字节相同）。每个波 join 之后，`analyze_wave` / `analyze_pin_wave` 对每个逻辑结果各发一次 `rt.rd`（每波约 40 次 call_deep，analyze 段约 102 ms），`roleDoneFlags` 再逐位 `rd_u8` 11 次。快路径对每个 worker 只读一次 `(nativeCalls + 2) × 8` 字节的整块结果并缓存，之后所有后 join 查询从缓存字节解码（与 `read_logical_result` 同值：SENTINEL → nil、缺失逻辑索引 → nil），`roleDoneFlags` 合并为一次 `rt.rd(max_rid + 1)`。只改读路径：波内实时轮询（`execute_wave`）、写入序列与波时序不变；标志未设置时各模块走原路径（默认关闭）。

- `lua/s2_race.lua`：新增 `M.new_logical_reader(rt)`——返回 `function(rt_, worker, logical_idx0)`：`native_idx0 = worker.proof.logicalResultIndices[logical_idx0 + 1]`（缺失返回 nil）；每 worker 首次查询时 `block = rt_.rd(worker.base + worker.proof.resultsOffset, (nc + 2) * 8)`（`nc = worker.proof.nativeCalls`，非数字时回退 `M.read_logical_result`）；`str_sub(block, native_idx0 * 8 + 1, native_idx0 * 8 + 8)` 为 `P.SENTINEL_BYTES` 返回 nil，否则 `P.u64(raw8, 0)`。`execute_wave` 的波内轮询仍用 `M.read_logical_result`。
- `lua/s2_wave.lua`：`analyze_wave` 在 `_G.S2_WAVE_READ_BATCH == true and type(M.new_logical_reader) == "function"` 时以 `read_lr = M.new_logical_reader(rt)` 替换 `M.read_logical_result`，10 处后 join 查询（spans 2×11、W9 pin/clear/pre 3、send_codes 11、canary 2、pin 2）改走 `read_lr(rt, ...)`；`roleDoneFlags` 段在标志开启时取 `protected_ids` 最大 rid，一次 `rt.rd(gates.roleDoneFlags, max_rid + 1)` 后按 `str_byte(flags, rid + 1)` 计数（默认分支仍逐次 `rd_u8`）。
- `lua/s2_det.lua`：`analyze_pin_wave` 同样以 `read_lr` 替换 8 处后 join 查询（W9 pin/clear/pre 3、send_codes、canary 2、pin 2）。
- `lua/exploita.lua`：delivery 配置块在 `_G.S2_FAST_READ = true` 之后新增 `_G.S2_WAVE_READ_BATCH = true`（3,861 → 4,554 B）。
- `tools/test_wave_read_batch.lua`（新，已接入 `tools/verify_nora.sh`）：3 段离线等价测试——(1) `new_logical_reader` 单测（每 worker 一次块读、块长 `(nc + 2) * 8`、SENTINEL → nil、缺失索引 → nil、无 `nativeCalls` 回退逐次读）；(2) `analyze_wave` flag off/on 结果签名一致、block 读计数 = worker 数、`rd_u8` 归零（含缺 flag / 缺 span 情形）；(3) `analyze_pin_wave` flag off/on 一致且 `s1.rd < s0.rd`。变异测试（切片偏移错 1 单元 → 立即 FAIL）确认测试灵敏度。
- `tools/verify_nora_offline.lua`：新增 5 条 `wave read batch` 断言（`new_logical_reader` 静态、`execute_wave` 轮询未批量化、`analyze_wave` 读取器 + `roleDoneFlags` 门控、`analyze_pin_wave` 读取器门控）+ 1 条交付断言 `delivery v1.3.7: exploita.lua enables wave read batch`（`_G.S2_WAVE_READ_BATCH = true` 在 `require "s2_main"` 之前、`_G.S2_FAST_READ = true` 之后且只出现一次）。

### 交付物

- `release/nora2-semi-untethered-v1.3.7.zip`（JKSV 存档包，25 文件，179,921 字节，SHA-256 `e2578dcb778004da9ee6f9b0d9324921fc60cc5eae5664f3f17b6f1d91220c97`）——相对 v1.3.6 仅 `exploita.lua`（3,861 → 4,554 B）、`s2_det.lua`（50,849 → 51,092 B）、`s2_race.lua`（53,457 → 54,785 B）、`s2_wave.lua`（64,599 → 65,543 B）变化，其余 21 个成员逐字节相同；成员顺序按名排序，时间戳统一为打包时刻 2026-12-23 22:14:40（`create_system=0` / `ext_attr=0x01800000` / deflate）。
- `lua/`：上述 4 个文件；`tools/test_wave_read_batch.lua`、`tools/verify_nora_offline.lua`、`tools/verify_nora.sh`；文档更新（CHANGELOG / README / INSTALL / TESTING）。

### 验证

- 离线门禁全过：`luac5.1 -p`（`exploita.lua`、`s2_det.lua`、`s2_race.lua`、`s2_wave.lua`、`verify_nora_offline.lua` 与 zip 内 19 个 lua）；`tools/verify_nora.sh` exit 0（`verify_nora_offline.lua` 144 项 OK 含 5 条 `wave read batch` + `delivery v1.3.7`、`test_s2_aim` 175、`test_s2_det` 275、`test_combined_leak`、`test_fast_read` 6 项 PASS、`test_wave_read_batch` 3 段 PASS、`test_bootstrap_monitor`、`test_log_rotation` 20、`test_boot_watch.py` 29）；`upload_resume.py --check` 14 文件、`test_upload_checks.py`、`check_ro_takeover.py`、`py_compile`；解包 v1.3.7 zip 的 lua 覆盖到 `lua/` 后再跑 `verify_nora_offline.lua` → 144 项 OK `ALL OFFLINE CHECKS PASSED`。
- 真机单变量验证（2026-12-23，Y 模式 `/eval`，脚本 `port/build/eval_wavebatch.py`：`eval_fastread.build(10)` 脚本 + **仅多一行** `_G.S2_WAVE_READ_BATCH = true`（+137 B）；`build()` 断言去掉该行后与 v1.3.6 脚本逐字节一致；设备上传 `s2_det.lua` 51,092 B（sha256 `2a4bb013…`）+ `s2_race.lua` 54,785 B（`6f3d4b4b…`）+ `s2_wave.lua` 65,543 B（`1e89ec6d…`），`upload_resume.py --chunk 65536` `COMMIT rc=0x0`，回读尺寸一致；v1.3.6 的 4 个引擎模块已在设备；`exploita.lua` 保持 v1.3.3 2,218 B 未动）。硬关机 15 s 后重开、fresh Y 模式、干净 boot（`REGIME GATE level=0x4000`）：
  - 22:11 轮（traced WALL 16.3 s，185 行无 stall，raw `raw_logs/20261223-221126-780534-wavebatch.txt`，trace `raw_logs/20261223-221110-458440-wavebatch-trace.txt`）：attempt 1 直接成功——`SHOT VERDICT rung=1 aim=0x1670 payload=0x1800 guards=4 burst=0 verdict=hit state=aliased miss=hit` → `LEAK combined-0 changedBlocks=1 ptrLike=1` → `PROMOTE MATCH target=0x67dc804000 hdr=8 strength=3` → `PROMOTION: all 3 objects (root, nca, save) verified with PID=1` → `HEN IS RUNNING` → READY（`CASE_RESULT STAGE_C_FULL ok=true promoted=true startup=true reason=nil`，`Total=25724ms`）。`TIMING[#1] Prep=900 Race=7384 Promote=6391 AttemptTotal=14758ms | waves=736 alias=6648 | disc=1687 qual=4702`。
  - 与 v1.3.6 attempt 3（15400 ms：Prep=749 Race=7769 Promote=6763，disc=1722 qual=5038）对比：`AttemptTotal` −642 ms（−4.2%）；Race −385 ms（−5.0%；alias 7068 → 6648），Promote −372 ms（−5.5%；qual −336 ms / −6.7%）；`ro_takeover` 10920 vs 11296 ms（−376 ms，与本变量无关，噪声）。v1.3.6 整轮 Total 49718 ms 含 2 次失败 attempt，本轮单次命中 Total 25724 ms，命中次数不同不直接可比。
  - 波内 analyze `a` 实测：alias 7 波 70/34/38/71/34/37/73 ms（均值 ≈51 ms，v1.3.6 ≈102 ms，每波 −50 ms）；PIN `a=70`（v1.3.6 172）；promote 3 波 `a=34/74/34`（v1.3.6 103/106/106）。
  - 稳定性：11 波（PIN 1 + alias 7 + promote 3）全部 `waves=1 … ok=true`，无连接重置、无崩溃、无 `STOP:`、无重试波；`inspectOk=true retryable=nil`。
  - 说明：`READY` 之后 kaiHEN 驻留，下一次测试前须硬关机 15 秒。本轮只跑了一轮单变量验证（未跑第二轮确认）；按 `A` 交付路径未复核（设备 `save:/exploita.lua` 仍为 v1.3.3 的 2,218 B，v1.3.7 的 4,554 B 未上传；最近一次按 `A` 复核为 v1.3.2）。设备上已上传 7 个引擎模块即 v1.3.7 版本（`s2_det.lua` 51,092 B、`s2_race.lua` 54,785 B、`s2_wave.lua` 65,543 B + v1.3.6 的 `s2_rt.lua` 48,740 B、`s2_promote.lua` 46,961 B、`s2_scan.lua` 39,064 B、`s2_kh_ro.lua` 106,798 B）。

## v1.3.6 — 2026-12-23

读侧批量化 `_G.S2_FAST_READ = true`（相对 v1.3.5 只改 5 个 zip 成员：`exploita.lua`、`s2_rt.lua`、`s2_promote.lua`、`s2_scan.lua`、`s2_kh_ro.lua`；其余 20 个成员逐字节相同）。Promote 的 discovery/qualify 阶段大量按 4 KiB 分块做毒检查（`has_byte_different_fast` 每次 1 次 `rt.rd` + 逐 4 KiB 比较）与逐字节 Lua 扫描（`inspect_fsp_identity_targets` 31 块 × 20480 次 `str_byte`×2 + `P.u64`/`M.u32` 调用）；`scan_diff` 每轮 256 次 `rt.rd`；`domain_entries` 每行 1 次 `read_fs`。快路径把这些读合并成少量大块 `rt.rd` + 一次字符串比较 / 纯 `string.find` / 内联 u64 预过滤 / 整表读。只改读路径：候选集合、LEAK 日志行、写入序列与 IPC 语义不变；标志未设置时各模块走原路径（默认关闭）。

- `lua/s2_rt.lua`：新增 `R._str_all_equal(s, byte_val)` 与 `rt.str_all_equal(s, byte_val)`——按字节值缓存 `str_rep(str_char(b), n)` 全等填充串，一次 Lua 字符串比较判整串；空串为真。
- `lua/s2_promote.lua`：`read_fs_address_bytes` 快分支 `local chunk = rt.rd(output_buf + prefix, take); if rt.str_all_equal(chunk, 0xA5) then return {ok=false, fatal=true, error="read window remained poison"} end; chunks[#chunks+1] = chunk`（默认路径仍 `has_byte_different_fast` 后 `rt.rd`）。`scan_diff` 把内层逐块体抽成 `scan_block(prev_block, cur_block, block_off, take)`（逻辑不变）；快分支以 `SCAN_CHUNK = 0x40000` 读前后缓冲，仅块不同时按 `config.CONTROL_SIZE` 切片 `str_sub` 调用 `scan_block`（默认分支仍逐 0x4000 块读）。
- `lua/s2_scan.lua`：`local str_find = string.find`；`inspect_fsp_identity_targets` 快分支每块一次 `rt.rd` + `rt.str_all_equal(chunk_str, 0xA5)` 判毒（默认仍 `has_byte_different_fast`）；块内扫描快分支：owner 尾 `str_find(chunk_str, owner_tail_expected, 1, true)` 循环、数组头 `hdr_pat = header0_str .. header1_str` 纯查找、domain 候选用内联 `str_byte`×8 预过滤（`b6==0 and b7==0 and b8==0 and b5<0x80 and b1%8==0`）+ `w1 - w0 == 0x58` 判定，命中后 `P.u64(chunk_str, off+0x18)` 取 manager，再走原 `check_owner`/`check_array`/`FS.make_domain_candidate`；默认分支原样保留。
- `lua/s2_kh_ro.lua`：`domain_entries` 在标志开启时一次 `read_fs(table_addr, 0x4000)` 读整张域表，环内节点 `rel = at - table_addr` 在表内则 `str_sub(tbytes, rel+1, rel+0x30)`，环外节点回退 `read_fs(at, 0x30)`；行号与断言不变。
- `lua/exploita.lua`：delivery 配置块在 `_G.S2_IPC_FAST = true` 之后新增 `_G.S2_FAST_READ = true`（3,150 → 3,861 B）。
- `tools/test_fast_read.lua`（新，已接入 `tools/verify_nora.sh`）：6 项离线等价测试（`rt.str_all_equal`；`read_fs_address_bytes` 默认/快路径结果与 rd 计数；毒窗口错误文本；错误路径；`scan_diff` 候选与 LEAK 日志逐行一致；inspect 合成捕获日志一致）。
- `tools/verify_nora_offline.lua`：新增 7 条快读断言（`rt.str_all_equal` 静态 + 功能、四处门控字符串与关键行）+ 1 条交付断言 `delivery v1.3.6: exploita.lua enables fast read path`（`_G.S2_FAST_READ = true` 在 `require "s2_main"` 之前且在 `_G.S2_IPC_FAST = true` 之后且只出现一次）。

### 交付物

- `release/nora2-semi-untethered-v1.3.6.zip`（JKSV 存档包，25 文件，178,881 字节，SHA-256 `ddafa4a4f35395c67dc795ae4d6bac8fae41c4521a78b1dac1a8278fd0c2073e`）——相对 v1.3.5 仅 `exploita.lua`（3,150 → 3,861 B）、`s2_kh_ro.lua`（106,062 → 106,798 B）、`s2_promote.lua`（45,404 → 46,961 B）、`s2_rt.lua`（47,491 → 48,740 B）、`s2_scan.lua`（35,451 → 39,064 B）变化，其余 20 个成员逐字节相同；成员顺序按名排序，时间戳统一为打包时刻 2026-12-23 21:08:23（`create_system=0` / `ext_attr=0x01800000` / deflate）。
- `lua/`：上述 5 个文件；`tools/test_fast_read.lua`、`tools/verify_nora_offline.lua`、`tools/verify_nora.sh`；文档更新（CHANGELOG / README / INSTALL / TESTING）。

### 验证

- 离线门禁全过：`luac5.1 -p`（`exploita.lua`、`s2_rt.lua`、`s2_promote.lua`、`s2_scan.lua`、`s2_kh_ro.lua`、`verify_nora_offline.lua` 与 zip 内 19 个 lua）；`tools/verify_nora.sh` exit 0（`verify_nora_offline.lua` 139 项 OK 含 8 条新断言、`test_s2_aim` 175、`test_s2_det` 275、`test_combined_leak`、`test_fast_read` 6 项 PASS、`test_bootstrap_monitor`、`test_log_rotation` 20、`test_boot_watch.py` 29）；`upload_resume.py --check` 14 文件、`test_upload_checks.py`、`check_ro_takeover.py`、`py_compile`；解包 v1.3.6 zip 的 lua 覆盖到 `lua/` 后再跑 `verify_nora_offline.lua` → 139 项 OK `ALL OFFLINE CHECKS PASSED`。
- 真机单变量验证（2026-12-23，Y 模式 `/eval`，脚本 `port/build/eval_fastread.py`：`eval_ipcfast.build()` 脚本 + **仅多一行** `_G.S2_FAST_READ = true`；`build()` 断言去掉该行后与 v1.3.5 脚本逐字节一致；设备上传 `s2_rt.lua` 48,740 B + `s2_promote.lua` 46,961 B + `s2_scan.lua` 39,064 B + `s2_kh_ro.lua` 106,798 B，`COMMIT rc=0x0`，回读 `+fastread` 标记；`exploita.lua` 保持 v1.3.3 2,218 B 未动）。硬关机 15 s 后重开、只按一次 Y、干净 boot（`REGIME GATE level=0x4000`）：
  - 21:03 轮（traced 31 s，769 行无 stall，raw `raw_logs/20261223-210413-817710-fastread.txt`，trace `raw_logs/20261223-210342-555081-fastread-trace.txt`）：3 次 attempt，前两次 hit 但盲搜（`changedBlocks=0`）→ `DISCOVERY FAIL` → RETIRE（与 v1.3.5 轮 1 同型），第 3 次 hit → `changedBlocks=1 ptrLike=1` → `PROMOTE MATCH target=0x5f7aa0000 hdr=8 strength=3` → `PROMOTION all 3 objects verified with PID=1` → READY（`ok=true promoted=true startup=true`，`Total=49718ms`，含 2 次失败 attempt）。`TIMING[#3] Prep=749 Race=7769 Promote=6763 AttemptTotal=15400ms`（disc=1722 qual=5038）。
  - 与 v1.3.5 round 2 成功 attempt（16993 ms：Prep=893 Race=7751 Promote=8229，disc=2252 qual=5975）对比：`Promote` 8229 → 6763（−1466 ms，−17.8%；disc −530 ms / −23.5%，qual −937 ms / −15.7%），`AttemptTotal` 16993 → 15400（−1593 ms，−9.4%）；两次失败 attempt 的 `disc` 2256 / 2261 → 1673 / 1658 ms（−26%）。
  - `ro_takeover` 11296 vs 11154 ms（+142 ms，噪声）：`launch.loop` 2824 vs 3010、`launch.drain` 3055 vs 3005、`workers_donor` 787 vs 777、`derive_layout` 587 vs 586、`bind_sessions` 214 vs 202、`bs.monitor` 560 vs 584、`hen_settle` 323 vs 295、`retire_wait` 507 vs 506。
  - 稳定性：3 次 attempt 共 29 波（每次 PIN 1 + alias 7；attempt 1/2 另 retire 1 波，attempt 3 另 promote 3 波）全部 `waves=1 … ok=true`，无连接重置、无崩溃、无 `STOP:`、无重试波；`inspectOk=true retryable=nil`；`RETIRE: cache invalidated + alias neutralised tx=0x0 rc=0x0`。
  - 说明：`READY` 之后 kaiHEN 驻留，下一次测试前须硬关机 15 秒。本轮只跑了一轮单变量验证（未跑第二轮确认）；按 `A` 交付路径未复核（设备 `save:/exploita.lua` 仍为 v1.3.3 的 2,218 B，v1.3.6 的 3,861 B 未上传；最近一次按 `A` 复核为 v1.3.2）。设备上已上传的 4 个引擎模块即 v1.3.6 版本（`s2_rt.lua` 48,740 B、`s2_promote.lua` 46,961 B、`s2_scan.lua` 39,064 B、`s2_kh_ro.lua` 106,798 B）。

## v1.3.5 — 2026-12-23

IPC 快路径 `_G.S2_IPC_FAST = true`（相对 v1.3.4 只改 3 个 zip 成员：`exploita.lua`、`s2_rt.lua`、`s2_fshlp.lua`；其余 22 个成员逐字节相同）。`fs.send_packet` 原先每次发包 5 个原生 ROP 往返（`rt.memset(0x200)` + `rt.wr` 内部的 `N.str_addr` + `MEMCPY` + `rt.send_ipc` + `rt.rd`，约 6.8 ms/包）；快路径把零填充改到 Lua 侧并把 `N.str_addr(s)` 按字符串内容缓存，每包降到 3–4 个往返（约 −1.4～−2.7 ms/包）。IPC 内容/顺序/次数与最终缓冲区字节完全不变，游戏堆分配几何不受影响；标志未设置时两处都走原路径（默认关闭）。

- `lua/s2_fshlp.lua`：`fs.send_packet` 在 `_G.S2_IPC_FAST == true` 时把 `P.packet()` 返回的 256 B 包在 Lua 里补零到 0x200（`ZERO_200`），单次 `rt.wr` 写入；默认路径仍为 `rt.memset(pkt_addr, 0, 0x200)` + `rt.wr`（最终 0x200 字节逐字节相同）。
- `lua/s2_rt.lua`：`rt.wr`（MEMCPY 分支）在 `_G.S2_IPC_FAST == true` 时按字符串内容缓存 `N.str_addr(s) + 0x18`（`wr_addr_cache`，上限 2048 条 / 256 KiB / 单条 ≤ 16 KiB，以字符串本身为 key 保活；Lua 5.1 字符串不可变、GC 不搬移）。未命中时行为同原路径；默认路径不变（`N.call_deep(MEMCPY, addr, N.str_addr(s) + 0x18, n, 0, 0)`）。
- `lua/exploita.lua`：delivery 配置块在 `_G.S2_FIRST_WAVE_SETTLE_MS = 0` 之后新增 `_G.S2_IPC_FAST = true`（2,679 → 3,150 B）。
- `tools/verify_nora_offline.lua`：新增 4 条断言（两处门控字符串、`P.packet` 返回 256 B、补零后 0x200 且尾部全 0）+ 1 条交付断言 `delivery v1.3.5: exploita.lua enables IPC fast path`（`_G.S2_IPC_FAST = true` 在 `require, "s2_main"` 之前且在 settle 行之后）。

### 交付物

- `release/nora2-semi-untethered-v1.3.5.zip`（JKSV 存档包，25 文件，176,935 字节，SHA-256 `e0e8c6f358a825ac167b50638511a4ab290303d696d6122b2f2d827d8835a2f7`）——相对 v1.3.4 仅 `exploita.lua`（2,679 → 3,150 B）、`s2_rt.lua`（45,945 → 47,491 B）、`s2_fshlp.lua`（26,872 → 27,461 B）变化，其余 22 个成员逐字节相同；成员顺序按名排序，时间戳统一为打包时刻 2026-12-23 20:24:54（`create_system=0` / `ext_attr=0x01800000` / deflate）。
- `lua/`：上述 3 个文件；`tools/verify_nora_offline.lua`；文档更新（CHANGELOG / README / INSTALL / TESTING）。

### 验证

- 离线门禁全过：`luac5.1 -p`（`exploita.lua`、`s2_rt.lua`、`s2_fshlp.lua`、`verify_nora_offline.lua` 与 zip 内 19 个 lua）；`tools/verify_nora.sh` exit 0（`verify_nora_offline.lua` 131 项 OK 含 5 条新断言、`test_s2_aim` 175、`test_s2_det` 275、`test_combined_leak`、`test_bootstrap_monitor`、`test_log_rotation` 20、`test_boot_watch.py` 29）；解包 v1.3.5 zip 的 lua 覆盖到 `lua/` 后再跑 `verify_nora_offline.lua` → `ALL OFFLINE CHECKS PASSED`。
- 真机单变量验证（2026-12-23，Y 模式 `/eval`，脚本 `port/build/eval_ipcfast.py`：`eval_settle.build()` 脚本 + **仅多一行** `_G.S2_IPC_FAST = true`；`build()` 断言去掉该行后与 v1.3.4 脚本逐字节一致；设备上传 `s2_rt.lua` 47,491 B + `s2_fshlp.lua` 27,461 B，`COMMIT rc=0x0`，回读 `+ipcfast` 标记；`exploita.lua` 保持 v1.3.3 2,218 B 未动）。两轮均硬关机 15 s 后重开、只按一次 Y、干净 boot（`REGIME GATE level=0x4000`）：
  - 20:19 轮（traced 33 s，raw `raw_logs/20261223-202006-710740-ipcfast.txt`）：3 次 attempt，前两次 hit 但盲搜（`changedBlocks=0`）→ RETIRE，第 3 次 hit → `changedBlocks=2` → `PROMOTE MATCH target=0x368dfa8000 hdr=8 strength=3` → `PROMOTION all 3 objects verified with PID=1` → READY（`ok=true promoted=true startup=true`，`Total=52328ms`；3 attempt 合计 40918 ms）。`TIMING[#3] Prep=736 Race=7784 Promote=8440 AttemptTotal=17082ms`（disc=2298 qual=6139）。
  - 20:23 确认轮（traced 17.9 s，raw `raw_logs/20261223-202327-045104-ipcfast.txt`）：1 次 attempt 直接成功：`changedBlocks=1` → `PROMOTE MATCH target=0x3965318000` → PID=1 → READY（`ok=true`，`Total=28191ms`）。`TIMING[#1] Prep=893 Race=7751 Promote=8229 AttemptTotal=16993ms`（disc=2252 qual=5975）。
  - 与 v1.3.4 round 2 成功 attempt（21354 ms）对比：`AttemptTotal` 21354 → 17082 / 16993（−20.0% / −20.4%）；alias 7 波 `install_ms=6457 / 6523`（≈922–932 ms/波，v1.3.4 9057/8 波≈1132 ms/波），单波典型 `ms=955–967(d=131–142 g=327–332 w=391–394 a=102)`（v1.3.4 `ms=1184(d=157 g=505 w=412 a=106)`），`g` 段 −~175 ms/波（open_reservation_group 59 包组 + reset/configure 缓存命中）；`baseline_ms` 530 → 299/304；PIN 波 867 → 743/741；`disc` 2628 → 2298/2252；`qual` 6866 → 6139/5975（cache-address-1 1152 → 996/939、cache-meta-1 1196 → 988/973、cache-retained-array 1150 → 1049/1018）；`ro_takeover` 12665 → 11136/11154（`launch.loop` 3521 → 3030/3010、`launch.drain` 3514 → 3026/3005、`workers_donor` 925 → 794/777、`derive_layout` 726 → 618/586、`bind_sessions` 230 → 169/202；`retire_wait` 506 → 505/506 纯等待不变）。
  - 稳定性：两轮共 40 波（轮 1：29 波 = 3 PIN + 21 alias + 2 retire + 3 promote；轮 2：11 波 = 1 PIN + 7 alias + 3 promote）全部 `created=11/11`（PIN 3/3）`joined safe=true`，无连接重置、无崩溃、无 `STOP:`、无重试波（alias 7/7 每步 1 波 `win=true shape=8/8`，无 `short`/`cross`）；轮 1 两次盲搜失败与 v1.3.4 round 2 的 attempt 1 同型（`changedBlocks=0` → RETIRE 校验原始字节恢复）。两轮均到达 READY 并 `RETIRE: cache invalidated + alias neutralised tx=0x0 rc=0x0`。
  - 说明：`READY` 之后 kaiHEN 驻留，下一次测试前须硬关机 15 秒。按 `A` 交付路径未复核（设备 `save:/exploita.lua` 仍为 v1.3.3 的 2,218 B，v1.3.5 的 3,150 B 未上传；最近一次按 `A` 复核为 v1.3.2）。

## v1.3.4 — 2026-12-23

交付入口 `exploita.lua` 的 delivery 配置块新增 `_G.S2_FIRST_WAVE_SETTLE_MS = 0`：关掉 `s2_race.execute_wave` 在**每一波**开头执行的 `rt.wait_ms(500)`（`s2_race.lua:1028-1032` 读 `_G.S2_FIRST_WAVE_SETTLE_MS`；变量名带 "first wave"，但代码对每次 `execute_wave` 都等：PIN 3-worker 波 + 7 步 alias + 3 步 promote = 11 波/attempt）。`s2_race.lua` 的缺省值仍是 500 ms（非交付路径/旧诊断脚本行为不变），`s2_race.lua` / 其余引擎文件与 v1.3.3 逐字节相同；相对 v1.3.3 只有 `exploita.lua` 一个 zip 成员变化（2,218 → 2,679 B）。

- `lua/exploita.lua`：`_G.S2_GROOM_ROUNDS = 1` 之后新增 `_G.S2_FIRST_WAVE_SETTLE_MS = 0`（在 `require("s2_main")` 之前赋值）。
- `tools/verify_nora_offline.lua`：新增 1 条静态断言 `delivery v1.3.4: exploita.lua disables per-wave settle`（`exploita.lua` 含 `_G.S2_FIRST_WAVE_SETTLE_MS = 0` 且在 `require, "s2_main"` 之前；`s2_race.lua` 仍保留 `or 500` 缺省与运行时读取）。

### 交付物

- `release/nora2-semi-untethered-v1.3.4.zip`（JKSV 存档包，25 文件，177,522 字节，SHA-256 `e085e62d90b506e27fea7ae57b844fb2b248072c3a7daaccd9579a557daa6913`）——相对 v1.3.3 仅 `exploita.lua` 变化（其余 24 个成员逐字节相同；成员顺序与元数据格式同前）。
- `lua/exploita.lua`（2,679 B）；`tools/verify_nora_offline.lua`；文档更新（CHANGELOG / README / INSTALL / TESTING）。

### 验证

- 离线门禁全过：`luac5.1 -p`（`exploita.lua`、`verify_nora_offline.lua` 与 zip 内 19 个 lua）；`tools/verify_nora.sh` exit 0（`verify_nora_offline.lua` 126 项 OK 含新断言、`test_s2_aim` 175、`test_s2_det` 275、`test_combined_leak`、`test_bootstrap_monitor`、`test_log_rotation` 20、`test_boot_watch.py` 29）；解包 v1.3.4 zip 的 lua 覆盖到 `lua/` 后再跑 `verify_nora_offline.lua` → `ALL OFFLINE CHECKS PASSED`。
- 真机单变量验证（2026-12-23，Y 模式 `/eval`，脚本 `port/build/eval_settle.py`：与 v1.3.3 轮 `eval_v133.py` 相同的 `stage_c_full max_attempts=10` 模板 + delivery 开关 `S2_DET_WAVE/S2_SHOT_LOOP/S2_SHOT_RUNG=1/S2_REGIME_GATE/S2_GROOM_ROUNDS=1`，**仅多一行** `_G.S2_FIRST_WAVE_SETTLE_MS = 0`；`build()` 断言去掉该行后与 v1.3.3 脚本逐字节一致；设备上引擎文件保持 v1.3.3 未改动）。两轮均硬关机 15 s 后重开、只按一次 Y、干净 boot（`REGIME GATE level=0x4000`）：
  - 19:45 轮：4 次 attempt → READY（`CASE_RESULT ok=true promoted=true startup=true`，`Total=76250ms`，墙钟 47.7 s）。attempt 1 hit 但盲搜（`changedBlocks=0`）→ RETIRE；attempt 2 `SHOT VERDICT verdict=short state=original miss=total`（config=1 burst=0；7 步 alias 全 `win=true shape=8/8`，READBACK/desired 与 attempt 1 逐字节相同）→ `SHOT: short miss; candidate cache restored clean` → 升 config=2 burst=1；attempt 3 hit 但盲搜（cache-retire 1 次 `win=false shape=7/8 preUsed=128 rej=[shape-8,no-abort,pre-release]` 重试波，与 v1.3.3 轮重试波同型）→ RETIRE；attempt 4 hit → `changedBlocks=1` → 2 候选 → `PROMOTE MATCH target=0x5239d14000` → `PROMOTION all 3 objects verified with PID=1` → READY。`TIMING[#1] Prep=1042 Race=9454 Promote=2596 AttemptTotal=14529`（v1.3.3 轮 #1 为 19212）；#4 `AttemptTotal=21105`（disc=2674 qual=6859）；`SUMMARY … ro_takeover=12828 | Total=76250`。
  - 19:52 确认轮：2 次 attempt 均 hit → attempt 2 `changedBlocks=5` → `PROMOTE MATCH target=0x11711d0000` → PID=1 → READY（`ok=true`，`Total=48688ms`，墙钟 30.6 s；attempt 2 有 1 次 `shape=7/8 preUsed=240` 重试波）。`TIMING[#1] AttemptTotal=14488`；`#2 Prep=1058 Race=10669 Promote=9497 AttemptTotal=21354`（disc=2628 qual=6866）；`SUMMARY … ro_takeover=12665 | Total=48688`。
  - 时序收益与预测一致（每波 −~500 console-ms）：alias step `xs c=` 617–661 → 115–128（step 1 156）；alias step `ms=` ~1690 → ~1180；promote 波 ~1680 → ~1193；PIN `a=`（execute_wave）698 → 177–227；9 波 hit attempt `AttemptTotal` 19212 → 14529（−4683）；11 波成功路径波合计 17838 → 12317（−5521 ≈ 11×502）；同口径单 attempt（attempt 1 + ro_takeover）32141 → 27357（−4784 console ≈ −3.0 s 墙钟）。
  - 稳定性：两轮 59 波全部 `created=11/11`（PIN 3/3）`joined safe=true`，无连接重置、无崩溃、无 `STOP:`；两轮各 1 次 `shape=7/8 preUsed` 低值重试波（与 v1.3.3 轮 1 次同型）。两轮累计 6 次 attempt：5 hit + 1 short（1/6；v1.3.3 轮 5/5 hit；记录在案的干净 boot det 轮此前 det23–25、groom1 两轮、v1.3.2、v1.3.3 共 13 次 attempt 均未出现 short，历史 det 段约 2/32 short；1/6 与 base rate 相容但样本有限，short 按设计安全恢复并升 config=2 后命中）。
  - 说明：`READY` 之后 kaiHEN 驻留，下一次测试前须硬关机 15 秒。按 `A` 交付路径**未复核**（设备上 `exploita.lua` 仍为 v1.3.3 的 2,218 B，新 2,679 B 未上传；v1.3.3 的按 `A` 路径亦未复核，最近一次按 `A` 复核为 v1.3.2）。

## v1.3.3 — 2026-12-23

提速候选（原 `v1.3.3-opt` 草稿，静态审查见工作区 `port/REVIEW-v1.3.3-opt-20261223.md`）并入仓库，并修掉审查指出的 P2。相对 v1.3.2 只有 5 个文件变化（`exploita.lua`、`s2_kh_ro.lua`、`s2_main.lua`、`s2_race.lua`、`s2_rt.lua`），其余 20 个 zip 成员逐字节相同；**不包含** `v1.3.4-opt` 草稿的三个致命/高危改动（`rt.query_memory` 的 PEEK 回读、`rt.batch` 自检必败、线程 th 的 `peek_u8`/`PEEK`）。

- `s2_rt.lua`：线程缓冲池（`th`/`stack`/`chain` 按 `stack_size` 复用，上限 16/尺寸；只在 `join_thread` 干净返回且无 alias 泄漏后回池，失败/泄漏走原路径）。每波 11 个 worker 重新 alloc + 清零 256 KiB 缓冲的开销不再重复（CivSwitchFS 1.7.0 同款）。
- `s2_race.lua`：13 个 req 包与 `pin_str_1009` 在 setup 时一次性 pad 到 0x200，`reset_wave_state` 用单次 `wr` 代替 `memset+wr`（每波少 13 次 `call_deep`；未 pad 时回退旧路径，字节等价）。
- `s2_kh_ro.lua`：
  - launch loop 复用上一轮 after-walk 作为本轮 before-walk（domain IPC 读减半）；mount 匹配放宽为「新增行里唯一 `donor.metadata` 匹配」。
  - drain-to-quiet：连续 3 次空 pending（每次 `wait_ms(10)`）才退出 drain，上限 5 s / 200 步。
  - `bs.settle500`：改为轮询 bootstrap record（`op >= 10` 立即跳出，上限仍 500 ms）。
  - `hen_settle` + retire 等待：**P2 修复**——`hen_status_probe` 现在返回 `(line, lfPhase)`，只有探针确认终态（`lfPhase >= 10`）才把 retire 等待从 v1.3.2 的 2000 ms 降到 500 ms；20 s 超时、`status(FAIL`、`lfPhase` 未知或探针异常一律保持 2000 ms，`gateRestoreResult == 0xea01` 仍为 8000 ms。日志 `waiting %ds` → `waiting %dms before retiring cache alias (settle lfPhase=%s)`。
- `s2_main.lua`：12 处 STOP 文案加 `STATE IS UNSAFE - ` 前缀（`STOP: retry unsafe` / `STOP: max attempts` 等子串保留，`boot_watch.py` 仍匹配）。
- `exploita.lua`：`_G.S2_EW_DIAG = false`（关闭 `[EW:...]` 诊断日志）。

### 交付物

- `release/nora2-semi-untethered-v1.3.3.zip`（JKSV 存档包，25 文件，177,300 字节，SHA-256 `9c47b6fa9c987fe8eed402c7a8b1c9f6ceb78414403257c27d78db704ec3c1dd`）——相对 v1.3.2 仅 `exploita.lua`、`s2_kh_ro.lua`、`s2_main.lua`、`s2_race.lua`、`s2_rt.lua` 变化，其余 20 个成员逐字节相同；成员顺序按名排序，时间戳统一为打包时刻 2026-12-23 16:23:02（`create_system=0` / `ext_attr=0x01800000` / deflate）。v1.3.2 及更早包保留在 `release/` 中。
- `lua/`：上述 5 个文件（其余 13 个与 v1.3.2 相同）。
- `tools/verify_nora_offline.lua`：新增 1 条静态断言（P2：`return last, last_lf`、`probe_ok and probe_lf and probe_lf >= 10`、`waiting %dms before retiring cache alias` 存在且旧 `%ds` 文案消失）。
- 文档更新（CHANGELOG / README / INSTALL / TESTING）。

### 验证

- 离线门禁全过：`luac5.1 -p`（18 个 lua）、`tools/verify_nora.sh`（`verify_nora_offline.lua` + `test_s2_aim` 175 + `test_s2_det` 275 + `test_combined_leak` + `test_bootstrap_monitor` + `test_log_rotation` 20 + `test_boot_watch.py` 29，exit 0）、`upload_resume.py --check`（14 文件）、`test_upload_checks.py`、`check_ro_takeover.py`、`py_compile`；解包后的 zip 内容再跑一遍 `verify_nora_offline.lua` 通过。
- P2 逻辑 Lua 5.1 模拟：无会话 / 超时 `lfPhase=4` 或 `9` / `lfPhase=nil` / 探针异常 → 2000 ms；`lfPhase=10`（首次或后续）→ 500 ms；`0xea01` → 8000 ms（与探针结果无关）。
- 真机验证（2026-12-23，Y 模式 `/eval`，脚本 `port/build/eval_v133.py`：`stage_c_full max_attempts=10` 模板 + delivery 开关 `S2_DET_WAVE/S2_SHOT_LOOP/S2_SHOT_RUNG=1/S2_REGIME_GATE/S2_GROOM_ROUNDS=1`，无额外单变量；模板自带 `S2_EW_DIAG=true` 与 v1.3.2 轮一致）：干净 boot `REGIME GATE: level=0x4000 target=0x40000, no phase to run.` → attempt 1–4 `SHOT VERDICT verdict=hit state=aliased miss=hit` 但 `LEAK: stats snapshots=2 changed=0 changedBlocks=0` → 0 候选 → `DISCOVERY FAIL` → RETIRE（盲搜），attempt 5 `combined-0 changedBlocks=2` → 2 候选 → `PROMOTE MATCH target=0x651ddc8000 hdr=8 strength=3` → `PROMOTION all 3 objects verified with PID=1` → Stage C → READY；`SUMMARY: Prep=1076ms Race=15331ms Promote=11121ms ro_takeover=12929ms | Total=117695ms`（5 attempts；`TIMING[#5] AttemptTotal=27658ms disc=2664ms qual=8454ms`，attempt 5 alias 8 波含 step2 wave1 `shape=7/8` 重试）。v1.3.3 各项真机确认：`launch.loop iters=9 pendingWaitMs=55 polls=0 mounts=2 swapped=true loopMs=3535`（v1.3.2 4075）；`launch.drain n=12 quiet=3 +3523ms`；`bs.settle500 +8ms`（v1.3.2 +508ms）；`bootstrap record op=10 result=0x0 pid=211 gateRestore=0x0 chanRestore=0x0`；`hen-status[boot] layeredfs(phase=6)` → `hen-status[settle] layeredfs(phase=10 binding=0x652160b000)` → `=== HEN IS RUNNING === waiting 500ms before retiring cache alias (settle lfPhase=10)...` → `retire_wait +506ms`（v1.3.2 2005ms）；`hen-status[post-retire] phase=10`；11-worker 拷贝波单波 1657–1719 ms（v1.3.2 1818–1837 ms），promote 波 1673–1709 ms（v1.3.2 1824–1831 ms）；`ro_takeover` 15438→12929 ms；同口径单 attempt ≈ 38,982 ms（v1.3.2 42,533 ms，−3,551 ms / −8.3%）。附注：attempt 1 `REGIME` 行 `end=0x4000 pin=0x4000`（v1.3.2 `0x8000/0x8000`，线程缓冲池不再每波 free 的副作用，仍在 shot band 内），后续 attempts `Heap baseline state=0x138000`；SD 探针 `nora2_run.log` 84,774 B（默认 512 KiB 上限，未轮转）。按 `A` 交付路径未复核。

## v1.3.2 — 2026-12-21

SD 诊断日志上限与轮转：`s2_main.lua` 的 `append_sd_log` 原先每次运行把整段日志追加到 `sdmc:/kaihen/nora2_run.log`，没有上限（30 次运行 560,337 B，单次 12.3–37.5 KB，均值 18.7 KB），会无限增长。本版新增 512 KiB 上限（`_G.S2_LOG_MAX_BYTES` 可覆盖，`<= 0` 或 `false` 关闭）与单代轮转：下次追加会使文件超过上限时，先把当前文件改名为 `nora2_run.log.1`（覆盖更早的 `.1`），再新建 `nora2_run.log` 从偏移 0 写起；任一步失败回退为原行为（继续向原文件追加）。`nora2_run.log` ≤ 512 KiB（约最近 15–40 次运行），总占用恒定 ≤ 约 1 MiB + 一次运行。v1.3.1 的 `S2_GROOM_ROUNDS = 1` 等改动保留。

### 交付物

- `release/nora2-semi-untethered-v1.3.2.zip`（JKSV 存档包，25 文件，175,729 字节，SHA-256 `33dfc215b3983b6d1660d02b40df3ad7c77e1b8747b6190c3678ac6321bd86c5`）——相对 v1.3.1 仅 `s2_main.lua` 变化（39,847 → 42,044 B），其余 24 个成员逐字节相同；成员顺序按名排序，时间戳统一为打包时刻 2026-12-21 20:11:38，属性与压缩方式一致（`create_system=0` / `ext_attr=0x01800000` / deflate）。v1.3.1 / v1.3.0 / v1.2.0 / v1.1.0 / v1.0.0 包保留在 `release/` 中。
- `lua/s2_main.lua`：`LOG_MAX_BYTES_DEFAULT = 524288`、纯函数 `M.log_should_rotate(size, incoming, cap)` / `M.log_max_bytes()`（供离线单测）、`append_sd_log` 轮转分支（`ipc_delete_file` → `ipc_rename_file(sdh, …, 0x301, 0x301)` → `ipc_create_file` → 重新打开 mode 7；全部经现有 SD 句柄 IPC，不使用 `io.open("sdmc:/…")`）。
- `tools/`：新增 `test_log_rotation.lua`（20 项：默认上限 / 覆盖 / 禁用 / 边界 / 单次超上限）；`verify_nora.sh` 追加运行；`verify_nora_offline.lua` 新增 3 条静态断言（常量与函数、`.1` 轮转与回退、`s2_main.lua` 无直接 `sdmc` `io.open`）。
- 文档更新（README / INSTALL / TESTING / ARCHITECTURE）。

### 验证

- 离线门禁全过：`luac5.1 -p`、`tools/verify_nora.sh`（`verify_nora_offline.lua` + `test_s2_aim` 175 + `test_s2_det` 275 + `test_combined_leak` + `test_bootstrap_monitor` + `test_log_rotation` 20 + `test_boot_watch.py` 29）、build `verify_nora.sh`、`test_upload_checks.py`、`check_ro_takeover.py`、`py_compile`、`verify-lua-buffers.cjs` 36 项、`upload_resume.py --check`（14 文件；`s2_main.lua` 42,044 B 经 chunk 上传）。
- 真机验证（2026-12-21，Y 模式 `/eval`，脚本 `port/build/eval_logrot.py`：`stage_c_full max_attempts=10` 模板 + delivery 开关 `S2_DET_WAVE/S2_SHOT_LOOP/S2_SHOT_RUNG=1/S2_REGIME_GATE/S2_GROOM_ROUNDS=1` + 单变量 `_G.S2_LOG_MAX_BYTES=4096`；`save:/` 已上传 `s2_main.lua` 42,044 B + `exploita.lua` 2,155 B，`COMMIT rc=0x0`，读回 rolling hash 一致）：
  - 无效轮（不计入）：20:15 轮起始 `REGIME GATE level=0xd8000`（上传后同 boot，高于目标 0x40000）、20:34 轮起始 `level=0x60000`（高于目标 0x40000），均 3 次 `SHOT VERDICT … verdict=short state=original miss=total`（burst 0→1→2）未进 promotion，变量未触达；干净 boot 基线为 `level=0x4000`。
  - 20:39 轮（完全关机重开，Artemis 菜单出现后只按一次 Y，干净 boot）：起始 `REGIME GATE: level=0x4000 target=0x40000, no phase to run.`，`Heap baseline: counter5=0x36c380 · state=0x4000`；attempt 1 一次成功——`SHOT VERDICT … verdict=hit state=aliased miss=hit`，`LEAK: stats snapshots=2 changed=1 changedBlocks=1` → 1 候选 `best=0x6dc3994000` → `PROMOTE MATCH: target=0x6dc3994000` → `PROMOTION: all 3 objects (root, nca, save) verified with PID=1` → READY；`TIMING[#1] disc=2636ms qual=8750ms AttemptTotal=27028ms`；`SUMMARY: Prep=1036ms Race=14476ms Promote=11389ms ro_takeover=15438ms | Total=42533ms`；`CASE_RESULT STAGE_C_FULL ok=true promoted=true startup=true reason=nil`（traced 26.8 s 无 stall；raw=`port/build/raw_logs/20261221-203936-383102-logrot.txt`）。
  - 轮转结果（本轮 `append_sd_log` 执行时旧累积日志 594,528 B + 本轮 12,903 B > 4096 上限 → 触发轮转）：SD 探针 `SDLOG list err=0 entries=14`；`SDLOG nora2_run.log.1 type=1 size=594528`（旧累积日志改名为 `.1` 保留：560,337 B 用户日志 + 19:55 / 19:58 两轮 ≈ 34,191 B）；`SDLOG nora2_run.log type=1 size=12903`（本轮日志从偏移 0 写入；单次运行自身超过上限按设计写入空文件，下一次追加再轮转）。结论：512 KiB 上限 + 单代轮转在真机生效，成功路径无回归。
  - 按 `A` 交付路径复核（2026-12-21 20:42/20:43，默认 512 KiB 上限、不设 `_G.S2_LOG_MAX_BYTES`，无 PC/HTTP）：硬关机 15 秒重开 → 打开 Nora 2 → Artemis 启动菜单按 `A` → 帧运行器跑到 `=== READY! Close Nora 2 and hold R while launching a game ===` → HOME → 关闭 Nora 2 → 按住 `R` 启动游戏 → hbmenu（屏幕 SUMMARY Total 未记录；本轮日志为普通追加，未触发轮转）。
  - 说明：`READY` 之后 kaiHEN 驻留，下一次测试前须硬关机 15 秒。

## v1.3.1 — 2026-12-21

discovery 盲搜提速：交付入口 `exploita.lua`（及备用入口 `exploita2.lua` / `core2.lua`）的 delivery 配置块新增 `_G.S2_GROOM_ROUNDS = 1`（`s2_promote.lua` 既有开关，缺省 3）。依据 2026-12-21 的 30 次运行日志（`nora2_run.log`）：discovery 的 `combined-1` / `combined-2` 两轮共执行 44 次，changedBlocks 恒为 0，指针候选全部来自 `combined-0`（`cand_from_init_only=0`）。设为 1 后盲搜（0 候选）只跑 `initial-release` + `combined-0` 两个 snapshot：det 段 14 次盲搜均值 `snapshots=4 / disc=6780ms / Promote=6784ms / AttemptTotal=24881ms` → 单变量实测 `snapshots=2 / disc=2617ms`（每次盲搜约省 4.2 s）；成功路径与 v1.3.0 相同。其余模块与开关不变。

### 交付物

- `release/nora2-semi-untethered-v1.3.1.zip`（JKSV 存档包，25 文件，175,114 字节，SHA-256 `3ef80182596f73314285c387beb807255a749e037078830ae52c9eccd36f9cd2`）——相对 v1.3.0 仅 `exploita.lua` 变化（1829 → 2155 B，新增 `_G.S2_GROOM_ROUNDS = 1` 及说明注释），其余 24 个成员逐字节相同；成员顺序按名排序，时间戳统一为打包时刻 2026-12-21 20:02:00，属性与压缩方式一致（`create_system=0` / `ext_attr=0x01800000` / deflate）。v1.3.0 / v1.2.0 / v1.1.0 / v1.0.0 包保留在 `release/` 中。
- `lua/`：`exploita.lua`、`exploita2.lua`、`core2.lua` 更新（其余不变）；`tools/verify_nora_offline.lua` 增加交付入口断言（delivery 配置块须含 `S2_DET_WAVE` / `S2_SHOT_LOOP` / `S2_SHOT_RUNG = 1` / `S2_REGIME_GATE` / `S2_GROOM_ROUNDS = 1`）；文档更新。

### 真机验证（2026-12-21，Y 模式 `/eval` 单变量轮）

开关组合 = v1.3.0 delivery 配置块 + `_G.S2_GROOM_ROUNDS = 1`（`stage_c_full max_attempts=10` 模板，脚本 `port/build/eval_groom1.py`，未改任何引擎/发布文件；起始 `REGIME GATE level=0x4000` 且 `Heap baseline: counter5=0x36c380 · state=0x4000` 为干净 boot）：

- 19:51 轮（无效，不计入）：起始 `level=0x38000`（非干净 boot，与 2026-12-20 13:14 的 kaiHEN 驻留现象一致）→ 3 次 attempt 全部 `SHOT VERDICT verdict=short`（burst 0→1→2），未进入 discovery → `STOP: no rung left`。硬关机 15 s 后重来。
- 19:55 轮（干净 boot）：attempt 1 一次成功（未触发盲搜）——`SHOT VERDICT verdict=hit`，`LEAK: stats snapshots=2 changedBlocks=5` → 4 候选，candidate 1 anchor node mismatch → candidate 2 `PROMOTE MATCH: target=0x3dbc160000` → `PROMOTION: all 3 objects verified with PID=1` → READY；`TIMING[#1] disc=2647ms qual=14045ms AttemptTotal=32430ms`；`SUMMARY: Prep=1040ms Race=14605ms Promote=16695ms ro_takeover=15450ms | Total=47928ms`。结论：无回归。
- 19:58 轮（干净 boot，盲搜样本）：attempt 1 `SHOT VERDICT verdict=hit`；discovery 只出现 `round=0` / `round=1`（`combined-1` / `combined-2` 出现 0 次），`LEAK: stats snapshots=2 changed=0 changedBlocks=0` → `DISCOVERY FAIL: no pointer candidates` → `TIMING[#1] Prep=1034ms Race=14466ms Promote=2621ms AttemptTotal=20205ms | disc=2617ms`（对照 det 段 14 次盲搜：snapshots=4、disc 均值 6780 ms、Promote 均值 6784 ms、AttemptTotal 均值 24881 ms）；随后重放武装（`attemptLimit` 10→12）→ attempt 2 hit，`combined-0` `changedBlocks=2` → 2 候选，candidate 1 window check failed → candidate 2 `PROMOTE MATCH: target=0x441cd38000` → PID=1 → READY；`SUMMARY: Prep=1067ms Race=14435ms Promote=15153ms ro_takeover=15459ms | Total=66614ms`；`CASE_RESULT STAGE_C_FULL ok=true promoted=true startup=true reason=nil`。结论：`S2_GROOM_ROUNDS=1` 盲搜提速生效，成功路径无回归。
- 离线门禁全过：`luac5.1 -p`（exploita / exploita2 / core2 等）、`tools/verify_nora.sh`（`verify_nora_offline.lua` + `test_s2_aim` 175 + `test_s2_det` 275 + `test_combined_leak` + `test_bootstrap_monitor` + `test_boot_watch.py` 29）、`test_upload_checks.py`、`check_ro_takeover.py`、`py_compile`、`verify-lua-buffers.cjs` 36 项、`upload_resume.py --check`。
- 说明：`READY` 之后 kaiHEN 会驻留，下一次测试前须硬关机 15 秒（19:51 轮即因非干净 boot 无效）。

## v1.3.0 — 2026-12-20

Phase 2 确定性波引擎（CivSwitchFS 1.7.0）在交付入口 `exploita.lua` 中**默认开启**：delivery 配置块新增 `_G.S2_DET_WAVE = true`、`_G.S2_SHOT_LOOP = true`、`_G.S2_SHOT_RUNG = 1`、`_G.S2_REGIME_GATE = true`（与 2.5 轮 `/eval` 验收同一开关组合）。备用入口 `exploita2.lua` / `core2.lua` 同步同一块；模块与其余成员与 v1.2.0 相同。

### 交付物

- `release/nora2-semi-untethered-v1.3.0.zip`（JKSV 存档包，25 文件，174,949 字节，SHA-256 `0a221b610b16f313084afa919ec08f5feadc50a08e5c3af6b02679533e549eff`）——相对 v1.2.0 仅 `exploita.lua` 变化（1520 → 1829 B，新增 4 个 Phase 2 开关），其余 24 个成员逐字节相同；成员顺序按名排序，时间戳统一为打包时刻 2026-12-20 15:28:00，属性与压缩方式一致（`create_system=0` / `ext_attr=0x01800000` / deflate）。v1.2.0 / v1.1.0 / v1.0.0 包保留在 `release/` 中。
- `lua/`：`exploita.lua`、`exploita2.lua`、`core2.lua` 更新（其余不变）；`tools/` 不变；文档更新。

### 真机验证（2026-12-20，Phase 2 开启）

- 上传：Y 模式 HTTP `tools/upload_resume.py <SWITCH_IP> --files exploita.lua --chunk 65536 --force` → 1829 B，`COMMIT rc=0x0`，主机读回 rolling hash 与本地一致（save:/ 无 exploita2.lua / core2.lua，slot A 走 exploita.lua）。
- **按 `A` 交付路径（帧运行器，无 PC/HTTP）全链通过**：HOME 关闭重开 Nora 2 → 启动菜单按 `A` → 帧运行器跑完整条链 → 屏幕 `=== READY! Close Nora 2 and hold R while launching a game ===` → HOME → 关闭 Nora 2 → 按住 `R` 启动 → hbmenu。屏幕 `SUMMARY` 的 Total 数值本轮未记录（2.5 轮 `/eval` 同开关组合参考：`Race=14280ms Promote=11307ms ro_takeover=15114ms | Total=41914ms`）。
- 离线门禁全过：`luac5.1 -p`（exploita / exploita2 / core2）、`tools/verify_nora.sh`（`verify_nora_offline.lua` + `test_s2_aim` 175 + `test_s2_det` 275 + `test_combined_leak` + `test_bootstrap_monitor` + `test_boot_watch.py` 29）、`test_upload_checks.py`、`check_ro_takeover.py`、`py_compile`、`verify-lua-buffers.cjs` 36 项、`upload_resume.py --check`。
- 说明：v1.2.0 的默认关闭路径（v1.1.0 行为）已在 13:56（`/eval`，`Total=66667ms`）与 15:15/15:16（按 `A` → READY → 按住 `R` → hbmenu）复核；本版把 2.5 轮 `/eval` 验证过的开关组合写进交付入口。`READY` 之后 kaiHEN 会驻留，下一次测试前须硬关机 15 秒。

## v1.2.0 — 2026-12-20

Phase 2 确定性波引擎移植（CivSwitchFS 1.7.0）：在 v1.1.0 基础上分步加入 `s2_aim.lua` / `s2_det.lua` 并更新 `s2_main` / `s2_race` / `s2_scan` / `s2_wave`（设计文档见工作区 `port/Phase2-波引擎移植设计-20261220.md`）。**所有 Phase 2 开关默认关闭**：按 `A` 的交付路径与 v1.1.0 行为一致（新模块随包携带，因为 `s2_race.lua` 加载时会 `require("s2_det")`）。

### 交付物

- `release/nora2-semi-untethered-v1.2.0.zip`（JKSV 存档包，25 文件，174,804 字节，SHA-256 `d8e1a4ae15aba40f7339e2499ff8671c5bb9a81578bc8a7077184620d7024f04`）——相对 v1.1.0 新增 2 个成员（`s2_aim.lua`、`s2_det.lua`）并更新 4 个成员（`s2_main.lua`、`s2_race.lua`、`s2_scan.lua`、`s2_wave.lua`），其余 19 个成员内容不变（成员顺序按名排序，时间戳统一为打包时刻 2026-12-20 13:10:00，属性与压缩方式一致：`create_system=0` / `ext_attr=0x01800000` / deflate）。v1.1.0 / v1.0.0 包保留在 `release/` 中。
- `lua/`（18 文件）与 `tools/` 同步；文档更新。

### 仓库同步

- 新增 `lua/s2_aim.lua`（712 行）、`lua/s2_det.lua`（1036 行）；更新 `lua/s2_main.lua`、`lua/s2_race.lua`、`lua/s2_scan.lua`、`lua/s2_wave.lua`；其余 `lua/` 文件不变（`core2.lua` / `exploita2.lua` 保留仓库版加速配置）。
- `tools/`：新增 `test_s2_aim.lua`（175 项）、`test_s2_det.lua`（275 项）；`verify_nora_offline.lua` 增 2.2–2.5 静态断言（语法表 12→14 文件）；`verify_nora.sh` 追加运行两项新单测；`upload_resume.py` 默认清单 12→14 文件（加入 `s2_aim.lua`、`s2_det.lua`）。

### 开关与真机单轮结果（Y 模式 `/eval`，`stage_c_full max_attempts=2`）

| 步骤 | 开关 | 内容 | 结果 |
| --- | --- | --- | --- |
| 2.2 | `_G.S2_DET_WAVE=true` | pin mini 波（3 worker）+ class-2 burst 页（cmd 400 × 128 对象 = 1 页） | pin 1 波资格化 7440 B；burst 1 页；Race 29115 ms / Total 58945 ms；READY |
| 2.3 | 同上 + `_G.S2_SHOT_RUNG=1` | 确定性 aim/guard dose（4 guard × 2 chunk）、裁掉 5 个控制波、readback 裁决 `SHOT VERDICT` | campaign 0 波；alias 7 步 9 波；`verdict=hit`；Race 18691 ms / Total 46267 ms；READY |
| 2.4 | 同上 + `_G.S2_SHOT_LOOP=true` | readback 裁决 → burst 递进 → hit 重放（`searchBlind` 时同配置重放 2 次） | 2 次尝试（attempt 1 hit 但搜索盲 → 重放 → attempt 2 hit）；单次 Race 14368 ms / Total 66577 ms；READY |
| 2.5 | 同上 + `_G.S2_REGIME_GATE=true` | regime gate（log-only）：run 起始水位门 + `Heap baseline:` + cleanup 后 `REGIME:` 行 | gate `level=0x4000 target=0x40000, no phase to run.`；`REGIME: start=0x4000 before=0x4000 end=0x8000 pin=0x8000 · pages: candidate=0p slots=+4p · carve=one · alias=aliased miss=hit`；attempt 1 命中，Race 14280 ms / Total 41914 ms；READY |

### 说明

- **默认路径真机复核（2026-12-20 13:56，Y 模式 `/eval`，发布版 `lua/` 14 文件，`stage_c_full max_attempts=2`，无任何 Phase 2 开关）**：attempt 1 一次通过——campaign 6 波（`extent-present → negative → positive`，`can=0 chg=[canary]`，`T2 CAMPAIGN total_ms=11573 waves=6 canary=true`），alias bucket `0x14a0000` 未命中后轮转到 `0x13b0000`（7+7 波，`RACE[#1] HIT 39849ms`），discovery 1 个指针候选（`best=0xf43e00000`），`PROMOTION: all 3 objects verified with PID=1`，HEN `pid=212`，`=== READY! ===`；`SUMMARY: Prep=1017ms Race=38824ms Promote=11588ms ro_takeover=15124ms | Total=66667ms`；`CASE_RESULT STAGE_C_FULL ok=true promoted=true startup=true reason=nil`。结论：默认关闭的 Phase 2 模块不影响交付路径。
- **按 A 交付路径真机复核（2026-12-20 15:15/15:16，发布版 `lua/` 14 文件经 Y 模式 HTTP 上传 `COMMIT rc=0x0`、主机读回哈希 14/14 一致；帧运行器在机上跑，无 PC/HTTP）**：HOME 关闭重开 Nora 2 → 启动菜单按 `A`（`exploita.lua`）→ `s2_main` 帧运行器跑完整条链 → 屏幕出现 `=== READY! Close Nora 2 and hold R while launching a game ===`；随后 HOME → 关闭 Nora 2 → 按住 `R` 启动游戏 → 进入 hbmenu。全链验收通过（屏幕 `SUMMARY` 的 Total 数值本轮未记录）。
- **操作注意**：kaiHEN 晋升成功（`READY`）后仅用 HOME 关闭并重开 Nora 2 时，kaiHEN 仍驻留；此时再跑默认路径会出现 campaign 的 `extent-present` 控制波始终不晋级（2026-12-20 13:14 实测 2 次 attempt × 13 波均 `win=true can=1` 但 `extentQualified=false`，无 POSITIVE 行）。硬关机 15 秒清掉后同一套文件立即恢复正常（13:28 诊断轮 campaign 6 波 + alias HIT；13:56 全链通过）。因此 `READY` 之后的下一次验证必须先硬关机 15 秒（与 TESTING 第 1 节第 6 条一致）。
- 参考的 drain 阶段（读填充 + write-park）未移植：Nora 2 fresh 进程 counter[3]=0x4000 ≤ target 0x40000，gate 恒在带内 no-op。
- 2.6（线程冻结）为条件项，未做（2.1 只读探针显示进程仅 3 个原生线程）。
- 离线门禁：`./tools/verify_nora.sh` 全过（`verify_nora_offline.lua` 全部断言、`test_s2_aim.lua` 175、`test_s2_det.lua` 275、`test_combined_leak.lua`、`test_bootstrap_monitor.lua`、`test_boot_watch.py` 29）、`test_upload_checks.py`、`check_ro_takeover.py`、`py_compile`、`luac5.1 -p lua/*.lua`（18 文件）、`upload_resume.py --check`（14 文件）。

---

## v1.1.0 — 2026-12-20

提速版本：在 v1.0.0 的按 `A` 交付路径上，把 **按 `A` → `READY`** 的实测耗时从约 80–98 秒降到 **51.7 秒（单次 attempt 命中）**；交付链其余行为不变（按 `A` → READY → 按住 `R` → hbmenu 复核通过）。

### 交付物

- `release/nora2-semi-untethered-v1.1.0.zip`（JKSV 存档包，23 文件，143,811 字节，SHA-256 `3fbc18026d6d8b76411a8d6c0e66e764aace48ca0bd68f0097f8adb682659c07`）——相对 v1.0.0 只更新 7 个 Lua 成员（`exploita.lua`、`s2_kaihen.lua`、`s2_kh_ro.lua`、`s2_main.lua`、`s2_promote.lua`、`s2_race.lua`、`s2_wave.lua`），其余 16 个成员逐字节不变（成员顺序、时间戳、属性与压缩方式一致）。v1.0.0 存档包保留在 `release/` 中。
- `lua/`（16 文件）同步；`tools/boot_watch.py`、`tools/test_boot_watch.py` 同步；文档更新。

### 实测（2026-12-20，真机 Y 模式 `/eval` 单变量轮次 + 按 `A` 交付验收）

| 轮次 | 改动 | attempt | Race | Promote | Stage C | Total |
| --- | --- | --- | --- | --- | --- | --- |
| R28 | `s2_kaihen.set_pointer` 合并校验 | 3/10 | 25063 ms | 32982 ms | 16338 ms | 140875 ms |
| R29 | `gate.step` 去掉无用 epoch 读 | 1/10 | 27158 ms | 39759 ms | 15144 ms | 83159 ms |
| R30 | `S2_SKIP_PERIOD_PROBE=true` | 2/10 | 27095 ms | 23397 ms | 15200 ms | 101969 ms |
| R31 | `S2_SKIP_ALIAS_REQUAL=true` | 2/10 | 38673 ms | 11778 ms | 15183 ms | 105675 ms |
| R32 | 按 `A` 交付路径（`exploita.lua` 启用上述两项） | 1/1 | 24608 ms | 11439 ms | 14521 ms | **51739 ms** |

v1.0.0 基线（第 16 / 18 轮）：Race 23–40 s、Promote ~31 s、Stage C ~24.5 s、Total ~80–98 s。

### 改动明细

- **`s2_kaihen.lua` — `set_pointer` 合并校验（R28）**：原先每次调用先读 0x30 字节数据描述符、再写指针、再读回 8 字节指针（每次 3 次 storage IPC）。改为：指针相同直接返回（仅数据读 1 次 IPC）；指针变化时写指针后一次读回 0x30 字节描述符，同时校验头（`dataOffset`、`0x4000`、`+0x11==1`）与 `+0x20` 处的指针回读。语义不变；Stage C 的 gate 轮询中大量同指针读从 3 IPC 降为 1 IPC（约 −4 s）。
- **`s2_kh_ro.lua` — `gate.step` 内层循环去掉无用 `epoch` 读（R29）**：每轮迭代少 3 次 IPC（约 −1.2 s；`launch.loop` 4608→4076 ms、`drain` 4022→3399 ms）。
- **`s2_kh_ro.lua` — RO 诊断改为 opt-in（R27）**：成功路径的 `diag_ensure` / `diag_full base` 仅在 `_G.S2_KH_DIAG == true` 时运行；bootstrap 失败时仍自动启用（`not bootOk and _G.S2_KH_DIAG ~= false`）保留失败样本。
- **`s2_promote.lua` — `_G.S2_SKIP_PERIOD_PROBE = true`（R30）**：Nora 2 上 0x28000 控制块读回恒为 `matchPrime=false`（7/7 成功日志），4 波探测（前缀 `{0xC2,0x80,0x02}` ×2 + 零 ×2，约 7.7 s）必然回退到 `0x500000` 桶周期。跳过控制块读与 4 波探测，直接走原回退路径（invalidate candidate → 校验 prime 读回 → `build_candidate_plans(0x500000)`）。Promote 39.8→23.4 s。默认关闭；`exploita.lua` / `exploita2.lua` / `core2.lua` 交付配置与 `boot_watch.py` `stage_c_full` 模板开启。
- **`s2_promote.lua` — `_G.S2_SKIP_ALIAS_REQUAL = true`（R31）**：discovery 每轮结束已重读 alias 前缀校验 `prime_hex`，额外的 alias 头重装（3 步 × 2 拷贝 = 6 波，约 11.5 s）冗余。跳过前先读 `candidate_handle` 在 `ALIAS_OFFSET` 的 16 字节，== `prime_hex` 才跳过；不等则回退 `requalify_alias()` 原路径。Promote 23.4→11.8 s（`qual` 20.8→9.1 s：剩 3 波 address-1 / alias-1 / retained-array 校验 + 开销）。默认关闭，开启位置同上。
- **诊断与计时（Phase 0，仅日志）**：`s2_main.lua` TIMING 行增加 `waves / alias / promPrep / disc / qual` 分段；`s2_wave.lua` / `s2_race.lua` 每波 `ms=…(d/g/w/a/c) xs=…` 与 `T2 ALIAS` / `T2 CAMPAIGN`；`s2_kh_ro.lua` `T2C` 里程碑；`s2_promote.lua` `LEAK: window score` 只读采样（无决策读取）。
- **`tools/boot_watch.py`**：`stage_c_full` 新增 `--attempts 1..10`（默认 1；同 boot 安全清理后重试，仅用于 Stage C 验证轮次）；模板开启 `S2_SKIP_PERIOD_PROBE` / `S2_SKIP_ALIAS_REQUAL`；`test_boot_watch.py` 29 项。

### 验证

- 2026-12-20 10:49（R32，按 `A` 交付路径，无 PC/HTTP）：干净启动 → 按 `A` → 屏幕 `SUMMARY: Prep=975ms Race=24608ms Promote=11439ms ro_takeover=14521ms / Total=51739ms`、`=== READY! Close Nora 2 and hold R while launching a game ===`（attempt 1 命中；`HEN pid=210 proto=14 layeredfs phase=10 binding=0x63e9e0b000`）。
- 随后 HOME → 关闭 *Nora 2* → 按住 `R` 启动游戏 → **进入 hbmenu**（与 v1.0.0 行为一致）。
- 未命中时仍按 v1.0.0 的进程内重试（最多 10 次）；2026-12-20 的 `stage_c_full` 轮次中 attempt 1 多在 discovery 阶段失败（R28 / R30 / R31），attempt 2–3 命中；一次失败 attempt 约 +35–39 s。
- 离线门禁全部通过：`./tools/verify_nora.sh`（29 项）、`upload_resume.py --check`（12 文件）、`test_upload_checks.py`、`check_ro_takeover.py`、`py_compile`、`luac5.1 -p lua/*.lua`。

---

## v1.0.0 — 2026-12-19

首个达到预期目标的版本：**Switch 2 上，只用主机本身，打开 *Nora 2 Demo*，按 `A` 启动，最终进入 kaiHEN（`READY`），可重复；之后按住 `R` 启动游戏进入 hbmenu，不按 `R` 正常进游戏。**

### 交付物

- `release/nora2-semi-untethered-v1.0.0.zip`（JKSV 存档包，23 文件，SHA-256 `83cf7ebf5b682c55b171278362009c72b426fcc62a1d1895ac665d96aa2843d6`）
- 主机端源码 `lua/`（16 文件），工具 `tools/`，文档 `docs/`

### 最终态（第 18 轮）

- **按 `A` 交付路径**：`exploita.lua`（Slot A）写入 delivery 配置块（`S2_HOLE_READ_SIZE=0xC0000`、`S2_USE_PIN_SESSION=true`、`S2_VERIFY_THREAD_UNMAP=true`、`S2_SKIP_ALIAS_HEALTH=true`、`S2_QUIET_THREAD_LOG=true`、`S2_KH_ALLOW_CHAIN=true`、`S2_KH_WAKE_HOLD_MS=1`、`S2_ALIAS_BUCKET_START=1`、`S2_EW_DIAG=true`、`S2_CURRENT_STAGE="full"`）并设置 `_G.S2_AUTORUN_MAIN = true`；`core.lua` 加载原版 n2h 原语后 `pcall(require, "s2_main")`，帧运行器用 `onEnterFrame` 逐帧跑完 Stage A→B→C，期间无 PC/HTTP 依赖。
- 界面：纯文本帧运行器（`s2_main` 的 `flush_new_lines`，每 22 行清屏），启动器标题为 `switch-artemis-launcher (Nora 2 + kaiHEN)`。
- 验收：第 18 轮 attempt 1 `STAGE B COMPLETE: fsp-srv promoted to PID=1 & endpoint retained!`、`SUMMARY: Prep=981ms Race=23250ms Promote=30914ms ro_takeover=36ms / Total=55396ms` → `=== READY! Close Nora 2 and hold R while launching a game ===`；之后 HOME 关闭 Nora 2、按住 `R` 启动 → hbmenu。

### 本轮加入的修复与改动

- **FS worker 句柄偏移修正**（第 16 轮）：`bind_kh_api_workers` 导出真实 KThread 句柄时先试 `ThreadType+0x1B0`，再回退 `+0x1B8`（fsp-srv 固件 SDK 布局是 `+0x1B0`=handle、`+0x1B8`=tid，与游戏自身 SDK 相反）。此前传假句柄，导致 kaiHEN 在 R 启动的 ParkGate 阶段取消“假 worker”时整机冻结。
- **`pthreadJoin` 必须是真实 SDK 入口**（第 8 轮定位）：`BootstrapArgs` 中 `pthreadCreate = PTHREAD_CREATE (0x47B784)`、`pthreadJoin = PTHREAD_JOIN (0x47B790)`；占位存根会让 bootstrap 在 `op=5` 以 `0x1759` 失败。`pthreadTryWait = 0`（20261219.1 bootstrap 不读取该字段）。
- **bootstrap 唤醒协议**：`op∈{2,4}` 由帧运行器按 marker 用 notifier 事件驱动唤醒（`S2_KH_WAKE_HOLD_MS=1`），watchdog `S2_KH_WATCH_MS=20 s`。
- **Stage C 正确性**：RO 接管顺序 terminate 旧 PID → `StartProcess` 新进程 → `LoadNRO bootstrap.bin`（`tools/check_ro_takeover.py` 守卫）；`hen_ctl_acquire` 走 TIPC `mig:usr`；`append_sd_log` 用 SD IPC（`WriteOption=Flush`）写 `sdmc:/kaihen/nora2_run.log`。
- **README / docs 整理**：新增 `docs/INSTALL.md`、`ARCHITECTURE.md`、`OFFSETS.md`、`TESTING.md`、`CHANGELOG.md`、`CREDITS.md`；`tools/` 适配仓库布局（`upload_resume.py` 从 `lua/` 取源、`verify_nora.sh` 以 `lua/` 为工作目录、`check_ro_takeover.py` 指向 `lua/s2_kh_ro.lua`）。
- **存档包清理**：由 42 文件精简为 23 文件（删除 19 个测试/残留文件，保留 16 个运行时 Lua + `save9999.dat` / `saveg.dat` / `system.dat` / `core.lua` / `fsdirect.lua` / `inject.iet` / `proggy.ttf` / `.nx_save_meta.bin` 等）。`main` / `main.npdm` 不再随包携带（Stage C 运行时由 SD 的 `ro/main` 与 CodeFS 的 `main.npdm` 暂存到 `save:/`）。

### 第 19 轮（同日，已回退）

- 尝试把纯文本界面替换为 `onEnterFrame` 仪表盘（`s2_sched.lua` + `s2_ui.lua`，进度条/阶段/百分点）。遇到两个问题：Y 模式 `/eval` 未先设 `package.path` 就 `require("s2_ui")` 导致游戏崩溃；`e:tag` 图层与 launcher 控制台层重叠叠字。
- 决定**整体回退到第 18 轮纯文本界面**，只保留 `inject2.lua` 等处的 **NORA 2** 文案（`switch-artemis-launcher (Nora 2 + kaiHEN)`）。主机上删除 `s2_sched.lua` / `s2_ui.lua`；`s2_main.lua`、`s2_kh_ro.lua` 等恢复为第 18 轮版本并通过全部离线门禁。

### 仓库整理（2026-12-20）

- `lua/` 源码文件头注释由 `Seedsow Lullaby` 改为 `Nora 2 Demo`：10 个 `s2_*` 模块的 `Target:` 行、`s2_main.lua` 标题、`core2.lua` 头注释与 `s2_prim.lua` 偏移表节标题（仅注释）。
- SD 诊断日志文件名由 `/kaihen/seedsow_run.log` 改为 `/kaihen/nora2_run.log`（`s2_main.append_sd_log` 默认路径；`opts.sdLogPath` 仍可覆盖）。除上述注释与日志路径外，代码与第 18 轮一致，全部离线门禁通过。
- 存档包 `release/nora2-semi-untethered-v1.0.0.zip` 按原成员元数据（时间戳、属性、压缩方式、顺序）重新打包：相对最初 v1.0.0 存档包，10 个 Lua 成员内容更新（`s2_*` 文件头注释与 `s2_main.lua` 日志路径），其余 13 个成员逐字节不变；最终 SHA-256 `83cf7ebf5b682c55b171278362009c72b426fcc62a1d1895ac665d96aa2843d6`，140,696 字节（`core2.lua` 不在存档包内）。
- 源码注释中仍保留的 “Seedsow” 字样均为有意引用（上游署名、上游源文件对照、`probe-reserved-gap-seedsow.cjs` 等上游源文件名）。

---

## 迭代时间线

### 2026-12-12 — 移植起点

- 以 `seedsow-semi-untethered v1.0.2`（*Seedsow Lullaby*，GPL-2.0）的 Lua 5.1 实现为蓝本，抽取 `inject2` / `exploita` / `s2_*` 模块。
- 反汇编 Nora 2 `sdk.bin` / `main.bin`：`.dynsym` 导出符号 + svc 桩逐个确认，重新标定 SDK/MAIN 偏移；发现三处调用约定差异（`svc #0x06` 返回值仅 32 位、`svc #0x21/#0x22` 参数顺序、`svc #0x26` 实为 `svcBreak`）。
- 确认游戏内无原生线程，`pthread_create` 不可直接用。

### 2026-12-13 — pthread 路线失败

- 直接走 pthread 创建 worker 的方案全部失败（进程 reset / 无输出）。当晚结论为“线程创建路线不可行”。（次日推翻）

### 2026-12-14 — 线程 ROP 帧与 Stage B 主体

- **重大突破**：使用 `ThreadManager::CreateThread` 7 参 + `CreateAliasStackUnsafe` 构造线程 ROP 帧（`create_thread_with_frame`，含 AF860 pivot 与 `longjmp` 帧切换），线程层稳定；推翻 12-13 的结论。
- 真实 save CMIF 会话打通（单波 `shape=10`）；P2 全部控制波（abort-control → abort-hole-control → extent-absent → extent-present → negative → positive）与 positive canary redirect 真机通过。
- `ClearEvent` 修复成功，alias 7 步安装推进到 3/7。
- 关键教训：不要用 `0x180000` 慢读做 abort-control；不要延后 commit 使其晚于 hole（会反转 fsp-srv 锁顺序）；extent-present 不能跳过；关闭 `[thread]` 刷屏保留 `[EW]` 诊断。

### 2026-12-15 — 稳定性与审计

- 两轮代码审计修复；`first settle` 修复 abort-hole-control。
- 定位多个时序问题：同 boot 第 3 波卡在 masterGate `SignalEvent`（→ 每 boot 最多 2 波的红线）；alias step1 的 no-abort 来自 `bottleneckFinished` 提前置 1；guard1 时序与 margin 不足。
- 多波稳定性与 pin 资格化（`qualify_and_promote`）；88→98 条测试日志复盘。

### 2026-12-16 — REA 静态分析、入口并发修复、首次 Stage B 成功

- REA 静态分析 `sdk.bin` 线程状态机：`WaitThread` 丢弃 `UnmapAliasStack` 返回值（→ `verify_unmap` 用 `svcQueryMemory` 自证）、`CreateAliasStackUnsafe` 失败触发 `AbortImpl`、`ChangeThreadPriority` 路径等。
- 入口并发事故与修复：`S2_AUTORUN_MAIN` 改为显式 `true` 才自动启动。
- Stage B 单次成功（22:11）、带完整诊断的有效成功（22:34），首见 `PROMOTE MATCH`、`STAGE B COMPLETE`。
- Stage C 只读探测启动；发现 `MAX_NEIGHBORS=7`、SD 权限、domainSession 句柄生命周期等。

### 2026-12-17 — Stage B 回归与 combined-leak

- 移植上游最新 `combined-leak` 扫描实现；SD preflight 诊断；Stage B + SD preflight 首次全通过（22:15）；准备 fsp-srv 静态分析。

### 2026-12-18 — Stage C 同步版

- `stage_c_preflight` / `stage_c_full` 用例就绪；成功率复核（一次 attempt 的 Stage B 通过率约 10%，35 次运行 → 2 次 anchor 通过，分布在 12–18）。
- `s2_kaihen` / `s2_kh_ro` 完成 API worker 绑定、donor 暂存、gate 交换、RO 接管、`BootstrapArgs` 432 字节装配与 op 序列驱动。

### 2026-12-19 — 真机轮次 1–19

| 轮次 | 内容 |
| --- | --- |
| 早间探针 | 屏幕探针：`n2h.log` 可见，但文字只在 `/eval` 返回后刷新。`io_probe`：`io.open("sdmc:/...")` 崩溃游戏，`save:/` 安全（约 0.35 ms/行，`CommitSaveData` 约 11 ms）。流式 trace `@T ` 上线。 |
| 1–7 | Stage C 调试：`read_fs` 提前返回、gate 交换时序、`KAIHEN ERROR` 定位；第 4 轮定位 `op=4 0xea01` + `gateRestore=0x1759` 根因（host 在陈旧 `ep.pointer` 上提前返回）。 |
| 8 | **首次 PC 驱动 `op=10 result=0x0 pid=223 gateRestore=0x0`** → `READY`。发现 `bootstrap.bin` 不读取 `args+0x110`（`pthreadTryWait`），但 `pthreadJoin` 必须是真实入口。 |
| 9–15 | `READY` 后冷启动黑屏冻结调查：定位为 HEN 常驻进程导致；`TerminateProcess` HEN 后冷启动正常；换上游 20261201.1 仍冻结；切换到 fork 20261219.1（LayeredFS Ready）后按住 `R` 可进入 hbmenu，但不按 `R` 仍冻结。 |
| 16 | **修复 FS worker 句柄偏移**（先试 `+0x1B0` 再 `+0x1B8`）：7 个 API worker 真 KThread 句柄导出成功 → 按住 `R` 启动 → **hbmenu**。 |
| 17 | 修复后不按 `R` 启动 → **正常进入游戏**（无冻结）。 |
| 18 | **交付路径**：`exploita.lua` delivery 配置块 + 帧运行器；attempt 1 `Total=55396ms` → `READY`；按住 `R` → hbmenu。 |
| 19 | 仪表盘 UI 尝试 → `require` 崩溃与图层叠字 → 回退第 18 轮纯文本界面，保留 NORA 2 改名。 |

- 同日：JKSV 存档包整理（42 → 23 文件）并命名为 `nora2-semi-untethered-v1.0.0.zip`；本仓库与文档建立。

---

## 已知限制（v1.1.0）

- 仅验证于 Switch 2（Ounce）+ *Nora 2 Demo* `010012900d38a000` + kaiHEN 20261219.1（SeanHeuc fork）；其它游戏/版本/固件不保证。
- Stage A/B 的 ROP gadget 与 SDK 偏移与 Nora 2 Demo 的 `main` / `sdk` 镜像一一对应，不适用于其它 title。
- 单次 attempt 有概率失败（阶段漏斗见 TESTING.md），由帧运行器自动重试（`BASE_ATTEMPTS = 10`，每个 attempt 约需数十秒到 1 分钟）。
- Stage C 的 fsp-srv 运行期布局（线程环、waiter 表、vptr 差）来自实机只读探测；固件更新后可能需要重新探测。
- v1.1.0 的提速集中在 Stage B Promote（跳过 10 个无效/冗余波）与 Stage C 的 IPC 往返；**Stage B 的 Race 仍约 25 s**（控制波 campaign + alias 7 步安装，旧波引擎），是下一步优化的主要目标。
