# Credits, Upstream Projects, and License (CREDITS)

This project builds on the research, exploit chains, and tools of the Nintendo Switch 2 homebrew community. Almost all of the underlying ideas come from the upstream projects listed below; the work in this repository is porting this `ns2jb` approach to the Artemis Engine Lua 5.1 environment of *Nora 2 Demo*, along with re-baselining Nora 2 offsets, adapting Stage C, and providing a console-only frame runner and verification tools.

---

## Upstream Projects

- **`ns2jb`** — **pepsipu**, **kurumuz**
  Core `fsp-srv` exploit, race primitives, signed cache arithmetic, and the `ns2jb` engine (**GPL-2.0**).
- **`kaiHEN` & `libounce`** — **kurumuz** / **ouncebrew**
  `ro_takeover`, `bootstrap.bin`, `hen` / `game` payloads, and the Switch 2 `OUN0` homebrew toolchain.
  Upstream repo: <https://github.com/ouncebrew/kaihen>
- **`kaiHEN` 20261219.1 build** — **SeanHeuc** fork
  The specific build used for on-console verification in this project (including upstream `fbe992f` and other fixes): <https://github.com/SeanHeuc/kaihen/releases/tag/20261219.1>
- **`seedsow-semi-untethered` v1.0.2** — **rushinz**
  Standalone Lua 5.1 port for *Seedsow Lullaby* (`inject2` / `exploita` / `s2_*` module structure and `fsp-srv` chain); **the direct porting source of this project** (**GPL-2.0**).
  Upstream repo: <https://gitlab.com/rushinz/seedsow-semi-untethered>
- **`CivSwitch`** — **Gezine**
  Save / userland entry point research.
- **`CivSwitchFS`** — **Slapah**, **ItsNerisma** (**MIT**)
  Neighbor opening after alias, sequential handle closing + 2 MiB diff, and domain-table Loader scan architecture.
- **`CivSwitchFS-kaiHEN`** — **s8n** (**aveao**), **Netfreak25**
  `CivSwitchFS` + `kaiHEN` integration (**MIT**).
- **`Civ-Autoloader` v1.7.0-beta** — **SeanHeuc** (embeds `CivSwitchFS` 1.7.0)
  Reference for the v1.1.0 speedup work: `fsp-srv` deterministic wave engine, alias header overwrite waves, WINDOW SCORE diagnostics (the Stage B/C speedups in v1.1.0 were designed against this repository's approach; no code was copied directly): <https://github.com/SeanHeuc/Civ-Autoloader/releases/tag/v1.7.0-beta>
- **`switch-artemis-launcher`** — **alula**
  Artemis Engine Lua 5.1 ROP bootstrap and `http.lua` server (basis of the `inject2.lua` / `inject.iet` entry chain).
- **`seedsow-fs-kaihen`** — **Malev0**, **manupear**, **McGlowSticks**, **TheCrazy8**
  *Seedsow Lullaby* adaptation, `mac2jb` Launcher, and `fsp-srv` tuning.

---

## Changes in This Project

- Complete re-baselining of Nora 2 `sdk` / `main` offsets (SDK symbols, svc stubs, `.bss` singletons, 8 main ROP gadgets, `MALLOC/FREE`, etc.; see [OFFSETS.md](OFFSETS.md)).
- Adaptation to calling convention and stub differences (`svc #0x06` 32-bit return, `svc #0x21/#0x22` argument order, `svc #0x26` being `svcBreak` → switched to `pm:shell`/`pm:dmnt`).
- Thread ROP frame runtime: `create_thread_with_frame`, `longjmp` frame switching, alias unmap verification.
- `fsdirect.lua`: Nora 2's `save` mount has no CMIF session, so the mount object chain is read directly.
- Stage C: measured fsp-srv runtime layout, grouping of the 7 FS API workers and export of real KThread handles (`ThreadType+0x1B0`), donor staging, gate exchange, RO takeover ordering guard, 432-byte `BootstrapArgs` assembly, marker-driven wake protocol, notifier cloning and retirement, and HEN status query via `mig:usr`.
- Console-only delivery path: `exploita.lua` delivery config block + `s2_main` `onEnterFrame` frame runner (no coroutines, no PC/HTTP).
- v1.1.0 speedups: merged verification in `set_pointer`, removal of useless IPC reads in `gate.step`, skipping the always-failing `0x28000` bucket period probe and redundant alias reinstallation (both with readback-verified fallback), reducing `A` → `READY` from ~80–98 s to 51.7 s (single-attempt hit).
- Tools and documentation: `upload_resume.py`, `boot_watch.py`, `verify_nora.sh` and other offline gates, `log_test.py` test logs, and all documentation.

---

## Development Note (LLM Disclosure)

LLM (Claude) assistance was used during the development of this port (Nora 2 offset re-baselining, Stage C adaptation, frame runner, debugging tools, and documentation) for writing code, analyzing disassembly, and organizing documentation; all offsets, IPC/ROP buffers, guards, and the final chain were verified on an actual Switch 2 console. Static analysis used Ghidra 12.2 (invoked via REA 7.1.0). Testing and acceptance records are in [TESTING.md](TESTING.md).

---

## License

This project is released under the **GNU General Public License v2.0** (see [`LICENSE`](../LICENSE) in the repository root), compatible with upstream `ns2jb`, `seedsow-fs-kaihen`, and `seedsow-semi-untethered`.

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

## Third-Party Files in the Release Package (`release/*.zip`)

The `nora2-semi-untethered-v*.zip` archives under `release/` are JKSV-format save packages. To allow a single-import setup, the following files not originally created by this project are **included as-is**; all rights to them belong to their original authors / rights holders, and this project claims no rights over them — they are bundled only as files necessary to install this port:

| File | Source | Description |
| --- | --- | --- |
| `save9999.dat`, `saveg.dat`, `system.dat` | Native save data of *Nora 2 Demo* | Taken from the original save data of Nora 2 Demo; copyright belongs to the game's rights holder |
| `.nx_save_meta.bin` | JKSV export metadata | Generated by JKSV export; contains no personal information |
| `inject.iet`, `inject.lua`, `core.lua`, `http.lua` | Original Artemis Engine launcher base package (same origin as alula's `switch-artemis-launcher`) | Upstream repository declares no open-source license; preserved as-is with attribution |
| `proggy.ttf` | ProggyCleanTT font by Tristan Grimmer (`bluescan/proggyfonts`, MIT) | Console font |

- This project **does not include** the game itself, kaiHEN binaries (`bootstrap.bin` / `ro` / `hen` / `game`), or any commercial assets; kaiHEN must be downloaded separately from the upstream release (see [INSTALL.md](INSTALL.md)).
- If any of the above rights holders object to distribution of these bundled files, you may delete them and obtain replacements from legitimate sources; this project's own code (`lua/`, `tools/`, `docs/`) is released under GPL-2.0.

---

## Disclaimer

This project is for study and research only and does not provide the game itself or any kaiHEN binaries (`kaiHEN` must be downloaded from the upstream release and placed on the SD card per [INSTALL.md](INSTALL.md)). Any consequences arising from the use of this project are the sole responsibility of the user.
