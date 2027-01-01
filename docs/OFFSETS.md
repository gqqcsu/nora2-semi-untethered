# Nora 2 Offset Table (OFFSETS)

Source: `.dynsym` + disassembly of the unpacked memory images (`sdk.bin` / `main.bin`) of *Nora 2 Demo* (`010012900d38a000`) exefs `sdk` / `main` (NSO); plus runtime structures probed read-only on console during Stage C.

All addresses are **file offset == runtime offset** (image base 0). `core.lua` uses them as `sdk_base + offset` / `main_base + offset`.

---

## 1. SDK Segment (`sdk.bin`)

### 1.1 Exported symbols, directly usable

| Key | Nora 2 Offset | Symbol | Description |
| --- | --- | --- | --- |
| `EVENT_INIT` | `0x0AA260` | `nn::os::InitializeEvent` | size 0x58 |
| `EVENT_FINALIZE` | `0x0AA2C0` | `nn::os::FinalizeEvent` | size 0x8 |
| `EVENT_SIGNAL` | `0x0AA2D0` | `nn::os::SignalEvent` | size 0xAC |
| `EVENT_CLEAR` | `0x0AA380` | `nn::os::ClearEvent` | size 0x30 |
| `EVENT_WAIT` | `0x0AA3B0` | `nn::os::WaitEvent` | size 0x80 |
| `EVENT_TRY_WAIT` | `0x0AA430` | `nn::os::TryWaitEvent` | size 0x50 |
| `OS_TICK` | `0x0ADAB0` | `nn::os::GetSystemTick` | `mrs x0,cntpct_el0; ret` |
| `OS_TICK_FREQ` | `0x0ADAC0` | `nn::os::GetSystemTickFrequency` | returns 19,200,000 |
| `OS_GET_PRIO` | `0x0AD7F0` | `nn::os::GetThreadPriority` | reads only `[x0+0x44]` |
| `OS_CHANGE_PRIO` | `0x0AD790` | `nn::os::ChangeThreadPriority(ThreadType*, int)` | locks `th+0x1B0`, calls `ThreadManagerImplByHorizon::ChangePriority`, writes the new value back to `th+0x44` on success |
| `THREAD_IMPL_GET_PRIORITY` | `0xB3DC0` | `ThreadManagerImplByHorizon::GetCurrentPriority` | `svcGetThreadPriority(th+0x1B8)-0x1C`, verifies actual kernel priority |
| `SM_GET_SERVICE` | `0x0C0780` | `nn::sm::GetServiceHandle` | size 0x128 |
| `FS_COMMIT_SAVE` | `0x05AE70` | `nn::fs::CommitSaveData` | size 0x20 |
| `MEMCPY` | `0x489890` | `memcpy` | size 0x358 |
| `MEMSET` | `0x4B47BC` | `memset` | size 0x138 |
| `LONGJMP` | `0x477EA4` | `longjmp` | size 0 (assembly implementation) |
| `PTHREAD_CREATE` | `0x47B784` | `pthread_create` | 4-byte PLT stub → GOT → `__nnmusl_CreateThread` `0x4B9EE0` |
| `PTHREAD_JOIN` | `0x47B790` | `pthread_join` | 4-byte PLT stub → GOT → `__nnmusl_WaitThread` `0x4BA228` |
| `PTHREAD_EXIT` | `0x47B780` | `pthread_exit` | 4-byte PLT stub |

### 1.2 No exported symbols, located by syscall number (each confirmed by disassembly)

| Key | Nora 2 Offset | svc number | Stub form |
| --- | --- | --- | --- |
| `SVC_SET_MEM_PERM` | `0x0D966C` | `#0x02` | `svc; ret` |
| `SVC_QUERY_MEM` | `0x0D968C` | `#0x06` | **`str x1,[sp,#-0x10]!; svc; ldr x2,[sp]; str w1,[x2]`** |
| `SVC_SLEEP_THREAD` | `0x0D96D4` | `#0x0B` | `svc; ret` |
| `SVC_CLOSE_HANDLE` | `0x0D9764` | `#0x16` | `svc; ret` |
| `SVC_WAIT_SYNC` | `0x0D9774` | `#0x18` | `str x0,[sp,#-0x10]!; svc; ldr x2,[sp]; str w1,[x2]` |
| `SVC_CANCEL_SYNC` | `0x0D978C` | `#0x19` | `svc; ret` |
| `SVC_SIGNAL_EVENT` | `0x0D972C` | `#0x11` | `svc; ret`, takes a raw u32 event handle |
| `SVC_CLEAR_EVENT` | `0x0D9734` | `#0x12` | `svc; ret`, takes a raw u32 event handle |
| `SVC_SEND_SYNC_TLS` | `0x0D97CC` | `#0x21` | `svc; ret` (`x0=handle`, message in the 0x100 TLS buffer of `armGetTls()`) |
| `SVC_SEND_SYNC_USER` | `0x0D97D4` | `#0x22` | `svc; ret`, arguments `(buf, 0x1000, handle)` |
| `SVC_GET_THREAD_ID` | `0x0D97F4` | `#0x25` | `str x0,[sp,#-0x10]!; svc; ldr x2,[sp]; str x1,[x2]` |
| ~~Old label: `SVC_GET_PROCESS_ID`~~ | `0x0D980C` | `#0x26` | Actually **`svcBreak`** (`svc; ret`); not GetProcessId |
| `SVC_GET_INFO` | `0x0D9824` | `#0x29` | `str x0,[sp,#-0x10]!; svc; ldr x2,[sp]; str x1,[x2]` |
| `SVC_WAIT_ADDRESS` | `0x0D989C` | `#0x34` | `svc; ret` |
| `SVC_SIGNAL_ADDRESS` | `0x0D98A4` | `#0x35` | `svc; ret` |
| `SVC_EXIT_THREAD` | `0x0D96CC` | `#0x0A` | `svc; ret` |

> **Correction (2026-12-19, verified line-by-line against libnx and `sdk.bin`)**: The instruction at `0x0D980C` is `svc #0x26; ret`; libnx `switch/kernel/svc.h` notes `#0x26` = `svcBreak`, while `#0x24` is `svcGetProcessId`. The entire `sdk.bin` contains no `svc #0x24` or `0xD4000481` encoding, so the Nora 2 SDK has no GetProcessId stub; to obtain a PID for FS, use `pm:shell` cmd 12 (`pmshellGetProcessId`, u64 in/out) or `pm:dmnt` cmd 2 (`pmdmntGetProcessId`).
>
> **Note**: `SVC_SIGNAL_EVENT` / `SVC_CLEAR_EVENT` must use the raw `svcSignalEvent` / `svcClearEvent` wrappers taking a u32 handle (`0x0D972C` / `0x0D9734`), not `nn::os::SignalEvent` / `ClearEvent` (which take an `EventType*` pointer). Nora 2 has no identified handle-semantics `TryWaitThread` wrapper, so `TRY_WAIT_THREAD = nil`; the current bootstrap (20261219.1) does not read `args+0x110` (`pthreadTryWait`), so Stage C simply sets it to 0.

### 1.3 `.bss` singletons (no symbols, populated only at runtime)

| Key | Address | Description |
| --- | --- | --- |
| `MOUNT_TABLE_HEAD` | `0xB166F0` | Base of the `fs::detail::MountTable` instance. `+0x00` = next (sentinel self-reference), `+0x08` = prev, `+0x10` = internal lock; node `+0x10` starts the 16-byte mount name; node `-0x08` is the accessor |
| `FS_PROXY_SINGLETON` | `0xB16900` | Lazy singleton of `GetFileSystemProxyServiceObject`; `+0x20` is `SharedPointer<IFileSystemProxy>`, `+0x28` is the initialization flag, `+0x3A8` is the session handle pool |
| `APP_SM_HANDLE_SLOT` | `0xB1CF38` | `GetServiceHandle` reads the SM client pointer from `0xB1CF30` (`[0xB1CF38]`), not a raw handle |

### 1.4 ROP gadgets — all in the **main** segment

In `core.lua`, `local function code(va) return main_base + va end`, so the 8 addresses below are `main_base + offset`, not `sdk_base + offset`; each has been confirmed by disassembling `main.bin`.

| Key | Address | Instructions |
| --- | --- | --- |
| `g_load_x0` | `0x076780` | `ldr x0,[sp,#8]; ldp x29,x30,[sp,#0x10]; add sp,#0x20; ret` |
| `g_load_x19` | `0x01EEE8` | `ldp x29,x30,[sp,#0x10]; ldr x19,[sp,#8]; ldr d8,[sp],#0x20; ret` |
| `g_peek_x0_x19` | `0x1463C8` | `ldr x0,[x19]; ldp x29,x30,[sp,#0x10]; ldp x20,x19,[sp],#0x20; ret` |
| `g_store_x0_x19` | `0x066970` | `str x0,[x19]; ldp x29,x30,[sp,#0x10]; ldp x20,x19,[sp],#0x20; ret` |
| `g_call3_void` | `0x0B6970` | `ldr x8,[x0,#8]; x0=[x19+0x50]; x3=0; x1,x2=[x19+0x20]; x4=0; blr x8; ... ret` |
| `g_load_x8_call5` | `0x22391C` | `ldp x8,x9,[sp]; ldp x29,x30,[sp,#0x20]; stp x8,x9,[x19]; ldr x19,[sp,#0x10]; add sp,#0x30; ret` |
| `g_branch_x2` | `0x1C35D4` | `ldr x2,[sp,#8]; ldp x29,x30,[sp,#0x10]; mov x1,x0; mov x0,x19; ldr x19,[sp],#0x20; br x2` |
| `g_blr_x8_keep_x0` | `0x002F20` | `blr x8; ldp x29,x30,[sp,#0x10]; ldr x19,[sp],#0x20; ret` |

---

## 2. main Segment (`main.bin`)

| Key | Nora 2 Offset | Symbol | Description |
| --- | --- | --- | --- |
| `MALLOC` | `0x228FE0` | `malloc` | size 0x60, internally goes through `0x22AB98` |
| `FREE` | `0x229040` | `free` | size 0x1C, internally goes through `0x22A008` |
| `G_LOAD_X0` | `0x076780` | — | same as `g_load_x0` |
| `G_LOAD_X19` | `0x01EEE8` | — | same as `g_load_x19` |
| `G_PEEK_X0_X19` | `0x1463C8` | — | same as `g_peek_x0_x19` |
| `G_STORE_X0_X19` | `0x066970` | — | same as `g_store_x0_x19` |
| `G_CALL3_VOID` | `0x0B6970` | — | same as `g_call3_void` (also clears x3/x4, so it can be used directly for 2-argument calls) |
| `G_LOAD_X8_CALL5` | `0x22391C` | — | same as `g_load_x8_call5` |
| `G_BRANCH_X2` | `0x1C35D4` | — | same as `g_branch_x2` |
| `G_BLR_X8_KEEP_X0` | `0x002F20` | — | same as `g_blr_x8_keep_x0` |

`G_CALL2` does not need to exist separately in Nora 2: `G_CALL3_VOID` already clears `x3`/`x4` at the same time, so it can be used directly for 2-argument calls (the extra `x2` is ignored by the callee). Slot `+0x48` in `s2_prim.build_worker_frame` holds `G_CALL3_VOID = 0x0B6970`, and `G_STORE` at `+0x58` holds `0x066970`.

---

## 3. Calling Convention Differences (Must Change / Verify When Porting)

### 3.1 `SVC_QUERY_MEM` argument order and return value

Nora 2's `svc #0x06` stub is `str x1,[sp,#-0x10]!; svc; ldr x2,[sp]; str w1,[x2]`:

- `x0` = `MemoryInfo*`, `x1` = `u32* pageinfo`, `x2` = address
- The call `N.call_deep(QUERY, q_info, q_state, addr, 0, 0)` is written the same way as Seedsow, but the return value is written only as 32 bits (`str w1`).

### 3.2 `SVC_SEND_SYNC_USER` argument order

The ABI of `svc #0x22` is `(buf, size, handle)`; `rt.send_ipc(handle, buf)` internally uses `SEND_USER(buf, 0x1000, handle)`, which matches.

### 3.3 `MOUNT_TABLE` traversal

The MountTable layout is identical to Seedsow (the three sites at `0x58260` — `ldr x24,[x23,#8]`, `add x0,x24,#0x10`, and `sub x8,x24,#8` — all match): `rt.list_mounts()` walks the `prev` chain from `head+0x08`, with the accessor at node `-0x08` and the 16-byte name at `+0x10`. Only the `MOUNT_TABLE_HEAD` value needs to be changed.

---

## 4. Comparison with Seedsow (Why Code Cannot Be Copied Verbatim)

| Function | Seedsow v1.0.2 | Nora 2 | Difference |
| --- | --- | --- | --- |
| `FS_COMMIT_SAVE` | `0x0A7F70` | `0x05AE70` | different |
| `EVENT_INIT` | `0x1324E0` | `0x0AA260` | different |
| `EVENT_WAIT` | `0x132680` | `0x0AA3B0` | different |
| `EVENT_SIGNAL` | `0x132520` | `0x0AA2D0` | different |
| `OS_TICK` | `0x137240` | `0x0ADAB0` | different |
| `PTHREAD_CREATE` | `0x142180` | `0x47B784` | different |
| `PTHREAD_JOIN` | `0x142480` | `0x47B790` | different |
| `SM_GET_SERVICE` | `0x14CC90` | `0x0C0780` | different |
| `SVC_GET_INFO` | `0x168CA4` | `0x0D9824` | different |
| `SVC_QUERY_MEM` | `0x168B0C` | `0x0D968C` | different |
| `MOUNT_TABLE_HEAD` | `0xB35868` | `0xB166F0` | different |
| `MEMCPY` | `0x5224E0` | `0x489890` | different |
| `MEMSET` | `0x522AF0` | `0x4B47BC` | different |
| `LONGJMP` | `0x5511B4` | `0x477EA4` | different |
| `MALLOC` | `0x262160` | `0x228FE0` | different |
| `FREE` | `0x2621B0` | `0x229040` | different |

---

## 5. Measured Runtime Structures (On Console)

### 5.1 `save` mount and `FileSystemAccessor` (`fsdirect.lua` / `s2_race.lua`)

```text
MountTable head = sdk + 0xB166F0
  head+0x08 = first node
  node = accessor + 8
  accessor+0x00 = vtable
  accessor+0x18 = mount name
  accessor+0x28 = impl (FileSystemServiceObjectAdapter*)

save mount object chain (Nora 2 has no clonable save CMIF session):
  accessor+0x28 -> impl
  impl+0x08     -> CmifProxy<IFileSystem>
  proxy+0x10    -> session manager
  proxy+0x18    -> remote objectId
  manager+0x40  -> pool head node; node's first u32 = borrowed fsp-srv domain session handle

FileSystemAccessor vtable:
  +0x10 CreateFile   sdk+0x572F0
  +0x18 DeleteFile   sdk+0x573A0
  +0x20 CreateDir    sdk+0x57430
  +0x28 DeleteDir    sdk+0x574C0
  +0x30 DeleteDirRec sdk+0x57550
  +0x40 RenameFile   sdk+0x57670
  +0x48 RenameDir    sdk+0x57740
  +0x50 GetEntryType sdk+0x57810
  +0x58 FreeSpace    sdk+0x578C0
  +0x60 TotalSpace   sdk+0x57970
  +0x68 OpenFile     sdk+0x57A20
  +0x78 Commit       sdk+0x57D20  (traverses linked list and locks; calling directly risks a crash)

FileAccessor:
  sdk+0x56C80 Write(offset, buf, size, option)
  sdk+0x56DC0 Flush
  sdk+0x56E30 SetSize
  sdk+0x56EB0 GetSize

FileSystemServiceObjectAdapter:
  sdk+0x6EFD0 DoCommit  (this=impl, rc=0x0)
  sdk+0x6E000 DoWrite
  sdk+0x6EB10 DoGetFreeSpaceSize
```

### 5.2 Stage C layout (inside the `fsp-srv` process, read-only probe on console)

- fsp-srv's own SDK base `sdk` differs markedly from the game's `gameSdk` (e.g. `0x73503ee000` vs `0x4404cd1000`).
- **Thread ring**: `layout.sdk + 0x830`, 25 nodes total; grouping by entry uniquely yields **7 API workers** (`+0x1B8` tids are `0x49..0x4f`; there is another thread with the same stack size but a different entry, so grouping is necessary).
- **FS worker `ThreadType`**: `+0x1B0` = kernel handle, `+0x1B8` = thread id (corrected on 2026-12-19 on fork 20261219.1; the Nora 2 game's own SDK `ThreadType` has `+0x1B0` lock, `+0x1B8` handle).
- domain manager/table matches, Loader root is unique; `holderVptr = rootVptr - 0x7D78`, carried by 74 slots in the capture window.
- The 7×0x110 waiter layout at `manager+0x410` holds; waiter 4's `+0x10` points to slot 72 (selection offset semantics).
- `sdk+0x12a0` reads a candidate SM handle (e.g. `0x200fc`).
- plain-root protocol: the cloned plain root returns `transport=0/result=0` for both cmd 18 and cmd 510; `domain-cmd18` also succeeds.

### 5.3 Thread state machine (`sdk.bin` static analysis, `REA-STATIC-ANALYSIS`)

| Symbol | Offset |
| --- | --- |
| `nn::os::CreateThread` 6 args / 7 args | `0xAD440` / `0xAD3E0` |
| `ThreadManager::CreateThread` 6 args / 7 args | `0xAF8E0` / `0xAF630` |
| `ThreadManager::CreateAliasStackUnsafe` | `0xAF520` |
| `ThreadManager::WaitThread` / `DestroyThread` | `0xAF960` / `0xAF9C0` |
| `ThreadManagerImplByHorizon::MapAliasStack` / `UnmapAliasStack` | `0xB3840` / `0xB3980` |
| `ThreadManagerImplByHorizon::WaitForExitThread` | `0xB3CB0` |
| `ThreadManagerImplByHorizon::DestroyThreadUnsafe` | `0xB3C60` |
| `nn::diag::detail::AbortImpl` | `0x4BDE20` / `0x4BEC60` |

- `ThreadType` fields written: `+0x40` state (StartThread sets 3), `+0x41` alias active, `+0x44` user priority, `+0x48/+0x50` raw / alias stack, `+0x58` stack size, `+0x60` user argument, `+0x68` user entry.
- `CreateAliasStackUnsafe` failure → `AbortImpl` (the process aborts directly, matching the observed "connection reset with no output" symptom).
- `WaitThread` discards the result of `UnmapAliasStack`; therefore `s2_rt` uses `svcQueryMemory` to verify that the alias region has been unmapped.

### 5.4 `nn::oe` / `ISelfController` clean-exit offsets (v1.4.0, `base/unpacked/sdk.bin`)

All offsets below were verified against `base/unpacked/sdk.bin` (SHA-256 `b06131ed67d820da6edc34b6495b3fa1fe03145991309f19777df21627feb052`) via MOD0 `dynamic` → `.dynsym` / `DT_JMPREL` and disassembly (`otool -tv`):

| Name | Offset | Evidence |
| --- | --- | --- |
| `nn::oe::ExitApplication` (`_ZN2nn2oe15ExitApplicationEv`) | `0x1E7010` | `.dynsym` index 9214, size 0x68; first 16 B `f30f1ef8fd7b01a9fd430091684b0090`. Calls `GetSelfController` → `vptr+0x20`, on non-zero Result calls `AbortImpl` (`0x4BEC60`), on `0` loops `SleepThread`. |
| `ISelfController` CMIF `Exit` wrapper (`CmifProxyImpl<ISelfController...>::_nn_sf_sync_ExitEv`) | `0x0F1260` | `.dynsym` size 0x20; first 12 B `fd7bbfa9fd03009100200091`. `add x0,#0x8; mov w1,#0; bl Process` → returns u32 `Result` in `w0` (never calls `AbortImpl` on non-zero). |
| `nn::am::GetSelfController` (`_ZN2nn2am17GetSelfControllerEv`) | `0x0ECD40` | Reads `[ [sdk+0xB0C410] + 0x3A8 ]`. |
| `g_Interfaces` pointer slot (`_ZN2nn2am12g_InterfacesE`) | `0xB0C410` | `JMPREL` GOT of PLT `0x4C8EA0` symbol index 7535, `SHN` 16. |
| `selfController` field in `g_Interfaces` | `+0x3A8` | `ldr x19,[x8,#0x3a8]` at `0xECD54`. |
| `ISelfController::Exit` slot in `selfController` vtable | `vptr+0x20` | `ldr x8,[x0]; ldr x8,[x8,#0x20]; blr x8` at `0x1E7030–0x1E7038` → `sdk+0xF1260`. |
| `__nnmusl_CreateThread` `ThreadType*` layout | `pthread_t` == `ThreadType*`, handle at `+0x1B8` | `0x4BA064` calls `nn::os::CreateThread(x24, ...)` with `x24` stored to `*out`; `ThreadManager::CreateThread` writes kernel handle at `[ThreadType+0x1B8]` (`0xB3A80`). |
