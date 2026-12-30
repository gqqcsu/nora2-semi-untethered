# 致谢、上游项目与许可（CREDITS）

本项目建立在 Nintendo Switch 2 自制软件社区的研究、漏洞利用链与工具之上。几乎所有底层思路都来自下列上游项目；本仓库的工作是把这套 `ns2jb` 思路移植到 *Nora 2 Demo* 的 Artemis Engine Lua 5.1 环境，并完成 Nora 2 的偏移重标定、Stage C 适配、纯主机端帧运行器与验证工具。

---

## 上游项目

- **`ns2jb`** — **pepsipu**、**kurumuz**
  核心 `fsp-srv` 漏洞、竞态原语、signed cache 算术与 `ns2jb` 引擎（**GPL-2.0**）。
- **`kaiHEN` & `libounce`** — **kurumuz** / **ouncebrew**
  `ro_takeover`、`bootstrap.bin`、`hen` / `game` 载荷与 Switch 2 `OUN0` 自制软件工具链。
  上游仓库：<https://github.com/ouncebrew/kaihen>
- **`kaiHEN` 20261219.1 构建** — **SeanHeuc** fork
  本项目实机验证使用的具体构建（含 upstream `fbe992f` 等修复）：<https://github.com/SeanHeuc/kaihen/releases/tag/20261219.1>
- **`seedsow-semi-untethered` v1.0.2** — **rushinz**
  *Seedsow Lullaby* 的独立 Lua 5.1 移植（`inject2` / `exploita` / `s2_*` 模块结构与 `fsp-srv` 链路）；**本项目的直接移植来源**（**GPL-2.0**）。
  上游仓库：<https://gitlab.com/rushinz/seedsow-semi-untethered>
- **`CivSwitch`** — **Gezine**
  存档 / 用户态入口点研究。
- **`CivSwitchFS`** — **Slapah**、**ItsNerisma**（**MIT**）
  alias 之后的 neighbor 打开、顺序句柄关闭 + 2 MiB diff，以及 domain 表 Loader 扫描架构。
- **`CivSwitchFS-kaiHEN`** — **s8n**（**aveao**）、**Netfreak25**
  `CivSwitchFS` + `kaiHEN` 集成（**MIT**）。
- **`Civ-Autoloader` v1.7.0-beta** — **SeanHeuc**（内嵌 `CivSwitchFS` 1.7.0）
  v1.1.0 提速阶段的调研参考：`fsp-srv` 确定性波引擎、alias 头覆盖波、WINDOW SCORE 诊断思路（v1.1.0 的 Stage B/C 提速方案对照该仓库设计；未直接拷贝代码）：<https://github.com/SeanHeuc/Civ-Autoloader/releases/tag/v1.7.0-beta>
- **`switch-artemis-launcher`** — **alula**
  Artemis Engine Lua 5.1 ROP 引导与 `http.lua` 服务器（`inject2.lua` / `inject.iet` 入口链的基础）。
- **`seedsow-fs-kaihen`** — **Malev0**、**manupear**、**McGlowSticks**、**TheCrazy8**
  *Seedsow Lullaby* 适配、`mac2jb` Launcher 与 `fsp-srv` 调参。

---

## 本项目的改动

- Nora 2 `sdk` / `main` 偏移整表重标定（SDK 符号、svc 桩、`.bss` 单例、8 个 main ROP gadget、`MALLOC/FREE` 等；见 [OFFSETS.md](OFFSETS.md)）。
- 调用约定与桩差异适配（`svc #0x06` 32 位返回、`svc #0x21/#0x22` 参数顺序、`svc #0x26` 为 `svcBreak` → 改走 `pm:shell`/`pm:dmnt`）。
- 线程 ROP 帧运行时：`create_thread_with_frame`、`longjmp` 帧切换、alias 解除映射验证。
- `fsdirect.lua`：Nora 2 的 save 挂载无 CMIF 会话，直接读取挂载对象链。
- Stage C：fsp-srv 运行期布局实测、7 个 FS API worker 分组与真实 KThread 句柄导出（`ThreadType+0x1B0`）、donor 暂存、gate 交换、RO 接管顺序守卫、432 字节 `BootstrapArgs` 装配、marker 驱动唤醒协议、notifier 克隆与退休、`mig:usr` 的 HEN 状态查询。
- 纯主机端交付路径：`exploita.lua` delivery 配置块 + `s2_main` `onEnterFrame` 帧运行器（无协程、无 PC/HTTP）。
- v1.1.0 提速：`set_pointer` 合并校验、`gate.step` 去掉无用 IPC 读、跳过恒失败的 `0x28000` 桶周期探测与冗余的 alias 重装（均带读回校验回退），按 `A` → `READY` 约 80–98 秒 → 51.7 秒（单次 attempt 命中）。
- 工具与文档：`upload_resume.py`、`boot_watch.py`、`verify_nora.sh` 等离线门禁、`log_test.py` 测试记录与全部文档。

---

## 开发说明（LLM 披露）

本移植（Nora 2 偏移重标定、Stage C 适配、帧运行器、调试工具与文档）在开发过程中使用了 LLM（Claude）辅助编写代码、分析反汇编与整理文档；所有偏移、IPC/ROP 缓冲、守卫与最终链均在实机 Switch 2 上验证。静态分析使用 Ghidra 12.2（经 REA 7.1.0 调用）。测试与验收记录见 [TESTING.md](TESTING.md)。

---

## 许可

本项目以 **GNU General Public License v2.0** 发布（见仓库根目录 [`LICENSE`](../LICENSE)），与上游 `ns2jb`、`seedsow-fs-kaihen`、`seedsow-semi-untethered` 兼容。

### CivSwitchFS MIT License Notice (ItsNerisma)

```text
MIT License

Copyright (c) 2026 ItsNerisma

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

---

## 发布包中的第三方文件（`release/*.zip`）

`release/` 下的 `nora2-semi-untethered-v*.zip` 是 JKSV 格式的存档包。为了让用户一次导入即可使用，包内**原样携带**了以下非本项目原创的文件；它们的所有权利归原作者 / 权利方所有，本项目不主张任何权利，仅作为安装本移植所必需的文件随包提供：

| 文件 | 来源 | 说明 |
| --- | --- | --- |
| `save9999.dat`、`saveg.dat`、`system.dat` | 《Nora 2 Demo》游戏原生存档 | 取自 Nora 2 Demo 的原始存档；版权归游戏权利方所有 |
| `.nx_save_meta.bin` | JKSV 导出元数据 | 由 JKSV 导出生成，不含个人信息 |
| `inject.iet`、`inject.lua`、`core.lua`、`http.lua` | 原版 Artemis Engine 启动器底包（与 alula 的 `switch-artemis-launcher` 同源） | 上游仓库未声明开源许可证；按原样保留并署名 |
| `proggy.ttf` | ProggyCleanTT 字体 — Tristan Grimmer（`bluescan/proggyfonts`，MIT） | 控制台字体 |

- 本项目**不包含**游戏本体、kaiHEN 二进制（`bootstrap.bin` / `ro` / `hen` / `game`）或任何商业素材；kaiHEN 需从上游 release 自行下载（见 [INSTALL.md](INSTALL.md)）。
- 如上述权利方对随包分发有异议，可删除对应文件后自行从合法来源补齐；本项目的自有代码（`lua/`、`tools/`、`docs/`）以 GPL-2.0 发布。

---

## 免责声明

本项目仅用于学习与研究，不提供任何游戏本体或 kaiHEN 二进制文件（`kaiHEN` 需按 [INSTALL.md](INSTALL.md) 从上游 release 自行下载放置到 SD 卡）。使用本项目产生的任何后果由使用者自行承担。
