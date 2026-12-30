# 安装与使用（INSTALL）

## 0. 环境要求

| 项目 | 要求 |
| --- | --- |
| 主机 | Nintendo Switch 2（Ounce），已安装 *Nora 2 Demo*（`010012900d38a000`） |
| microSD 卡 | 含 **kaiHEN 20261219.1**（[`SeanHeuc/kaihen` release 20261219.1](https://github.com/SeanHeuc/kaihen/releases/tag/20261219.1)）的 `sdcard/` 内容 + `hbmenu.nro` |
| 存档 | 用 JKSV 导入 [`release/nora2-semi-untethered-v1.3.8.zip`](../release/nora2-semi-untethered-v1.3.8.zip)（或用 HTTP 上传，见 §2；v1.3.8 已上机 `/eval` 单变量验证，2026-12-24）；上一版为 `release/nora2-semi-untethered-v1.3.7.zip` |
| PC | 仅首次安装/更新/取日志时可选使用；日常使用**不需要** PC |

> 已验证组合：Switch 2（Ounce）实机 + *Nora 2 Demo* `010012900d38a000` + kaiHEN 20261219.1 + `v1.3.8` 存档包（2026-12-24 真机 `/eval` 单变量一轮验证，设备上传 `s2_kaihen.lua` 53,077 B + `s2_kh_ro.lua` 108,453 B（v1.3.7 的 `s2_det.lua` 51,092 B + `s2_race.lua` 54,785 B + `s2_wave.lua` 65,543 B + v1.3.6 的 `s2_rt.lua` 48,740 B + `s2_promote.lua` 46,961 B + `s2_scan.lua` 39,064 B 已在设备）、`exploita.lua` 未上传：干净 boot `level=0x4000` → attempt 1 `DISCOVERY FAIL`（盲搜）→ attempt 2 一次 READY，`Total=34480ms`，`TIMING[#2] AttemptTotal=14556ms`（`Prep=739 Race=7287 Promote=6411`）；`ro_takeover` 10920 → 8839 ms（−19.1%；同日对照轮 11244 ms）；按 `A` 交付路径的最近一次复核为 v1.3.2，2026-12-21 20:42/20:43）。
> `v1.3.8`：`release/nora2-semi-untethered-v1.3.8.zip`（SHA-256 `9cb8296a…7736ad4a`，181,181 字节）——v1.3.7 + Stage C 读批量化 `_G.S2_KH_READ_FAST = true`（`s2_kaihen.lua` 抽出 `_endpoint_layer`：指针变化的 `read_fs` 3 → 2 IPC，写指针 + 一次 `ipc_storage_read(dataEntryOffset, head_len + len)` 合并读描述符与数据并执行同样断言，`arm_endpoint` 7 → 6 IPC；`s2_kh_ro.lua` gate 状态读在几何满足时合并 selections + session 行窗口为一次读、请求头一次读 0x100 并在成功路径复用为请求体；`g.step` 29 → 17 IPC/步；只改读路径，写入/断言/缺省路径不变）；离线门禁全过，真机 `/eval` 单变量一轮验证通过（attempt 1 盲搜 → attempt 2 READY）；按 `A` 交付路径未复核。
> `v1.3.7`：`release/nora2-semi-untethered-v1.3.7.zip`（SHA-256 `e2578dcb…d91220c97`，179,921 字节）——v1.3.6 + 波后读批量化 `_G.S2_WAVE_READ_BATCH = true`（`s2_race.new_logical_reader` 每 worker 一次 `rt.rd` 缓存 `(nativeCalls + 2) × 8` 结果块 + `analyze_wave`/`analyze_pin_wave` 后 join 查询走缓存 + `roleDoneFlags` 单次 `rt.rd`；`execute_wave` 波内轮询不变；只改读路径，结果语义不变）；离线门禁全过，真机 `/eval` 单变量一轮验证通过（attempt 1 直接 READY）；按 `A` 交付路径未复核。
> `v1.3.6`：`release/nora2-semi-untethered-v1.3.6.zip`（SHA-256 `ddafa4a4…fd0c2073e`，178,881 字节）——v1.3.5 + 读侧批量化 `_G.S2_FAST_READ = true`（`rt.str_all_equal` 字符串判毒 + `read_fs_address_bytes` 单次 rd + `scan_diff` 0x40000 大块读 + `inspect_fsp_identity_targets` 纯 `string.find`/内联 u64 预过滤 + `domain_entries` 0x4000 整表读；只改读路径，候选集合/日志不变）；离线门禁全过，真机 `/eval` 单变量一轮验证通过；按 `A` 交付路径未复核。
> `v1.3.5`：`release/nora2-semi-untethered-v1.3.5.zip`（SHA-256 `e0e8c6f3…835a2f7`，176,935 字节）——v1.3.4 + IPC 快路径 `_G.S2_IPC_FAST = true`（`rt.wr` 缓存 `N.str_addr(s)` + `fs.send_packet` 零填充单次 `rt.wr`，IPC 字节不变）；离线门禁全过，真机 `/eval` 单变量两轮验证通过；按 `A` 交付路径未复核。
> `v1.3.4`：`release/nora2-semi-untethered-v1.3.4.zip`（SHA-256 `e085e62d…daa6913`，177,522 字节）——v1.3.3 + `exploita.lua` 新增 `_G.S2_FIRST_WAVE_SETTLE_MS = 0`（关闭 `s2_race.execute_wave` 每波开头的 500 ms `rt.wait_ms`；`s2_race.lua` 缺省仍 500 ms）；离线门禁全过，真机 `/eval` 单变量两轮验证通过；按 `A` 交付路径未复核。
> `v1.3.3`：`release/nora2-semi-untethered-v1.3.3.zip`（SHA-256 `9c47b6fa…ec3c1dd`，177,300 字节）——v1.3.2 + 5 处提速 + `hen_settle` 探针 P2 修复；离线门禁全过，真机 `/eval` 单轮验证通过（5 次 attempt → READY，`Total=117695ms`；同口径单 attempt ≈ 39.0 s，v1.3.2 42.5 s）。
> 未验证：其他 kaiHEN 版本、正式版游戏（如存在）与其他固件版本。

---

## 1. microSD 卡布局

把 kaiHEN 20261219.1 release 的 `sdcard/` 内容解到 microSD 根目录。Stage C 运行时校验的 SD 清单（`s2_kaihen.lua` 的 `M.SD_MANIFEST`）：

| 文件 | 必需 | 说明 |
| --- | --- | --- |
| `/kaihen/bin/bootstrap.bin` | 是 | kaiHEN bootstrap（20261219.1：33,856 字节，头 `0c0e89d2ff632ccb024781d201008052`） |
| `/kaihen/bin/ro/main` | 是 | RO 模块（替换 RO 服务用） |
| `/kaihen/bin/hen/main` | 是 | HEN 模块（`pm:shell` 启动，`@Sdcard:/kaihen/bin/hen/exefs.nsp`） |
| `/kaihen/bin/game/main` | 是 | 游戏侧模块 |
| `/hbmenu.nro` | 否 | `READY` 后按住 R 启动进入的菜单 |
| `/switch/ounceshell/ounceshell.nro` | 否 | FTP 取日志等 |
| `/kaihen/lib/libounce.so.1` | 否 | kaiHEN 共享库 |
| `/kaihen/system.json` | 否 | kaiHEN 系统配置 |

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

插卡到电脑后可离线核对：

```bash
python3 tools/check_kaihen_sd.py /Volumes/<SD_CARD>
python3 tools/check_kaihen_sd.py /Volumes/<SD_CARD> --strict   # 同时要求可选文件齐全
```

**注意**：已验证的 SD 上**没有** `/kaihen/config/kaihen.ini`、`/kaihen/bin/game/main.npdm`、`/kaihen/bin/game/exefs.nsp`。LayeredFS 默认启用（`phase=10 Ready`）。本移植不改 SD 上的任何 kaiHEN 文件。

---

## 2. 导入存档包

### 2.1 推荐：JKSV 导入

1. 用 JKSV 备份 *Nora 2 Demo* 的现有存档（务必先做）。
2. 用 JKSV 的**存档恢复**功能导入 `release/nora2-semi-untethered-v1.3.8.zip`（SHA-256 `9cb8296a…7736ad4a`，181,181 字节；已上机 `/eval` 单变量一轮验证（2026-12-24）；按 `A` 交付路径的最近一次复核为 `release/nora2-semi-untethered-v1.3.2.zip`，SHA-256 `33dfc215…21bd86c5`，175,729 字节）。
   - 该 zip 是 JKSV 导出格式（扁平目录 + `.nx_save_meta.bin` 元数据）。
   - 如果你的 JKSV 版本只从备份目录读取而不是直接选 zip，把 zip 解压到 JKSV 备份目录中对应标题的文件夹再恢复。
3. 启动 *Nora 2 Demo*，出现黑底 `A / B / Y` 启动菜单即成功。

**存档包内 25 个文件**

| 类别 | 文件 | 说明 |
| --- | --- | --- |
| 游戏原生存档 | `save9999.dat`、`saveg.dat`、`system.dat` | 游戏原本的存档槽位（勿删） |
| JKSV 元数据 | `.nx_save_meta.bin` | JKSV 导出元数据 |
| 原版底包（alula `switch-artemis-launcher`） | `inject.iet`、`inject.lua`、`core.lua`、`http.lua`、`proggy.ttf` | 启动入口、原版启动器（恢复模式回退）、n2h 原语（`_G.n2h`）、HTTP 服务器、控制台字体 |
| 本移植入口 | `inject2.lua`、`exploita.lua` | 更新版菜单（带“Nora 2”标题）、按 A 的交付入口（含 delivery 配置块） |
| 本移植载荷 | `s2_prim.lua`、`s2_fs.lua`、`s2_fshlp.lua`、`s2_rt.lua`、`s2_aim.lua`、`s2_det.lua`、`s2_race.lua`、`s2_wave.lua`、`s2_scan.lua`、`s2_promote.lua`、`s2_kaihen.lua`、`s2_kh_ro.lua`、`s2_main.lua` | 整条链的 13 个模块（`s2_aim` / `s2_det` 为 Phase 2 模块，v1.3.0 起默认开启；`s2_race.lua` 加载时 `require("s2_det")`，必须随包携带） |
| 运行时依赖 | `fsdirect.lua` | `s2_race.lua` / `s2_kaihen.lua` 通过 `require("fsdirect")` 使用，**必须保留** |

> 仓库 `lua/` 里另有 `exploita2.lua` 与 `core2.lua`（与 `exploita.lua` 等价的备用入口，含相同 delivery 配置块）。它们**不在**存档包里，按 A 时实际执行的是 `exploita.lua`（`inject2.lua` 优先找 `exploita2.lua`，不存在则回退 `exploita.lua`）。Phase 2 确定性波引擎模块 `s2_aim.lua` / `s2_det.lua` 自 v1.2.0 起随存档包携带；v1.3.0 起 `exploita.lua` 的 delivery 配置块默认开启 `S2_DET_WAVE` / `S2_SHOT_LOOP` / `S2_SHOT_RUNG=1` / `S2_REGIME_GATE`；v1.3.1 起另设 `S2_GROOM_ROUNDS=1`（discovery 盲搜只跑 `initial-release` + `combined-0` 两个 snapshot，`s2_promote.lua` 缺省为 3）。

### 2.2 替代：HTTP 上传（更新/开发用）

1. 启动 *Nora 2 Demo*，在启动菜单按 **`Y`** → 屏幕出现原版 HTTP 服务器（端口 8080，游戏 IP 见主机网络设置）。
2. 在仓库根目录运行上传器（推荐 `--chunk 65536`，每个文件整文件一次 PUT；PUT 是截断重写，重试幂等）：

   ```bash
   python3 tools/upload_resume.py <SWITCH_IP> --chunk 65536
   ```

   默认清单为 14 个文件（13 个 `s2_*` 模块 + `exploita.lua`，`exploita.lua` 排最后，避免半安装状态）。如需同时刷新 `inject2.lua` / `fsdirect.lua`：

   ```bash
   python3 tools/upload_resume.py <SWITCH_IP> --chunk 65536 \
       --files s2_prim.lua s2_fs.lua s2_fshlp.lua s2_rt.lua s2_aim.lua s2_det.lua \
               s2_race.lua s2_wave.lua s2_scan.lua s2_promote.lua s2_kaihen.lua \
               s2_kh_ro.lua s2_main.lua fsdirect.lua inject2.lua exploita.lua
   ```

   上传器会先把文件写到 `tmp_<name>.lua`，在主机上做 `loadstring` 编译门禁，通过后 `os.rename` 覆盖正式文件；最后调用 `nn::fs::CommitSaveData("save")`，输出 `COMMIT rc=0x0` 才算持久化成功。
3. 上传完成后 HOME 关闭游戏，重新打开后按 `A` 运行。

> 上传窗口有限：若中途超时/掉线，重开游戏按 `Y` 后重跑同一条命令，`tools/.upload_state.json` 会记录进度（断点续传）。`--reset` 可清空进度重来。

---

## 3. 日常使用流程

1. 打开 *Nora 2 Demo* → 启动菜单显示 `switch-artemis-launcher (Nora 2 + kaiHEN)`。
2. 按 **`A`** → 帧运行器开始逐帧推进整条链（屏幕不断刷新日志）。
   - 每轮 attempt 开头：`======== ATTEMPT n/10 ========`；
   - Stage B 成功：`STAGE B COMPLETE: fsp-srv promoted to PID=1 & endpoint retained!`；
   - Stage C 进行中：`KH: …` 各行；HEN 启动后：`=== HEN IS RUNNING === waiting …s before retiring cache alias...`；
   - 最终：`=== READY! Close Nora 2 and hold R while launching a game ===`。
3. 屏幕出现 READY 后：按 `HOME` → 关闭 *Nora 2 Demo*。
4. **按住 `R`** 的同时启动任意已装游戏 → **hbmenu**。
5. 之后如果不按 `R` 启动游戏，游戏正常进入。

**时间参考**：PC 驱动完整链实测 `Total≈97–98 s`（一次 attempt：`Prep≈1.0 s`、`Race≈39.6 s`、`Promote≈32.6 s`、`ro_takeover≈24.5 s`）。按 A 路径在 attempt 1 的 Stage B 约 `55 s`。Stage B 竞态是概率性的，单轮可能失败（`CAMPAIGN: canary did not flip`、`ALIAS FAIL`、`DISCOVERY FAIL`、`PROMOTE FAIL` 等）并自动进入下一轮 attempt（最多 10 轮，每轮轮换 alias 桶起点）。

---

## 4. 失败处理与恢复

> [!CAUTION]
> **出现下列提示时不要从 HOME 关闭游戏、不要普通重启** —— 请**长按电源键 15 秒硬关机**：
> - `STOP: retry unsafe! DO NOT close game; hold Power 15s to power off`
> - `STOP: max attempts (10)! DO NOT close game; hold Power 15s to power off`
> - `STOP: Stage C failed! DO NOT close game; hold Power 15s to power off`
> - `STOP: promoted but Stage C did not complete! DO NOT close game; hold Power 15s to power off`
> - `STOP: cleanup failed! …` / `STOP: state unverified! …`
> - 整机卡死（画面无响应，按键无反应）。

- **只是进程内卡住**（主机能 ping 通、但 8080 超时或画面停在进程界面）：先按 `HOME` 返回主界面并关闭游戏 —— 这是 *Nora 2* 进程内卡住，不是整机死锁。
- **HTTP 连接重置**：重开游戏按 `Y` 继续。
- **恢复模式（重新上传/诊断）**：启动 *Nora 2 Demo* 时按住 **`-`（Minus）** 再按 **`Y`**，跳过更新脚本 `inject2.lua`，走原版 `inject.lua` → 原版 HTTP 服务器 8080。
- 原版受保护文件从不被修改：`save:/core.lua`、`save:/inject.iet`、`save:/inject.lua`、`save:/http.lua`、`save:/proggy.ttf`、`save:/save9999.dat`、`save:/saveg.dat`、`save:/system.dat`。

### 故障速查

| 现象 | 最可能原因 | 处理 |
| --- | --- | --- |
| 按 A 后出现 `KAIHEN ERROR: … Stage C remains fail-closed …` | 入口没有 delivery 配置块（`S2_KH_ALLOW_CHAIN=true` 等） | 确认上传的是本仓库 `lua/exploita.lua`（§2.2 的完整清单） |
| `STOP: max attempts (10)` | 10 轮 Stage B 竞态均未通过 | 按屏幕提示长按电源 15 s 硬关机，重启后重试 |
| `STOP: retry unsafe` / `cleanup failed` / `state unverified` | 失败后清理未能验证安全 | 长按电源 15 s 硬关机，不要 HOME 关闭 |
| `STOP: Stage C failed` / `promoted but Stage C did not complete` | 已提升 fsp-srv（PID=1）后 Stage C 失败 | 长按电源 15 s 硬关机 |
| `CAMPAIGN: canary did not flip` / `ALIAS FAIL` / `DISCOVERY FAIL` / `PROMOTE FAIL` | 单轮竞态/堆布局未命中（概率性问题） | 等待自动下一轮 attempt；反复失败则硬关机重启 |
| 屏幕停在 `KH: …` 某一步不动 | 进程内卡住 | HOME 关闭游戏重开，再按 A |
| Stage C 报 `KH: SD manifest …` 缺文件 | SD 卡缺 kaiHEN 20261219.1 文件 | 用 `tools/check_kaihen_sd.py` 核对并按 §1 补齐 |
| 上传后编译门禁失败 `SYNTAX_ERR …` | 传输被截断/重复追加 | 用 `--chunk 65536` 整文件单次 PUT 重传（`--force` 可强制重传） |
| `READY` 后按住 R 启动黑屏冻结 | kaiHEN 版本过旧 / FS worker 句柄未绑定 | 确认 SD 是 kaiHEN **20261219.1**，且 `s2_rt.lua`/`s2_kaihen.lua` 为当前版本 |
| Y 模式下 `/eval` 长时间无响应 | 同步 `/eval` 期间 Artemis 画面不刷新属正常 | 等待返回；不要在链运行中并发 `/eval` |

---

## 5. 诊断日志

- **`sdmc:/kaihen/nora2_run.log`**：每次跑到 `READY` 的运行会在结束追加一段带时间戳的日志（各 attempt 的 `TIMING`、`SUMMARY`、`KH:` 行等）。
  - v1.3.2 起单个文件上限 512 KiB（约最近 15–40 次运行）：下次追加会超过上限时，当前文件改名为 `nora2_run.log.1`（只保留一代），新文件从 0 写起；`_G.S2_LOG_MAX_BYTES` 可覆盖上限（`<= 0` 或 `false` 关闭轮转）。
  - FTP 取回：hbmenu → OunceShell → 开 FTP（1337）→ `curl -s ftp://<SWITCH_IP>:1337/kaihen/nora2_run.log -o nora2_run.log`
  - 或直接插卡拷贝 `/kaihen/nora2_run.log`（以及上一代 `/kaihen/nora2_run.log.1`）。
- **Y 模式（HTTP）**：`/eval` 可读 `_G.S2_LAST_LOG`（最近一次运行的完整日志行数组）；`tools/boot_watch.py` 的 `--trace` 模式可把日志行经 `/eval` 连接实时流回 PC（`tools/raw_logs/` 下的 `-trace.txt`）。

---

## 6. 开发/测试工具（可选）

```bash
# PC 端阶段测试（需要先按 Y 起 HTTP；每个用例后按提示重启游戏）
python3 tools/boot_watch.py <SWITCH_IP> --case stage_c_full --boots 1
python3 tools/boot_watch.py <SWITCH_IP> --case stage_c_preflight --boots 1
python3 tools/boot_watch.py <SWITCH_IP> --case stage_b --boots 1

# 追加一行真机测试记录到 tools/test_log.md
python3 tools/log_test.py --state "fresh boot, N2_SETUP=nil" --variable "…" \
    --stage "…" --result "…" --last-line "…" --restart no
```

`boot_watch.py` 通过 HTTP `/eval` 在主机内加载 `s2_prim` 并运行指定阶段（`stage_c_full` 模板会设置与 `exploita.lua` 相同的 delivery 配置块）。测试纪律、单变量原则与验收标准见 [`docs/TESTING.md`](TESTING.md)。

---

## 7. 卸载 / 还原

用 JKSV 恢复导入本包前的存档备份即可（或恢复官方原始 `nora2_save.zip` 底包）。SD 卡上的 kaiHEN 文件与本移植无关，可保留或删除。
