# 测试与验收（TESTING）

本文说明如何在不冒风险的前提下回归本项目：**离线门禁 → 真机用例 → 记录 → 验收**。日常使用者只需要 [INSTALL.md](INSTALL.md)；本文面向想复现结果或继续开发的人。

> 文中出现的 `port/build/...` 是作者本地开发工作区里的测试脚本路径，不在本仓库内；复现时按本文的命令自行编写等价脚本即可。

---

## 1. 红线（真机测试必须遵守）

1. **只通过 `/eval` 运行隔离脚本**，不要为了“测一下”去改 `exploita.lua` 或按 `A`，除非明确进入交付验收。
2. **不改 `bootstrap.bin`**；**不照搬 Seedsow 的偏移**（`s2_prim.OFFSETS` 已是 Nora 2 值，见 [OFFSETS.md](OFFSETS.md)）。
3. **每轮只改一个变量**；改变量前先确认 `_G.N2_SETUP == nil`（已 setup 或旧进程失败过就先完整重启）。
4. **同一 boot 最多 2 次正式 wave**；第 3 次起必须重启游戏，避免残留状态。
5. **入口并发禁令**：诊断 `/eval` 不得同时触发 `s2_main` 自动帧运行器和同步 `M.run()`。`S2_AUTORUN_MAIN` 只有显式为 `true` 才自动启动；隔离测试用 `boot_watch.py` 的 `stage_*` 用例，或先把它设为 `false`。
6. **硬关机规则**：出现 `STOP: retry unsafe`、`STOP: Stage C failed`、超时/卡死、整机冻结，或 **promotion / RO takeover 成功之后**，长按电源 15 秒硬关机。普通安全失败（`STOP: max attempts` 且 cleanup 已验证）可按 HOME 关闭游戏后重开。**`READY` 之后不要只用 HOME 重开再测**：kaiHEN 会驻留，默认路径的 campaign 会卡在 `extent-present`（2026-12-20 13:14 实测 2×13 波 `win=true can=1` 但从不晋级；硬关机 15 s 后同一套文件 13:28/13:56 立即恢复）。
7. **连接重置**：重开游戏后按 `Y` 重新进入 HTTP 模式。若 ping 通但 8080 超时、画面停在进程界面，先按 HOME 返回主界面并关闭游戏（是 Nora 2 进程内卡住，不是整机死锁）。
8. **Y 模式 `/eval` 必须先设 `package.path`**，再 `require` 任何模块：

   ```lua
   package.path = "save:/?.lua;save:/lib/?.lua;" .. (package.path or "")
   ```

   否则 `require("s2_ui")` 之类的调用会直接让游戏崩溃（第 19 轮实测）。
9. **`io.open` 只对 `save:/` 安全**；`io.open("sdmc:/...")` 会直接让游戏崩溃（2026-12-19 实测）。写 `sdmc:` 只能走已跟踪的 SD 句柄（`append_sd_log`）。
10. **上传必须 COMMIT 成功**：`python3 tools/upload_resume.py <SWITCH_IP> --files ... --chunk 65536` 输出 `COMMIT rc=0x0`；大文件必须 `--chunk 65536`。
11. **每次真机测试都要记录**：用 `python3 tools/log_test.py ...` 追加到 `tools/test_log.md`（已 gitignore），**只追加、不覆盖**。
12. **不要并发 `/eval`**：链在跑时不要同时发第二个 `/eval`。

> 屏幕刷新特性：Artemis Lua VM 里 `e:tag` 画的文字**只在整个 Lua 返回后才刷新**。所以同步 `/eval` 内打印的“面包屑”不会在运行中逐行出现，不能用来定位中途冻结；需要中途可观测性时用 `--trace on` 的流式 `@T ` 行（`boot_watch.py` 会边跑边读 `/eval` 连接）。

---

## 2. 离线门禁（无需主机）

全部命令在仓库根目录执行。需要 `lua5.1`（默认 `$HOME/.local/bin/lua5.1`，可用 `LUA_BIN` 覆盖）与 Python 3。

```bash
# 1) 一键门禁：verify_nora_offline.lua + test_s2_aim.lua (175 项) + test_s2_det.lua (275 项) + test_combined_leak.lua + test_bootstrap_monitor.lua + test_boot_watch.py (29 项)
./tools/verify_nora.sh

# 2) 上传器与本地上传清单（默认 14 文件）
python3 tools/upload_resume.py --check
python3 tools/test_upload_checks.py

# 3) Stage C RO 接管顺序守卫（terminate → StartProcess → LoadNRO）
python3 tools/check_ro_takeover.py

# 4) Python 语法
python3 -m py_compile tools/*.py

# 5) Lua 语法（逐文件）
for f in lua/*.lua; do luac5.1 -p "$f" || exit 1; done

# 6) SD 卡布局（插卡到电脑后）
python3 tools/check_kaihen_sd.py /Volumes/<SD_CARD> --strict
```

| 门禁 | 覆盖内容 |
| --- | --- |
| `verify_nora_offline.lua` | 18 个 Lua 文件的语法、CMIF 包格式、ROP worker 帧槽位（含 `G_STORE`/`G_CALL3_VOID` 槽）、关键守卫（fail-closed `S2_KH_ALLOW_CHAIN ~= true`、SD 清单、watchdog）、入口 delivery 配置块（`exploita.lua` / `exploita2.lua` / `core2.lua`）、Phase 2.2–2.5 静态断言（默认关闭门控、pin/burst/shot loop/regime 接线） |
| `test_s2_aim.lua` | `s2_aim.lua` 纯函数单测 175 项：几何预测、aim 阶梯、shot 计划与裁决、burst 档位、regime 格式化（参考 `tools/test-log-state.mjs` 向量逐字对照） |
| `test_s2_det.lua` | `s2_det.lua` + 2.2–2.5 接线单测 275 项：pin 代价学习、readback 裁决、shot loop 场景、regime gate 门控/失败路径 |
| `test_combined_leak.lua` | leak 候选扫描：指针下界、非指针样本、低地址指针 |
| `test_bootstrap_monitor.lua` | bootstrap 状态机：`op` 序列、marker 唤醒、超时判定 |
| `test_boot_watch.py` | `boot_watch.py` 的 29 项自测（用例模板、`stage_c_full` 的 `max_attempts` 选项、清理检测、trace 解析、重启策略等） |
| `check_ro_takeover.py` | `s2_kh_ro.lua` 中 `LoadNRO` 必须晚于旧 RO `TerminateProcess` 与新进程 `StartProcess` |
| `test_upload_checks.py` | `upload_resume.py` 的源码上限/线路长度检查、`--check` 清单一致性 |
| `check_kaihen_sd.py` | SD 卡 `/kaihen/bin/{bootstrap.bin,ro/main,hen/main,game/main}` 必备文件与大小/头校验 |

---

## 3. 真机前置条件

- Switch 2（Ounce），*Nora 2 Demo* `010012900d38a000`，已按 [INSTALL.md](INSTALL.md) 放好 SD 卡 `kaiHEN 20261219.1` 与 `save:/` 文件。
- 游戏内按 **`Y`** 进入 HTTP 模式（8080 端口，`/eval`），主机与 PC 同一局域网。
- 测试前关闭主机自动休眠，或每隔几分钟按一下手柄保持唤醒。
- 每个用例开始前主机端 `_G.N2_SETUP == nil`（`boot_watch.py` 会先发 `CLEAN_SETUP` 探针检查）。

---

## 4. 真机用例（`tools/boot_watch.py`）

PC 端测试器：通过 `/eval` 在主机内加载 `save:/s2_prim.lua` 等模块并运行指定阶段。每次调用都是一个**干净模板**，自带 `package.path` 前缀与 delivery 同款配置块。

```bash
# 查看所有参数
python3 tools/boot_watch.py --help

# 例：Stage C 全流程（含 RO 接管与 bootstrap），1 个 boot
python3 tools/boot_watch.py <SWITCH_IP> --case stage_c_full --boots 1

# 例：Stage B 单波回归
python3 tools/boot_watch.py <SWITCH_IP> --case stage_b --boots 1

# 例：带 trace 流式日志（默认 on），原始响应落到 tools/raw_logs/
python3 tools/boot_watch.py <SWITCH_IP> --case stage_c_full --trace on
```

| 用例 | 作用 |
| --- | --- |
| `stage_b` | Stage A setup + 单次完整 Stage B（控制波 → alias → leak → anchor → promote） |
| `stage_c_preflight` | promotion 之后仅做 Stage C 只读探测（SD 清单、线程环、API worker 分组、vptr/handle 布局），不改状态 |
| `stage_c_full` | Stage B → Stage C → RO 接管 → `LoadNRO bootstrap.bin` → HEN `op=10` → `READY` |
| `alias_two` | 连续两次 alias 安装测试 |
| `abort_three` | 三个 abort 控制波回归 |
| `abort_no_snapshot` / `abort_no_gate_memset` | abort 根因定位（关闭特定步骤的对照） |
| `thread_stress` | 仅线程 ROP 帧 create/join 压测（不跑 wave IPC） |
| `phased_abort` | 分阶段 abort（ARM/SIGNAL/JOIN） |
| `setup_wave1` | 仅 Stage A setup + 第一波 |

常用选项：

- `--cases a,b,c --boots N`：多个用例跨 boot 轮转（`--boots 0` 无限）。
- `--pin-session split|shared`、`--thread-priority`、`--hole-read-size`、`--alias-bucket-start 1..5`：单变量对照。
- `--wake-hold-ms`：Stage C bootstrap 唤醒保持预算（0..1000，默认 1）。
- `--attempts 1..10`：`stage_c_full` 的 `M.run` `maxAttempts`（默认 1）。>1 时单轮 `/eval` 内失败 attempt 经安全清理后自动重试（与按 `A` 交付路径同款；2026-12-20 起仅用于 Stage C 验证轮次）。`stage_c_full` 模板同时开启 `_G.S2_SKIP_PERIOD_PROBE = true` 与 `_G.S2_SKIP_ALIAS_REQUAL = true`（见 §6）。
- `--stage-c-preflight-timeout` / `--stage-c-full-timeout`：`/eval` 超时（默认 240 / 600 秒）。
- `--resume-after-preflight on|off`：preflight 通过后是否在同一 promoted 进程上继续 Stage C（默认 on）。
- `--trace on|off`、`--trace-stall-timeout`：流式 `@T ` trace 与 stall 中止。
- `--raw-dir`：完整 `/eval` 响应与 trace 的落盘目录（默认 `tools/raw_logs/`，已 gitignore）。

**用例结束后的重启**：`boot_watch.py` 在输出里给出 `STOP: ...` / `CASE_RESULT ...` 提示；按第 1 节规则决定按 HOME 重开还是硬关机。promotion 成功或 RO takeover 之后的 boot 一律硬关机。

`--case stage_c_full` 的典型成功输出（真机）：

```text
STAGE B COMPLETE: fsp-srv promoted to PID=1 & endpoint retained!
...
=== HEN IS RUNNING === waiting ...
=== READY! Close Nora 2 and hold R while launching a game ===
STAGE_C_FULL ok=true promoted=true startup=true ...
```

---

## 5. 记录方式

每次真机测试（包括成功、失败、崩溃、卡住、只读探测）用 `log_test.py` 追加一行结构化记录到 `tools/test_log.md`：

```bash
python3 tools/log_test.py \
  --state "fresh boot" --variable "case=stage_c_full" --stage stage_c_full \
  --result "STAGE_C_FULL ok=true ..." --last-line "=== READY! ... ===" \
  --restart "hard power 15s"
```

字段：`state`（主机/进程状态）、`variable`（单变量）、`stage`（阶段或命令）、`result`（结果摘要）、`last-line`（屏幕最后一行）、`restart`（`no` / `HOME` / `hard power 15s`）、`--c3`/`--c6`（cmd 1009 计数）、`--aim`/`--dose`/`--readback`（Stage B 诊断量）。`test_log.md` 是只追加的历史，被 `.gitignore` 排除在仓库外，可自行保留副本。

---

## 6. 验收标准（v1.1.0）

| 项目 | 判定 | 证据 |
| --- | --- | --- |
| 主机内按 `A` 全自动 | 无 PC/HTTP：菜单 → 按 A → 帧运行器逐帧跑完 Stage B/C → 屏幕出现 `=== READY! Close Nora 2 and hold R while launching a game ===` | 2026-12-20 R32（10:49）：attempt 1 `SUMMARY: Prep=975ms Race=24608ms Promote=11439ms ro_takeover=14521ms / Total=51739ms` → `READY`（`HEN pid=210 proto=14 layeredfs phase=10 binding=0x63e9e0b000`）；v1.0.0：第 18 轮（2026-12-19）`Total=55396ms`（Stage B） |
| `READY` 后按住 `R` 启动 → hbmenu | 关闭 Nora 2 → 按住 R 启动游戏 → kaiHEN ParkGate 取消 7 个真实 FS worker → hbmenu | 2026-12-20 R32 复核；第 18 轮（21:34 复核）；第 16 轮首次打通 |
| 不按 `R` 正常进游戏 | `READY` 后关闭 Nora 2 → 不按 R 启动 → 正常游玩（无冻结） | 第 17 轮（2026-12-19 21:22；v1.1.0 未改该路径） |
| PC 驱动路径仍可用 | `boot_watch.py --case stage_c_full` 到达 `op=10 result=0x0` → `READY` | 第 8 轮、第 16 轮；2026-12-20 R28–R31（`--attempts 10`） |
| 耗时（按 `A` 交付路径） | 单次 attempt 命中约 **52 秒**；每次失败 attempt 约 +35–39 秒 | R32 `Total=51739ms`（Prep 975 + Race 24608 + Promote 11439 + Stage C 14521 + 余量）；v1.0.0 基线：第 16 轮 `Total=97766ms`、R28–R31 分别为 140875 / 83159 / 101969 / 105675 ms |

**v1.1.0 提速点与门控**：
- `_G.S2_SKIP_PERIOD_PROBE = true`：跳过 `0x28000` 桶周期探测（控制块读 + 4 波；Nora 2 上 7/7 成功日志恒为 `matchPrime=false`），直接走原 `0x500000` 回退（invalidate → 校验 prime 读回 → `build_candidate_plans(0x500000)`）。Promote 39.8→23.4 s（R30）。
- `_G.S2_SKIP_ALIAS_REQUAL = true`：跳过 discovery 后的 alias 重装（6 波 ≈ 11.5 s）；跳过前先读 `candidate_handle@ALIAS_OFFSET` 16 字节，`== prime_hex` 才跳过，不等则回退 `requalify_alias()`。Promote 23.4→11.8 s（R31；`qual` 20.8→9.1 s）。
- 两项默认关闭（环境开关门控），`exploita.lua` / `exploita2.lua` / `core2.lua` 的 delivery 配置块与 `boot_watch.py` `stage_c_full` 模板开启。
- `s2_kaihen.set_pointer` 合并校验（每次调用 3 IPC → 指针不变 1 IPC）与 `s2_kh_ro.gate.step` 去掉无用 `epoch` 读：Stage C 24.5→14.5 s（R28 / R29）。
- `_G.S2_KH_DIAG = true` 才在成功路径运行 RO 诊断；bootstrap 失败时仍自动开启（`_G.S2_KH_DIAG ~= false`）。

### Phase 2 确定性波引擎（v1.3.0 起默认开启；2026-12-20 单轮验证）与 discovery 盲搜提速（v1.3.1）

以下开关在 v1.2.0 及以前默认关闭（缺省 = v1.1.0 行为）；**v1.3.0 起交付入口 `exploita.lua`（及备用入口 `exploita2.lua` / `core2.lua`）的 delivery 配置块默认开启 `S2_DET_WAVE` / `S2_SHOT_LOOP` / `S2_SHOT_RUNG=1` / `S2_REGIME_GATE`**，把开关清掉即回到 v1.1.0 行为；**v1.3.1 起同一配置块另设 `_G.S2_GROOM_ROUNDS = 1`**（`s2_promote.lua` 既有开关，缺省 3）；**v1.3.4 起同一配置块另设 `_G.S2_FIRST_WAVE_SETTLE_MS = 0`**（关掉 `s2_race.execute_wave` 每波开头的 500 ms `rt.wait_ms`；`s2_race.lua` 缺省仍 500 ms，`0` 在 Lua 中为真值即跳过）；**v1.3.5 起同一配置块另设 `_G.S2_IPC_FAST = true`**（`s2_rt.rt.wr` 按字符串内容缓存 `N.str_addr(s)+0x18`，`s2_fshlp.fs.send_packet` 在 Lua 侧把 256 B 包补零到 0x200 后单次 `rt.wr` 代替 `rt.memset(0x200)+rt.wr`；两处默认关闭，IPC 内容与最终缓冲区字节不变）；**v1.3.6 起同一配置块另设 `_G.S2_FAST_READ = true`**（`s2_rt.rt.str_all_equal` 字符串判毒、`s2_promote` 的 `read_fs_address_bytes` 单次 rd / `scan_diff` 0x40000 大块读、`s2_scan` inspect 纯 `string.find` + 内联 u64 预过滤、`s2_kh_ro.domain_entries` 0x4000 整表读；只改读路径，候选/日志/写入不变，默认关闭）；**v1.3.7 起同一配置块另设 `_G.S2_WAVE_READ_BATCH = true`**（`s2_race.new_logical_reader` 每 worker 一次 `rt.rd` 缓存 `(nativeCalls + 2) × 8` 结果块，`analyze_wave` / `analyze_pin_wave` 后 join 查询走缓存，`roleDoneFlags` 单次 `rt.rd`；`execute_wave` 波内轮询不变；只改读路径，默认关闭）；**v1.3.8 起同一配置块另设 `_G.S2_KH_READ_FAST = true`**（Stage C 读批量化：`s2_kaihen._endpoint_layer` 指针变化的 `read_fs` 3 → 2 IPC——写指针 + 一次 `ipc_storage_read(dataEntryOffset, (dataOffset - dataEntryOffset) + len)` 合并读描述符与数据并执行同样断言，`arm_endpoint` 7 → 6 IPC；`s2_kh_ro` gate 状态读在几何满足时合并 selections + session 行窗口为一次读（否则回退两次读）、请求头一次读 0x100 并在成功路径复用为请求体；`g.step` 29 → 17 IPC/步；只改读路径，写入/断言/缺省路径不变，默认关闭）。2.2–2.5 单轮验证时叠加在 `stage_c_full` 模板上（Y 模式 `/eval`，`max_attempts=2`）：

| 步骤 | 开关 | 结果（fresh Y 模式单轮） |
| --- | --- | --- |
| 2.2 pin mini 波 + burst 页 | `_G.S2_DET_WAVE=true`、`S2_BURST_PAGE_SCHEDULE={1,2,3,4,5}` | pin 1/5 波资格化（7440 B，预期 7440±192）；burst `target=1 held=1 opened=1 released=0 charged=[0x1000]`；Race 29115 ms / Total 58945 ms；READY |
| 2.3 确定性 shot | `_G.S2_DET_WAVE=true`、`S2_SHOT_RUNG=1` | campaign 0 波；alias 7 步 9 波；`SHOT VERDICT … verdict=hit state=aliased miss=hit`；Race 18691 ms / Total 46267 ms；READY |
| 2.4 shot loop | + `_G.S2_SHOT_LOOP=true`、`S2_SHOT_RUNG=1` | 2 次尝试（attempt 1 hit 但搜索盲 → hit 重放 → attempt 2 hit）；单次 Race 14368 ms / Total 66577 ms；READY |
| 2.5 regime gate（log-only） | + `_G.S2_REGIME_GATE=true` | gate `level=0x4000 target=0x40000, no phase to run.`；`REGIME: start=0x4000 before=0x4000 end=0x8000 pin=0x8000 · pages: candidate=0p slots=+4p · carve=one · alias=aliased miss=hit`；attempt 1 命中，Race 14280 ms / Total 41914 ms；READY |

**默认路径复核（全部开关关闭，发布版 `lua/` 14 文件，2026-12-20 13:56）**：`stage_c_full max_attempts=2`（Y 模式 `/eval`，硬关机 15 s 后 fresh）attempt 1 一次通过——campaign 6 波（`extent-present → negative → positive`，`can=0 chg=[canary]`，`T2 CAMPAIGN total_ms=11573 waves=6 canary=true`），alias `0x14a0000` 未命中轮转到 `0x13b0000`（7+7 波，`RACE[#1] HIT 39849ms`），discovery 1 个候选（`best=0xf43e00000`），`PROMOTION: all 3 objects verified with PID=1`，`SUMMARY: Prep=1017ms Race=38824ms Promote=11588ms ro_takeover=15124ms | Total=66667ms`，`CASE_RESULT STAGE_C_FULL ok=true promoted=true startup=true reason=nil`。注意第 1 节第 6 条：`READY` 之后必须硬关机 15 s 再测。

**按 A 交付路径复核（v1.2.0，2026-12-20 15:15/15:16）**：发布版 `lua/` 14 文件（经 Y 模式 HTTP 上传，`COMMIT rc=0x0`，读回哈希 14/14 一致）→ HOME 关闭重开 Nora 2 → 启动菜单按 `A` → `exploita.lua` → `s2_main` 帧运行器（无 PC/HTTP）→ 屏幕 `=== READY! Close Nora 2 and hold R while launching a game ===` → HOME → 关闭 Nora 2 → 按住 `R` 启动 → hbmenu。

**按 A 交付路径复核（v1.3.0，Phase 2 开启，2026-12-20 15:26/15:27）**：`exploita.lua`（1829 B，delivery 配置块开启 `S2_DET_WAVE` / `S2_SHOT_LOOP` / `S2_SHOT_RUNG=1` / `S2_REGIME_GATE`，经 Y 模式 HTTP 上传 `COMMIT rc=0x0`，读回哈希一致）→ HOME 关闭重开 Nora 2 → 启动菜单按 `A` → `s2_main` 帧运行器（无 PC/HTTP）→ 屏幕 `=== READY! Close Nora 2 and hold R while launching a game ===` → HOME → 关闭 Nora 2 → 按住 `R` 启动 → hbmenu（屏幕 `SHOT CONFIG` / `SHOT VERDICT` / `REGIME` 行与 `SUMMARY` Total 未记录；2.5 轮 `/eval` 同组合参考 `Total=41914ms`）。

**`S2_GROOM_ROUNDS=1` 单变量验证（2026-12-21，Y 模式 `/eval`，`stage_c_full max_attempts=10` 模板 + v1.3.0 delivery 开关 + `_G.S2_GROOM_ROUNDS = 1`，脚本 `port/build/eval_groom1.py`）**：依据 2026-12-21 的 30 次运行日志，discovery 的 `combined-1` / `combined-2` 共 44 次执行 changedBlocks 恒为 0，候选全部来自 `combined-0`。验证轮次——19:51 轮无效（起始 `REGIME GATE level=0x38000` 非干净 boot，3 次 `SHOT VERDICT short` 未进 discovery，硬关机 15 s 后重来）；19:55 轮（干净 boot `level=0x4000`）attempt 1 一次成功：`SHOT VERDICT hit`、`LEAK: stats snapshots=2 changedBlocks=5` → 4 候选 → candidate 2 `PROMOTE MATCH 0x3dbc160000` → PID=1 → READY，`TIMING[#1] disc=2647ms qual=14045ms AttemptTotal=32430ms`，`SUMMARY Total=47928ms`；19:58 轮（干净 boot）盲搜样本：attempt 1 `SHOT VERDICT hit` → discovery 仅 `round=0` / `round=1`（无 `combined-1` / `combined-2`），`LEAK: stats snapshots=2 changed=0 changedBlocks=0` → `DISCOVERY FAIL` → `TIMING[#1] disc=2617ms Promote=2621ms AttemptTotal=20205ms`（det 段 14 次盲搜均值 `snapshots=4 / disc=6780ms / Promote=6784ms / AttemptTotal=24881ms`，每次盲搜省 ~4.2 s）→ replay 10→12 → attempt 2 hit、`combined-0` changedBlocks=2 → 2 候选 → candidate 2 `PROMOTE MATCH 0x441cd38000` → PID=1 → READY，`SUMMARY Total=66614ms`，`CASE_RESULT STAGE_C_FULL ok=true`。结论：盲搜提速生效，成功路径无回归；该值已写入 v1.3.1 delivery 配置块。

**SD 日志上限与轮转（v1.3.2，离线）**：`s2_main.append_sd_log` 追加前用 `M.log_should_rotate(offset, #text, M.log_max_bytes())` 判断——仅当已有文件非空且 `offset + #text > cap`（默认 524288 = 512 KiB；`_G.S2_LOG_MAX_BYTES` 可覆盖，`<= 0` 或 `false` 关闭）时轮转：关闭句柄 → 删除旧 `nora2_run.log.1` → `ipc_rename_file(sdh, "/kaihen/nora2_run.log", "/kaihen/nora2_run.log.1", 0x301, 0x301)` → `ipc_create_file` → 重新以 mode 7 打开从偏移 0 写；任一步失败回退为向原文件追加（不丢日志、不崩）。单次运行自身超过上限时写入空文件，下一轮再轮转。离线覆盖：`tools/test_log_rotation.lua`（20 项：默认上限 / 覆盖 / 禁用 / 边界 / 单次超上限）与 `verify_nora_offline.lua` 3 条静态断言（常量与函数、`.1` 轮转与回退、`s2_main.lua` 无直接 `sdmc` `io.open`）。

**SD 日志上限与轮转（v1.3.2，真机 `/eval` 单变量轮，2026-12-21 20:39）**：脚本 `port/build/eval_logrot.py`（`stage_c_full max_attempts=10` 模板 + delivery 开关 + 单变量 `_G.S2_LOG_MAX_BYTES=4096`），完全关机重开后只按一次 Y（干净 boot）。起始 `REGIME GATE: level=0x4000 target=0x40000, no phase to run.`；attempt 1 一次成功（`SHOT VERDICT … verdict=hit state=aliased miss=hit` → 1 候选 `0x6dc3994000` → `PROMOTE MATCH` → `PROMOTION: all 3 objects verified with PID=1` → READY，`Total=42533ms`，`CASE_RESULT ok=true`）。本轮 `append_sd_log` 执行时旧累积日志 594,528 B + 本轮 12,903 B > 4096 → 轮转：SD 探针 `SDLOG nora2_run.log.1 type=1 size=594528`（旧累积日志改名保留）、`SDLOG nora2_run.log type=1 size=12903`（本轮日志从偏移 0 写起；单次运行自身超过上限按设计写入空文件，下一轮追加再轮转）。无效轮记录：20:15 轮（上传后同 boot，起始 `level=0xd8000`）与 20:34 轮（起始 `level=0x60000`）均 3 次 `short` 未进 promotion、变量未触达；干净 boot 基线为 `level=0x4000`（见 `docs/CHANGELOG.md`）。

**按 `A` 交付路径复核（v1.3.2，2026-12-21 20:42/20:43）**：硬关机 15 秒重开 → 打开 Nora 2 → Artemis 启动菜单按 `A`（无 PC/HTTP，帧运行器；设备为已上传的 v1.3.2：`s2_main.lua` 42,044 B + `exploita.lua` 2,155 B，不设 `_G.S2_LOG_MAX_BYTES` → 默认 512 KiB 上限）→ 屏幕 `=== READY! Close Nora 2 and hold R while launching a game ===` → HOME → 关闭 Nora 2 → 按住 `R` 启动游戏 → hbmenu（屏幕 SUMMARY Total 未记录；SD 日志为普通追加、未触发轮转）。

**v1.3.3（离线 + 真机 `/eval`，2026-12-23）**：v1.3.3-opt 草稿 + P2 修复。离线门禁全过（`tools/verify_nora.sh` exit 0；新增 P2 静态断言 `Stage C: retire wait gated on settle lfPhase >= 10 (P2)`；`luac5.1 -p` 18 个 lua；`upload_resume.py --check` / `test_upload_checks.py` / `check_ro_takeover.py` / `py_compile`；解包后的 v1.3.3 zip 再跑 `verify_nora_offline.lua` 通过）。P2 逻辑 Lua 5.1 模拟：`lfPhase >= 10` → 500 ms；无会话 / 超时 `lfPhase=4` 或 `9` / `lfPhase=nil` / 探针异常 → 2000 ms；`0xea01` → 8000 ms。真机 `/eval` 单轮（2026-12-23 19:30，脚本 `port/build/eval_v133.py`：`stage_c_full max_attempts=10` 模板 + delivery 开关 `S2_DET_WAVE/S2_SHOT_LOOP/S2_SHOT_RUNG=1/S2_REGIME_GATE/S2_GROOM_ROUNDS=1`，无额外单变量，模板自带 `S2_EW_DIAG=true` 与 v1.3.2 轮一致；硬关机 15 s 后重开、等 Artemis 菜单出现只按一次 Y；raw `port/build/raw_logs/20261223-193137-968677-v133.txt`，trace `…/20261223-193024-689731-v133-trace.txt`；上传 `s2_rt/s2_race/s2_kh_ro/s2_main` 4 文件 `COMMIT rc=0x0`，设备 14 文件 rolling hash 与 v1.3.3 一致，`exploita.lua` 2,218 B 已在设备）：起始 `REGIME GATE: level=0x4000 target=0x40000, no phase to run.`（干净 boot）；attempt 1–4 `SHOT VERDICT verdict=hit state=aliased miss=hit` 但 `LEAK: stats snapshots=2 changed=0 changedBlocks=0` → 0 候选 → `DISCOVERY FAIL` → RETIRE（连续 4 次盲搜，属已知 discovery 概率失败，见下条“成功率说明”）；attempt 5 hit → `combined-0 changedBlocks=2`（0x8000→0x651ddc8000、0x38000→0x651ddd8000）→ 2 候选 → `PROMOTE MATCH target=0x651ddc8000 hdr=8 strength=3` → `PROMOTION all 3 objects verified with PID=1` → Stage C → READY；`SUMMARY: Prep=1076ms Race=15331ms Promote=11121ms ro_takeover=12929ms | Total=117695ms`（5 attempts；`TIMING[#5] AttemptTotal=27658ms disc=2664ms qual=8454ms`，attempt 5 alias 8 波含 step2 wave1 `shape=7/8` 重试）。v1.3.3 各项真机确认：`launch.loop iters=9 pendingWaitMs=55 polls=0 mounts=2 swapped=true loopMs=3535`（v1.3.2 4075）；`launch.drain n=12 quiet=3 +3523ms`；`bs.settle500 +8ms`（v1.3.2 +508ms）；`bootstrap record op=10 result=0x0 pid=211 gateRestore=0x0 chanRestore=0x0`；`hen-status[boot] layeredfs(phase=6)` → `hen-status[settle] layeredfs(phase=10 binding=0x652160b000)` → `=== HEN IS RUNNING === waiting 500ms before retiring cache alias (settle lfPhase=10)...` → `retire_wait +506ms`（v1.3.2 2005ms）；`hen-status[post-retire] phase=10`；11-worker 拷贝波单波 1657–1719 ms（v1.3.2 1818–1837 ms），promote 波 1673–1709 ms（v1.3.2 1824–1831 ms）；`ro_takeover` 15438→12929 ms；同口径单 attempt ≈ 38,982 ms（v1.3.2 42,533 ms，−8.3%）。附注：attempt 1 `REGIME` 行 `end=0x4000 pin=0x4000`（v1.3.2 `0x8000/0x8000`，线程缓冲池不再每波 free 的副作用），后续 attempts `Heap baseline state=0x138000`；SD 探针 `nora2_run.log` 84,774 B（默认 512 KiB 上限，未轮转）。按 `A` 交付路径未复核。

**v1.3.4（离线 + 真机 `/eval` 单变量两轮，2026-12-23）**：`exploita.lua` delivery 配置块新增 `_G.S2_FIRST_WAVE_SETTLE_MS = 0`（`s2_race.execute_wave` 开头 `local first_settle_ms = tonumber(_G.S2_FIRST_WAVE_SETTLE_MS) or tonumber(setup.FIRST_WAVE_SETTLE_MS) or 0; if first_settle_ms > 0 then rt.wait_ms(first_settle_ms) end`；每 attempt 11 波 = PIN + 7 alias + 3 promote，原每波 500 ms；`s2_race.lua` 缺省仍 `_G.S2_FIRST_WAVE_SETTLE_MS or 500`）。离线门禁全过（`tools/verify_nora.sh` exit 0；`verify_nora_offline.lua` 新增断言 `delivery v1.3.4: exploita.lua disables per-wave settle`：`_G.S2_FIRST_WAVE_SETTLE_MS = 0` 在 `require "s2_main"` 之前、`s2_race.lua` 缺省 500 ms 与 `first_settle_ms > 0` 守卫不变；126 OK；`luac5.1 -p` 19 个 lua；解包后的 v1.3.4 zip 叠加 `lua/` 再跑 `verify_nora_offline.lua` 通过）。真机单变量两轮（脚本 `port/build/eval_settle.py`：`eval_v133.build(10)` 模板 + delivery 开关 + 唯一变量 `_G.S2_FIRST_WAVE_SETTLE_MS = 0`，生成 3,981 B，与 `eval_v133` 只差 2 行；设备引擎保持 v1.3.3，`exploita.lua` 未上传；每轮硬关机 15 s 后重开、Y 模式 `/eval`，先探针 `PING nil nil nil nil nil`）：轮 1（19:45，raw `port/build/raw_logs/20261223-194515-778728-settle0-trace.txt`，墙钟 47.7 s）：起始 `REGIME GATE: level=0x4000 target=0x40000`（干净 boot）；attempt 1 hit → `LEAK changed=0` → 盲搜 RETIRE；attempt 2 7 步 alias 全 win、`SHOT VERDICT verdict=short state=original miss=total` → `SHOT: short miss; candidate cache restored clean` → `ALIAS: FAIL offset=0x14a0000` → 升 config=2 burst=1；attempt 3 hit → 盲搜 RETIRE（1 次重试波 shape=7/8 → 8/8）；attempt 4 hit → `LEAK changedBlocks=1` → `PROMOTE MATCH target=0x5239d14000` → `PROMOTION all 3 objects verified with PID=1` → READY；`SUMMARY: Prep=1071ms Race=10361ms Promote=9537ms ro_takeover=12828ms | Total=76250ms`；`TIMING[#1] AttemptTotal=14529ms`（v1.3.3 9 波 hit attempt 19212 ms）。轮 2 确认（19:52，raw `…/20261223-195251-437156-settle0-trace.txt`，墙钟 30.6 s）：attempt 1 hit → 盲搜 RETIRE；attempt 2 hit → `LEAK changedBlocks=5` → `PROMOTE MATCH target=0x11711d0000` → `PROMOTION … PID=1` → READY；`SUMMARY: Prep=1058ms Race=10669ms Promote=9497ms ro_takeover=12665ms | Total=48688ms`（1 次重试波 shape=7/8 → 8/8）。波内省时确认：每波 `xs c=` 617–661 → 115–128（`c=create` 含 settle），PIN `a=execute_wave` 685–715 → 177–227，alias 单步 ms ~1690 → ~1180，promote 波 ~1680 → ~1193；11 波成功路径波合计 17838 → 12317 ms（−5521 ≈ 11×502）；同口径单 attempt（attempt1 + ro_takeover）32141 → 27357 console（−4784 ≈ −3.0 s 墙钟）。两轮累计 6 次 attempt：5 hit + 1 short（1/6，short 按设计安全恢复并升 config=2 后命中；v1.3.3 轮 5/5 hit；与历史 det 段约 2/32 short 相容但样本有限）；59 波全部 11/11（PIN 3/3）安全 join，无崩溃/复位。`ro_takeover` 12929 → 12828 / 12665 ms。按 `A` 交付路径未复核；设备 `save:/exploita.lua` 仍为 v1.3.3（2,218 B），v1.3.4（2,679 B）未上传。

**v1.3.5（离线 + 真机 `/eval` 单变量两轮，2026-12-23）**：IPC 快路径 `_G.S2_IPC_FAST = true`（`s2_rt.rt.wr` 缓存 `N.str_addr(s)+0x18`，上限 2048 条 / 256 KiB / 单条 ≤ 16 KiB；`s2_fshlp.fs.send_packet` 补零到 0x200 后单次 `rt.wr`；两处默认关闭，`P.packet()` 仍返回 256 B 并由补零得到与 `memset(0x200)+wr` 逐字节相同的 0x200 字节）。离线门禁全过（`tools/verify_nora.sh` exit 0；`verify_nora_offline.lua` 131 项 OK：4 条快路径断言（两处门控字符串、`P.packet` 256 B、补零后 0x200 且尾部全 0）+ `delivery v1.3.5: exploita.lua enables IPC fast path`（`_G.S2_IPC_FAST = true` 在 `require "s2_main"` 之前且在 settle 行之后）；`luac5.1 -p`；解包后的 v1.3.5 zip 叠加 `lua/` 再跑 `verify_nora_offline.lua` 通过）。真机单变量两轮（脚本 `port/build/eval_ipcfast.py`：`eval_settle.build(10)` 脚本 + 唯一变量 `_G.S2_IPC_FAST = true`，与 v1.3.4 脚本只差 2 行；设备上传 `s2_rt.lua` 47,491 B（sha256 `4625d67e…`）+ `s2_fshlp.lua` 27,461 B（sha256 `ad8917c7…`），`upload_resume.py --chunk 65536` `COMMIT rc=0x0`，回读 save:/ `+ipcfast` 标记；`exploita.lua` 保持 v1.3.3 2,218 B 未上传；每轮硬关机 15 s 后重开、Y 模式 `/eval`，先探针 `PING nil nil nil nil nil`）：轮 1（20:19，raw `port/build/raw_logs/20261223-202006-710740-ipcfast.txt`，traced 33 s）：起始 `REGIME GATE: level=0x4000 target=0x40000`（干净 boot）；3 次 attempt，attempt 1/2 hit 但 `LEAK changed=0` → 盲搜 RETIRE（`RETIRE: invalidated; fresh storage reads the original bytes`），attempt 3 hit → `changedBlocks=2 ptrLike=2` → `PROMOTE MATCH target=0x368dfa8000 hdr=8 strength=3` → `PROMOTION all 3 objects verified with PID=1` → READY；`SUMMARY: Prep=736ms Race=7784ms Promote=8440ms ro_takeover=11136ms | Total=52328ms`（3 attempt 合计 40918 ms）；`TIMING[#3] Prep=736 Race=7784 Promote=8440 AttemptTotal=17082ms | waves=733 alias=7051 | disc=2298 qual=6139`。轮 2 确认（20:23，raw `…/20261223-202327-045104-ipcfast.txt`，traced 17.9 s）：1 次 attempt 直接成功：`changedBlocks=1 ptrLike=1` → `PROMOTE MATCH target=0x3965318000` → `PROMOTION … PID=1` → READY；`SUMMARY: Prep=893ms Race=7751ms Promote=8229ms ro_takeover=11154ms | Total=28191ms`；`TIMING[#1] Prep=893 Race=7751 Promote=8229 AttemptTotal=16993ms | waves=762 alias=6989 | disc=2252 qual=5975`。与 v1.3.4 round 2 成功 attempt（21354 ms）对比：`AttemptTotal` 21354 → 17082 / 16993 ms（−20.0% / −20.4%）；alias 7 波 `install_ms=6457 / 6523`（≈922–932 ms/波，v1.3.4 9057/8 波≈1132 ms/波），单波典型 `ms=955–967(d=131–142 g=327–332 w=391–394 a=102)`（v1.3.4 `ms=1184(d=157 g=505 w=412 a=106)`），`g` 段 −~175 ms/波（`open_reservation_group` 59 包组 + reset/configure 缓存命中），`xs c=` 99–102（v1.3.4 116），`s20/s30/p/j` 不变；`baseline_ms` 530 → 299/304；`T2 CAMPAIGN` 884 → 684/758；PIN 波 867 → 743/741（`a=` 180 → 99/196 波动）；`disc` 2628 → 2298/2252；`qual` 6866 → 6139/5975（cache-address-1 1152 → 996/939、cache-meta-1 1196 → 988/973、cache-retained-array 1150 → 1049/1018）；`ro_takeover` 12665 → 11136/11154（`launch.loop` 3521 → 3030/3010（`loopMs` 3499 → 3024/3005）、`launch.drain` 3514 → 3026/3005（n=12 quiet=3 不变）、`workers_donor` 925 → 794/777、`derive_layout` 726 → 618/586、`bind_sessions` 230 → 169/202、`bs.monitor` 592 → 578/584、`hen_settle` 289 → 324/295、`retire_wait` 506 → 505/506 纯等待不变）。稳定性：两轮共 40 波（轮 1：29 波 = 3 PIN + 21 alias + 2 retire + 3 promote；轮 2：11 波 = 1 PIN + 7 alias + 3 promote）全部 `created=11/11`（PIN 3/3）`joined safe=true`，无连接重置、无崩溃、无 `STOP:`、无重试波（alias 7/7 每步 1 波 `win=true shape=8/8`，无 `short`/`cross`）；两轮均 `RETIRE: cache invalidated + alias neutralised tx=0x0 rc=0x0`。`ro_takeover` 按 `A` 交付路径未复核；设备 `save:/exploita.lua` 仍为 v1.3.3（2,218 B），v1.3.5（3,150 B）未上传。

**v1.3.6（离线 + 真机 `/eval` 单变量一轮，2026-12-23）**：读侧批量化 `_G.S2_FAST_READ = true`（`s2_rt.rt.str_all_equal` 用缓存的 0xA5 填充串一次比较判毒；`s2_promote.read_fs_address_bytes` 每块一次 `rt.rd` + 字符串判毒、`scan_diff` 以 `SCAN_CHUNK = 0x40000` 大块读前后缓冲，仅块不同时切片走原 `scan_block`；`s2_scan.inspect_fsp_identity_targets` 每块一次 `rt.rd` + 字符串判毒，owner 尾/数组头用 `string.find` 纯查找，domain 候选用内联 `str_byte`×8 预过滤 + `w1 - w0 == 0x58`；`s2_kh_ro.domain_entries` 一次 `read_fs(table_addr, 0x4000)` 读整表逐行 `str_sub`，环外节点回退 `read_fs`；全部 `if _G.S2_FAST_READ == true` 门控，默认关闭；只改读路径，候选集合与 LEAK 日志行不变）。离线门禁全过（`tools/verify_nora.sh` exit 0；`verify_nora_offline.lua` 139 项 OK：7 条快读断言（`rt.str_all_equal` 静态 + 功能、四处门控与关键行）+ `delivery v1.3.6: exploita.lua enables fast read path`（`_G.S2_FAST_READ = true` 在 `require "s2_main"` 之前且在 `_G.S2_IPC_FAST = true` 之后且只出现一次）；`test_fast_read.lua` 6 项等价 PASS：`rt.str_all_equal`、`read_fs_address_bytes` 默认/快路径同结果（rd 4/4 → 2/2）、毒窗口同错误文本、错误路径、`scan_diff` 候选与 LEAK 日志逐行一致、inspect 合成捕获日志一致；`luac5.1 -p`；解包后的 v1.3.6 zip 叠加 `lua/` 再跑 `verify_nora_offline.lua` 通过）。真机单变量一轮（脚本 `port/build/eval_fastread.py`：`eval_ipcfast.build(10)` 脚本 + 唯一变量 `_G.S2_FAST_READ = true`，`build()` 断言去掉该行后与 v1.3.5 脚本逐字节一致；设备上传 `s2_rt.lua` 48,740 B（sha256 `a717767a…`）+ `s2_promote.lua` 46,961 B（`b0b12d13…`）+ `s2_scan.lua` 39,064 B（`367f1c38…`）+ `s2_kh_ro.lua` 106,798 B（`1343fe7b…`），`upload_resume.py --chunk 65536` `COMMIT rc=0x0`，回读 save:/ `+fastread` 标记；`exploita.lua` 保持 v1.3.3 2,218 B 未动）。硬关机 15 s 后重开、只按一次 Y、干净 boot（`REGIME GATE level=0x4000`）：21:03 轮（traced 31 s，769 行无 stall，raw `raw_logs/20261223-210413-817710-fastread.txt`，trace `raw_logs/20261223-210342-555081-fastread-trace.txt`）3 次 attempt——前两次 `SHOT VERDICT … verdict=hit state=aliased miss=hit` 但 `LEAK changedBlocks=0` → `DISCOVERY FAIL` → RETIRE（与 v1.3.5 轮 1 同型），第 3 次 hit → `changedBlocks=1 ptrLike=1` → `PROMOTE MATCH target=0x5f7aa0000 hdr=8 strength=3` → `PROMOTION: all 3 objects (root, nca, save) verified with PID=1` → READY（`CASE_RESULT STAGE_C_FULL ok=true promoted=true startup=true reason=nil`，`Total=49718ms`，含 2 次失败 attempt）。`TIMING[#3] Prep=749 Race=7769 Promote=6763 AttemptTotal=15400ms`（disc=1722 qual=5038）；vs v1.3.5 round 2 成功 attempt（16993 ms：Prep=893 Race=7751 Promote=8229，disc=2252 qual=5975）：`Promote` −1466 ms（−17.8%；disc −530 / −23.5%，qual −937 / −15.7%），`AttemptTotal` −1593 ms（−9.4%）；失败 attempt 的 `disc` 2256/2261 → 1673/1658 ms（−26%）；`ro_takeover` 11296 vs 11154 ms（+142 ms，噪声；`launch.loop` 2824 vs 3010、`launch.drain` 3055 vs 3005、`workers_donor` 787 vs 777、`derive_layout` 587 vs 586、`bind_sessions` 214 vs 202、`bs.monitor` 560 vs 584、`hen_settle` 323 vs 295、`retire_wait` 507 vs 506）。稳定性：3 次 attempt 共 29 波（每次 PIN 1 + alias 7；attempt 1/2 另 retire 1 波，attempt 3 另 promote 3 波）全部 `waves=1 … ok=true`，无连接重置、无崩溃、无 `STOP:`、无重试波；`inspectOk=true retryable=nil`；`RETIRE: cache invalidated + alias neutralised tx=0x0 rc=0x0`。只跑了一轮单变量验证；按 `A` 交付路径未复核；设备 `save:/exploita.lua` 仍为 v1.3.3（2,218 B），v1.3.6（3,861 B）未上传；设备上 4 个引擎模块即 v1.3.6 版本。

**v1.3.7（离线 + 真机 `/eval` 单变量一轮，2026-12-23）**：波后读批量化 `_G.S2_WAVE_READ_BATCH = true`（`s2_race.new_logical_reader(rt)`：每个 worker 在波 join 后只发一次 `rt.rd(worker.base + worker.proof.resultsOffset, (nc + 2) * 8)` 缓存整块结果，之后按 `worker.proof.logicalResultIndices` 切片 `str_sub` 解码——`P.SENTINEL_BYTES` → nil、缺失逻辑索引 → nil、无 `nativeCalls` 时回退 `M.read_logical_result`，语义与 `read_logical_result` 相同；`s2_wave.analyze_wave` 的 10 处后 join 查询与 `s2_det.analyze_pin_wave` 的 8 处查询改走 `read_lr`；`analyze_wave` 的 `roleDoneFlags` 11 次 `rd_u8` 合并为 1 次 `rt.rd(gates.roleDoneFlags, max_rid + 1)`；`execute_wave` 波内实时轮询保持逐次 `read_logical_result`；全部门控 `_G.S2_WAVE_READ_BATCH == true`，默认关闭）。离线门禁全过（`tools/verify_nora.sh` exit 0；`verify_nora_offline.lua` 144 项 OK：5 条 `wave read batch` 断言（`new_logical_reader` 静态、`execute_wave` 轮询未批量化、`analyze_wave` 读取器 + `roleDoneFlags` 门控、`analyze_pin_wave` 读取器门控）+ `delivery v1.3.7: exploita.lua enables wave read batch`（`_G.S2_WAVE_READ_BATCH = true` 在 `require "s2_main"` 之前、`_G.S2_FAST_READ = true` 之后且只出现一次）；`test_wave_read_batch.lua` 3 段等价 PASS：`new_logical_reader` 单测（每 worker 一次块读、块长 `(nc+2)*8`、SENTINEL → nil、缺失索引 → nil、无 `nativeCalls` 回退）、`analyze_wave` flag off/on 结果签名一致且 block 读计数 = worker 数、`rd_u8` 归零（缺 flag / 缺 span 情形亦一致）、`analyze_pin_wave` flag off/on 一致且 `s1.rd < s0.rd`；变异测试（切片偏移错 1 单元 → 立即 FAIL）；`luac5.1 -p`；解包后的 v1.3.7 zip 叠加 `lua/` 再跑 `verify_nora_offline.lua` 通过）。真机单变量一轮（脚本 `port/build/eval_wavebatch.py`：`eval_fastread.build(10)` 脚本 + 唯一变量 `_G.S2_WAVE_READ_BATCH = true`（+137 B），`build()` 断言去掉该行后与 v1.3.6 脚本逐字节一致；设备上传 `s2_det.lua` 51,092 B（sha256 `2a4bb013…`）+ `s2_race.lua` 54,785 B（`6f3d4b4b…`）+ `s2_wave.lua` 65,543 B（`1e89ec6d…`），`upload_resume.py --chunk 65536` `COMMIT rc=0x0`，回读尺寸一致；`exploita.lua` 保持 v1.3.3 2,218 B 未动；v1.3.6 的 4 个引擎模块已在设备）。硬关机 15 s 后重开、fresh Y 模式 `/eval`、干净 boot（`REGIME GATE level=0x4000`）：22:11 轮（traced WALL 16.3 s，185 行无 stall，raw `raw_logs/20261223-221126-780534-wavebatch.txt`，trace `raw_logs/20261223-221110-458440-wavebatch-trace.txt`）attempt 1 直接成功——`SHOT VERDICT rung=1 aim=0x1670 payload=0x1800 guards=4 burst=0 verdict=hit state=aliased miss=hit` → `LEAK combined-0 changedBlocks=1 ptrLike=1` → `PROMOTE MATCH target=0x67dc804000 hdr=8 strength=3` → `PROMOTION: all 3 objects (root, nca, save) verified with PID=1` → `HEN IS RUNNING` → READY（`CASE_RESULT STAGE_C_FULL ok=true promoted=true startup=true reason=nil`，`Total=25724ms`）。`TIMING[#1] Prep=900 Race=7384 Promote=6391 AttemptTotal=14758ms | waves=736 alias=6648 | disc=1687 qual=4702`；vs v1.3.6 attempt 3（15400 ms：Race=7769 Promote=6763，disc=1722 qual=5038）：`AttemptTotal` −642 ms（−4.2%），Race −5.0%，Promote −5.5%，qual −336 ms（−6.7%）；`ro_takeover` 10920 vs 11296 ms（噪声）。波内 analyze `a` 实测：alias 7 波 70/34/38/71/34/37/73 ms（均值 ≈51 ms，v1.3.6 ≈102 ms，每波 −50 ms），PIN `a=70`（v1.3.6 172），promote 3 波 `a=34/74/34`（v1.3.6 103/106/106）。稳定性：11 波（PIN 1 + alias 7 + promote 3）全部 `waves=1 … ok=true`，无连接重置、无崩溃、无 `STOP:`、无重试波；`inspectOk=true retryable=nil`。只跑了一轮单变量验证；按 `A` 交付路径未复核；设备 `save:/exploita.lua` 仍为 v1.3.3（2,218 B），v1.3.7（4,554 B）未上传；设备上 7 个引擎模块即 v1.3.7 版本（`s2_det.lua` 51,092 B、`s2_race.lua` 54,785 B、`s2_wave.lua` 65,543 B + v1.3.6 的 4 个）。

**v1.3.8（离线 + 真机 `/eval` 单变量一轮，2026-12-24）**：Stage C 读批量化 `_G.S2_KH_READ_FAST = true`（`s2_kaihen.lua`：endpoint 存储层抽出为 `M._endpoint_layer(ctx, fs, rt, arena_alloc, log_fn)`；标志开启且 `dataOffset > dataEntryOffset` 时分配合并缓冲 `arena_alloc((dataOffset - dataEntryOffset) + 0x4000)`，`pointer_and_read(addr, len)` = 指针写 + 一次 `ipc_storage_read(candidateHandle, dataEntryOffset, head_len + len, ep_combined_buf)`（`head_len = 0x3F70`），在同一缓冲上执行与 `set_pointer` 相同的三条描述符/指针回读断言后返回数据块；指针未变的 `read_fs` 仍 1 IPC，`write_fs` / `write_fs_unverified` / `compare_write_fs` 写入路径不变（后者内含两次 `read_fs` 自动少 1 IPC），`arm_endpoint` 首次 owner 读走 `pointer_and_read(ep.owner, 0x78)`（7 → 6 IPC）。`s2_kh_ro.lua`：`gate_read_state(read_fs, row_address, waiters)` 在 `row_off >= 0x668` 且 `row_off + 0x88 <= 0x4000` 时以一次 `read_fs(sel_base, row_off + 0x88)` 同时解析 selections 与 session 行，否则回退原两次读；`gate_read_request(read_fs, request_addr)` 一次 `read_fs(request_addr, 0x100)` 返回 `(hdr, b)`，`b` 在成功路径直接复用为 `req_bytes`（缺省路径仍读 4 字节头、成功路径再读 0x100）；`g.step` 每步 29 → 17 IPC（回退时 21）；导出 `R._gate_read_state` / `R._gate_read_request`；全部 `if _G.S2_KH_READ_FAST == true` 门控，默认关闭）。离线门禁全过（`tools/verify_nora.sh` exit 0；`verify_nora_offline.lua` 148 项 OK：3 条 `kh read fast` 断言 + `delivery v1.3.8: exploita.lua enables kh read fast`（`_G.S2_KH_READ_FAST = true` 在 `require "s2_main"` 之前、`_G.S2_WAVE_READ_BATCH = true` 之后且只出现一次）；`test_kh_read_fast.lua` 4 段等价 PASS：`ENDPOINT_LAYER_EQUIV_TEST_PASS`（默认/快路径逐字节一致；IPC 计数默认 arm 7 / same 1 / newptr 3 / multi 6 / multi2 6 / write_fs 4 / read_scratch 1 / write_unverified 3 / read_scratch2 1 / compare_write 6 / read_scratch3 1 / big 6；快路径 arm 6 / same 1 / newptr 2 / multi 4 / multi2 4 / write_fs 4 / read_scratch 1 / write_unverified 3 / read_scratch2 1 / compare_write 5 / read_scratch3 1 / big 4）、`ENDPOINT_LAYER_ERROR_TEST_PASS`（6 种故障模式两模式相同 `KH: ...` 断言文本）、`GATE_READ_STATE_EQUIV_TEST_PASS`（7 种几何，含边界 `off=0x3650` 窗口内合并读 0x4000 字节、`off=0x3651` 回退）、`GATE_READ_REQUEST_EQUIV_TEST_PASS`（4 个头字 0x12345678 / 0xFFFFFFFF / 0 / 0x80000001）；变异测试 `pointer_and_read` 偏移 +1、gate `str_sub` 偏移 +1 → 立即 FAIL；`luac5.1 -p`；解包后的 v1.3.8 zip 叠加 `lua/` 再跑 `verify_nora_offline.lua` 通过）。真机单变量一轮（脚本 `port/build/eval_khread.py`：`eval_wavebatch.build(10)` 脚本 + 唯一变量 `_G.S2_KH_READ_FAST = true`（+147 B），`build()` 断言去掉该行后与 v1.3.7 脚本逐字节一致；设备上传 `s2_kaihen.lua` 53,077 B（sha256 `64f4817f…`）+ `s2_kh_ro.lua` 108,453 B（`b56faaa6…`），`upload_resume.py --chunk 65536` `COMMIT rc=0x0`，回读尺寸一致；`exploita.lua` 保持 v1.3.3 2,218 B 未动；设备上其余引擎模块即 v1.3.7 版本）：无效轮 17:43（raw `raw_logs/20261224-174348-060076-khread.txt`）因上传遗漏，设备实际跑 v1.3.7 缺省路径（attempt 1 一次 READY，`Total=25966ms`，`ro_takeover=11244ms`，`launch.drain` 3016 ms / 251 ms/步 = 旧 29 IPC 路径），不计入候选验证、仅作同日对照。有效轮 17:46（硬关机 15 s 后重开、fresh Y 模式 `/eval`、干净 boot `REGIME GATE level=0x4000`；traced ≈22 s 无 stall，trace 596 行，raw `raw_logs/20261224-174624-738384-khread.txt` 245 行，trace `raw_logs/20261224-174602-852433-khread-trace.txt`）：attempt 1 `DISCOVERY FAIL: no pointer candidates`（`changedBlocks=0` 盲搜，未进 Stage C，`AttemptTotal=10931ms`）→ RETIRE → attempt 2 一次 READY：`PROMOTE MATCH target=0xee5c18000 hdr=8 strength=3` → `PROMOTION all 3 objects verified with PID=1` → `HEN IS RUNNING` → READY（`CASE_RESULT STAGE_C_FULL ok=true promoted=true startup=true reason=nil`，`Total=34480ms` 含失败 attempt 1；单次命中 ≈23.3 s）；`TIMING[#2] Prep=739 Race=7287 Promote=6411 AttemptTotal=14556ms | waves=673 alias=6614 | disc=1683 qual=4725`。`ro_takeover` 8839 ms vs v1.3.7 10920 ms / 同日对照 11244 ms（−2081 / −2405 ms，−19.1% / −21.4%）；T2C vs 17:43 对照：`arm_endpoint` 79→74、`derive_layout` 577→433（−144）、`notifier` 106→99、`loader_copy` 147→142、`bind_sessions` 211→148（−63）、`launch.park` 402→311（−91）、`launch.loop` 2824→2010（−814，iters=9 不变）、`launch.drain` 3016→2137（−879，n=12 quiet=3 不变，251→178 ms/步；回退两次读约 −44 ms/步 → 合并窗口生效）、`launch.gate_restore` 176→124（−52），gate 核心合计 −1836 ms；`workers_donor` 778→761、`hen_settle` 323→318、`retire_wait` 505→506、`bs.monitor` 566→589 不变；`bs.hen_probe_boot` 262→43 为探针噪声。稳定性：两次 attempt 共 20 波（attempt 1：PIN 1 + alias 7 + retire 1；attempt 2：PIN 1 + alias 7 + promote 3）全部 `waves=1 … ok=true`，无连接重置、无崩溃、无 `STOP:`、无重试波，无新断言触发。只跑了一轮有效单变量验证；按 `A` 交付路径未复核；设备 `save:/exploita.lua` 仍为 v1.3.3（2,218 B），v1.3.8（5,372 B）未上传；设备上已上传 `s2_kaihen.lua` 53,077 B + `s2_kh_ro.lua` 108,453 B 即 v1.3.8 版本，其余引擎模块为 v1.3.7 / v1.3.6 版本。

**成功率说明**：Stage B 是概率性的；2026-12-18 晚 35 次运行漏斗显示单次 attempt 通过率约 10% 量级（`kept>0` 7、anchor 通过 2），且失败多集中在 attempt 1 的 discovery 阶段。2026-12-20 的 4 轮 `stage_c_full`（attempts=10：R28–R31）中 R29 在 attempt 1 命中，R28（attempt 3）、R30 / R31（attempt 2）在 discovery 失败后命中；按 `A` 交付路径 R32 在 attempt 1 命中。帧运行器 `BASE_ATTEMPTS = 10` 会在失败后自动重开下一 attempt，并轮转 alias bucket；整体“按 A 一次到 READY”的期望在约 1–2 分钟内。失败 attempt 的特征是 `STOP: max attempts` / `retry unsafe`，此时按第 1 节规则处理。

**验收记录**：
- 正常结果：屏幕出现 `=== READY! ...`（`s2_kh_ro` 在 `op=10` 后 retire 阶段打印），同时 `sdmc:/kaihen/nora2_run.log` 有对应行。
- 失败特征：`STOP: retry unsafe`、`STOP: Stage C failed`、`STOP: max attempts`、`KAIHEN ERROR: save:/s2_kh_ro.lua:...`。
- 屏幕停在 `=== HEN IS RUNNING === waiting ...` 而长时间无变化，说明 HEN 已起来但 retire/notifier 未完成；按超时规则硬关机并重开。

---

## 7. 常见坑与排查

| 现象 | 原因 / 处理 |
| --- | --- |
| `require` 后游戏直接崩溃（8080 无响应） | Y 模式 `/eval` 未先设 `package.path` 前缀；或 `io.open("sdmc:/...")` 触发崩溃。重启游戏后按 `Y` |
| 屏幕文字全部在 `/eval` 返回后才出现 | 正常现象：Lua 未返回前 `e:tag` 不刷新；用 `--trace on` 看实时行 |
| `CASE_RESULT ALREADY_SETUP` | 上轮留下 `_G.N2_SETUP`；重开游戏再跑 |
| `LEAK changed=0` 连续两次 | 结束本轮并重启游戏，不要在同一 boot 上继续加波 |
| `op=5` 返回 `0x1759` 或 op 序列异常 | `pthreadJoin` 不是真实 SDK 入口（必须是 `PTHREAD_JOIN 0x47B790`）；检查 `s2_kh_ro` 的 BootstrapArgs 装配 |
| `op=4` 返回 `0xea01` / `gateRestore=0x1759` | host 侧 `read_fs` 在陈旧的 `ep.pointer` 上提前返回；检查 `s2_kh_ro` 的 `read_fs`/gate 交换时序 |
| `READY` 后冷启动（不按 R）整机冻结 | 给 bootstrap 传的是假 worker 句柄（`+0x1B8`），必须传 `ThreadType+0x1B0` 的真实 KThread 句柄（第 16 轮修复）；另确认 kaiHEN 版本为 20261219.1 |
| `STOP: Stage C failed` | fail-closed 守卫命中：`S2_KH_ALLOW_CHAIN ~= true` 或 SD 清单缺文件；硬关机 15 秒后检查 SD 卡 |
| 上传后行为没变 | 没有 `COMMIT rc=0x0`；用 `python3 tools/upload_resume.py <SWITCH_IP> --check` 核对远端 14 文件，或大文件加 `--chunk 65536` |

---

## 8. 相关文档

- [INSTALL.md](INSTALL.md) — 安装、上传、日常使用、故障速查
- [ARCHITECTURE.md](ARCHITECTURE.md) — 阶段原理与模块参考
- [OFFSETS.md](OFFSETS.md) — 偏移与静态证据
- [CHANGELOG.md](CHANGELOG.md) — 18 轮真机迭代时间线
