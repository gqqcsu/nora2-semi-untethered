# Nora 2 偏移表（OFFSETS）

来源：*Nora 2 Demo*（`010012900d38a000`）exefs 的 `sdk` / `main`（NSO）解包后的内存镜像（`sdk.bin` / `main.bin`）的 `.dynsym` + 反汇编；以及 Stage C 在实机上只读探测得到的运行期结构。

所有地址都是**文件偏移 == 运行时偏移**（image base 0）。`core.lua` 以 `sdk_base + offset` / `main_base + offset` 使用。

---

## 1. SDK 段（`sdk.bin`）

### 1.1 有导出符号，可直接用

| 键名 | Nora 2 偏移 | 符号 | 说明 |
| --- | --- | --- | --- |
| `EVENT_INIT` | `0x0AA260` | `nn::os::InitializeEvent` | size 0x58 |
| `EVENT_FINALIZE` | `0x0AA2C0` | `nn::os::FinalizeEvent` | size 0x8 |
| `EVENT_SIGNAL` | `0x0AA2D0` | `nn::os::SignalEvent` | size 0xAC |
| `EVENT_CLEAR` | `0x0AA380` | `nn::os::ClearEvent` | size 0x30 |
| `EVENT_WAIT` | `0x0AA3B0` | `nn::os::WaitEvent` | size 0x80 |
| `EVENT_TRY_WAIT` | `0x0AA430` | `nn::os::TryWaitEvent` | size 0x50 |
| `OS_TICK` | `0x0ADAB0` | `nn::os::GetSystemTick` | `mrs x0,cntpct_el0; ret` |
| `OS_TICK_FREQ` | `0x0ADAC0` | `nn::os::GetSystemTickFrequency` | 返回 19,200,000 |
| `OS_GET_PRIO` | `0x0AD7F0` | `nn::os::GetThreadPriority` | 只读 `[x0+0x44]` |
| `OS_CHANGE_PRIO` | `0x0AD790` | `nn::os::ChangeThreadPriority(ThreadType*, int)` | 锁定 `th+0x1B0`，调 `ThreadManagerImplByHorizon::ChangePriority`，成功路径把新值写回 `th+0x44` |
| `THREAD_IMPL_GET_PRIORITY` | `0xB3DC0` | `ThreadManagerImplByHorizon::GetCurrentPriority` | `svcGetThreadPriority(th+0x1B8)-0x1C`，验证内核实际优先级 |
| `SM_GET_SERVICE` | `0x0C0780` | `nn::sm::GetServiceHandle` | size 0x128 |
| `FS_COMMIT_SAVE` | `0x05AE70` | `nn::fs::CommitSaveData` | size 0x20 |
| `MEMCPY` | `0x489890` | `memcpy` | size 0x358 |
| `MEMSET` | `0x4B47BC` | `memset` | size 0x138 |
| `LONGJMP` | `0x477EA4` | `longjmp` | size 0（汇编实现） |
| `PTHREAD_CREATE` | `0x47B784` | `pthread_create` | 4 字节 PLT 桩 → GOT → `__nnmusl_CreateThread` `0x4B9EE0` |
| `PTHREAD_JOIN` | `0x47B790` | `pthread_join` | 4 字节 PLT 桩 → GOT → `__nnmusl_WaitThread` `0x4BA228` |
| `PTHREAD_EXIT` | `0x47B780` | `pthread_exit` | 4 字节 PLT 桩 |

### 1.2 无导出符号，按 syscall 号定位（逐个反汇编确认）

| 键名 | Nora 2 偏移 | svc 号 | 桩形态 |
| --- | --- | --- | --- |
| `SVC_SET_MEM_PERM` | `0x0D966C` | `#0x02` | `svc; ret` |
| `SVC_QUERY_MEM` | `0x0D968C` | `#0x06` | **`str x1,[sp,#-0x10]!; svc; ldr x2,[sp]; str w1,[x2]`** |
| `SVC_SLEEP_THREAD` | `0x0D96D4` | `#0x0B` | `svc; ret` |
| `SVC_CLOSE_HANDLE` | `0x0D9764` | `#0x16` | `svc; ret` |
| `SVC_WAIT_SYNC` | `0x0D9774` | `#0x18` | `str x0,[sp,#-0x10]!; svc; ldr x2,[sp]; str w1,[x2]` |
| `SVC_CANCEL_SYNC` | `0x0D978C` | `#0x19` | `svc; ret` |
| `SVC_SIGNAL_EVENT` | `0x0D972C` | `#0x11` | `svc; ret`，接收裸 u32 event handle |
| `SVC_CLEAR_EVENT` | `0x0D9734` | `#0x12` | `svc; ret`，接收裸 u32 event handle |
| `SVC_SEND_SYNC_TLS` | `0x0D97CC` | `#0x21` | `svc; ret`（`x0=handle`，消息在 `armGetTls()` 的 0x100 TLS 缓冲） |
| `SVC_SEND_SYNC_USER` | `0x0D97D4` | `#0x22` | `svc; ret`，参数 `(buf, 0x1000, handle)` |
| `SVC_GET_THREAD_ID` | `0x0D97F4` | `#0x25` | `str x0,[sp,#-0x10]!; svc; ldr x2,[sp]; str x1,[x2]` |
| ~~旧标注：`SVC_GET_PROCESS_ID`~~ | `0x0D980C` | `#0x26` | 实为 **`svcBreak`**（`svc; ret`）；不是 GetProcessId |
| `SVC_GET_INFO` | `0x0D9824` | `#0x29` | `str x0,[sp,#-0x10]!; svc; ldr x2,[sp]; str x1,[x2]` |
| `SVC_WAIT_ADDRESS` | `0x0D989C` | `#0x34` | `svc; ret` |
| `SVC_SIGNAL_ADDRESS` | `0x0D98A4` | `#0x35` | `svc; ret` |
| `SVC_EXIT_THREAD` | `0x0D96CC` | `#0x0A` | `svc; ret` |

> **更正（2026-12-19，逐条核对 libnx 与 `sdk.bin`）**：`0x0D980C` 的指令是 `svc #0x26; ret`；libnx `switch/kernel/svc.h` 注明 `#0x26` = `svcBreak`，`#0x24` 才是 `svcGetProcessId`。`sdk.bin` 全段没有 `svc #0x24` 或 `0xD4000481` 编码，故 Nora 2 SDK 无 GetProcessId 桩；需要 FS 的 PID 时走 `pm:shell` cmd 12（`pmshellGetProcessId`，u64 in/out）或 `pm:dmnt` cmd 2（`pmdmntGetProcessId`）。
>
> **注意**：`SVC_SIGNAL_EVENT` / `SVC_CLEAR_EVENT` 必须使用接收 u32 句柄的裸 `svcSignalEvent` / `svcClearEvent` 包装（`0x0D972C` / `0x0D9734`），不能用 `nn::os::SignalEvent` / `ClearEvent`（它们接收 `EventType*` 指针）。Nora 2 没有已定位的、句柄语义的 `TryWaitThread` 包装，`TRY_WAIT_THREAD = nil`；当前 bootstrap（20261219.1）不读取 `args+0x110`（`pthreadTryWait`），因此 Stage C 把它置 0 即可。

### 1.3 `.bss` 单例（无符号，运行时才有内容）

| 键名 | 地址 | 说明 |
| --- | --- | --- |
| `MOUNT_TABLE_HEAD` | `0xB166F0` | `fs::detail::MountTable` 实例基址。`+0x00` = next（哨兵自指）、`+0x08` = prev、`+0x10` = 内部锁，节点 `+0x10` 起 16 字节挂载名；节点 `-0x08` 是 accessor |
| `FS_PROXY_SINGLETON` | `0xB16900` | `GetFileSystemProxyServiceObject` 的惰性单例；`+0x20` 是 `SharedPointer<IFileSystemProxy>`、`+0x28` 是初始化标志、`+0x3A8` 是会话句柄池 |
| `APP_SM_HANDLE_SLOT` | `0xB1CF38` | `GetServiceHandle` 从 `0xB1CF30` 读 SM 客户端指针（`[0xB1CF38]`），不是裸句柄 |

### 1.4 ROP gadget —— 全部在 **main** 段

`core.lua` 里 `local function code(va) return main_base + va end`，所以下面 8 个地址是 `main_base + offset`，不是 `sdk_base + offset`；已用 `main.bin` 反汇编逐条确认。

| 键名 | 地址 | 指令 |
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

## 2. main 段（`main.bin`）

| 键名 | Nora 2 偏移 | 符号 | 说明 |
| --- | --- | --- | --- |
| `MALLOC` | `0x228FE0` | `malloc` | size 0x60，内部走 `0x22AB98` |
| `FREE` | `0x229040` | `free` | size 0x1C，内部走 `0x22A008` |
| `G_LOAD_X0` | `0x076780` | — | 同 `g_load_x0` |
| `G_LOAD_X19` | `0x01EEE8` | — | 同 `g_load_x19` |
| `G_PEEK_X0_X19` | `0x1463C8` | — | 同 `g_peek_x0_x19` |
| `G_STORE_X0_X19` | `0x066970` | — | 同 `g_store_x0_x19` |
| `G_CALL3_VOID` | `0x0B6970` | — | 同 `g_call3_void`（同时清零 x3/x4，可直接用于 2 参调用） |
| `G_LOAD_X8_CALL5` | `0x22391C` | — | 同 `g_load_x8_call5` |
| `G_BRANCH_X2` | `0x1C35D4` | — | 同 `g_branch_x2` |
| `G_BLR_X8_KEEP_X0` | `0x002F20` | — | 同 `g_blr_x8_keep_x0` |

`G_CALL2` 在 Nora 2 里不需要单独存在：`G_CALL3_VOID` 已同时清零 `x3`/`x4`，可直接用于 2 参调用（多余的 `x2` 会被被调函数忽略）。`s2_prim.build_worker_frame` 的 `+0x48` 槽填 `G_CALL3_VOID = 0x0B6970`，`+0x58` 的 `G_STORE` 填 `0x066970`。

---

## 3. 调用约定差异（移植时必改/必核对）

### 3.1 `SVC_QUERY_MEM` 参数顺序与返回值

Nora 2 的 `svc #0x06` 桩是 `str x1,[sp,#-0x10]!; svc; ldr x2,[sp]; str w1,[x2]`：

- `x0` = `MemoryInfo*`，`x1` = `u32* pageinfo`，`x2` = 地址
- 调用写法 `N.call_deep(QUERY, q_info, q_state, addr, 0, 0)` 与 Seedsow 相同，但返回值只写 32 位（`str w1`）。

### 3.2 `SVC_SEND_SYNC_USER` 参数顺序

`svc #0x22` 的 ABI 为 `(buf, size, handle)`；`rt.send_ipc(handle, buf)` 内部 `SEND_USER(buf, 0x1000, handle)` 一致。

### 3.3 `MOUNT_TABLE` 遍历

MountTable 布局与 Seedsow 完全相同（`0x58260` 的 `ldr x24,[x23,#8]` + `add x0,x24,#0x10` + `sub x8,x24,#8` 三处一致）：`rt.list_mounts()` 从 `head+0x08` 沿 `prev` 链走，节点 `-0x08` 是 accessor、`+0x10` 是 16 字节名。只需改 `MOUNT_TABLE_HEAD` 数值。

---

## 4. 与 Seedsow 的对照（证明不能照抄）

| 功能 | Seedsow v1.0.2 | Nora 2 | 差异 |
| --- | --- | --- | --- |
| `FS_COMMIT_SAVE` | `0x0A7F70` | `0x05AE70` | 不同 |
| `EVENT_INIT` | `0x1324E0` | `0x0AA260` | 不同 |
| `EVENT_WAIT` | `0x132680` | `0x0AA3B0` | 不同 |
| `EVENT_SIGNAL` | `0x132520` | `0x0AA2D0` | 不同 |
| `OS_TICK` | `0x137240` | `0x0ADAB0` | 不同 |
| `PTHREAD_CREATE` | `0x142180` | `0x47B784` | 不同 |
| `PTHREAD_JOIN` | `0x142480` | `0x47B790` | 不同 |
| `SM_GET_SERVICE` | `0x14CC90` | `0x0C0780` | 不同 |
| `SVC_GET_INFO` | `0x168CA4` | `0x0D9824` | 不同 |
| `SVC_QUERY_MEM` | `0x168B0C` | `0x0D968C` | 不同 |
| `MOUNT_TABLE_HEAD` | `0xB35868` | `0xB166F0` | 不同 |
| `MEMCPY` | `0x5224E0` | `0x489890` | 不同 |
| `MEMSET` | `0x522AF0` | `0x4B47BC` | 不同 |
| `LONGJMP` | `0x5511B4` | `0x477EA4` | 不同 |
| `MALLOC` | `0x262160` | `0x228FE0` | 不同 |
| `FREE` | `0x2621B0` | `0x229040` | 不同 |

---

## 5. 运行期实测结构（真机）

### 5.1 `save` 挂载与 `FileSystemAccessor`（`fsdirect.lua` / `s2_race.lua`）

```text
MountTable head = sdk + 0xB166F0
  head+0x08 = first node
  node = accessor + 8
  accessor+0x00 = vtable
  accessor+0x18 = mount name
  accessor+0x28 = impl (FileSystemServiceObjectAdapter*)

save 挂载对象链（Nora 2 没有可克隆的 save CMIF 会话）：
  accessor+0x28 -> impl
  impl+0x08     -> CmifProxy<IFileSystem>
  proxy+0x10    -> session manager
  proxy+0x18    -> remote objectId
  manager+0x40  -> pool head 节点；节点首 u32 = 借用的 fsp-srv domain 会话句柄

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
  +0x78 Commit       sdk+0x57D20  (遍历链表加锁，直接调有崩溃风险)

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

### 5.2 Stage C 布局（`fsp-srv` 进程内，真机只读探测）

- fsp-srv 自己的 SDK 基址 `sdk` 明显不同于游戏 `gameSdk`（例：`0x73503ee000` vs `0x4404cd1000`）。
- **线程环**：`layout.sdk + 0x830`，共 25 个节点；按 entry 分组唯一得到 **7 个 API worker**（`+0x1B8` 的 tid 为 `0x49..0x4f`；另有 1 个同栈大小但不同入口的线程，分组必要）。
- **FS worker `ThreadType`**：`+0x1B0` = kernel handle，`+0x1B8` = thread id（2026-12-19 在 fork 20261219.1 上修正；Nora 2 游戏自身 SDK 的 `ThreadType` 是 `+0x1B0` 锁、`+0x1B8` handle）。
- domain manager/table 匹配，Loader root 唯一；`holderVptr = rootVptr - 0x7D78`，capture 窗口内 74 个 slot 携带该 vptr。
- `manager+0x410` 的 7×0x110 waiter 布局成立，waiter 4 的 `+0x10` 指向 slot 72（selection 偏移语义）。
- `sdk+0x12a0` 读到候选 SM handle（例 `0x200fc`）。
- plain-root 协议：clone 后的 plain root 对 cmd 18 / cmd 510 均 `transport=0/result=0`；`domain-cmd18` 也成功。

### 5.3 线程状态机（`sdk.bin` 静态，`REA-STATIC-ANALYSIS`）

| 符号 | 偏移 |
| --- | --- |
| `nn::os::CreateThread` 6 参 / 7 参 | `0xAD440` / `0xAD3E0` |
| `ThreadManager::CreateThread` 6 参 / 7 参 | `0xAF8E0` / `0xAF630` |
| `ThreadManager::CreateAliasStackUnsafe` | `0xAF520` |
| `ThreadManager::WaitThread` / `DestroyThread` | `0xAF960` / `0xAF9C0` |
| `ThreadManagerImplByHorizon::MapAliasStack` / `UnmapAliasStack` | `0xB3840` / `0xB3980` |
| `ThreadManagerImplByHorizon::WaitForExitThread` | `0xB3CB0` |
| `ThreadManagerImplByHorizon::DestroyThreadUnsafe` | `0xB3C60` |
| `nn::diag::detail::AbortImpl` | `0x4BDE20` / `0x4BEC60` |

- `ThreadType` 写入字段：`+0x40` 状态（StartThread 置 3）、`+0x41` alias active、`+0x44` 用户优先级、`+0x48/+0x50` 原始/alias 栈、`+0x58` 栈大小、`+0x60` 用户参数、`+0x68` 用户入口。
- `CreateAliasStackUnsafe` 失败 → `AbortImpl`（进程直接 abort，与“连接重置且无输出”的现象吻合）。
- `WaitThread` 丢弃 `UnmapAliasStack` 的返回值；所以 `s2_rt` 用 `svcQueryMemory` 验证 alias 区已解除映射。
