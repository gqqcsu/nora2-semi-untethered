-- fsdirect.lua — call FileSystemAccessor member functions directly, bypassing the mount table handle/objId
-- Verified (Nora 2 on-device, 2026-12-13):
--   GetFreeSpaceSize  rc=0x0, free=31.42 MiB
--   CreateFile        rc=0x0
--   OpenFile          rc=0x0, returns FileAccessor*
--   FileAccessor::Write(option=1)  rc=0x0, 7 MiB large write succeeded
--   FileAccessor::GetSize          rc=0x0
--   CreateDirectory / DeleteDirectory / GetEntryType rc=0x0
--
-- Usage:
--   local D = require("fsdirect")
--   local acc = D.find_mount("save")
--   local free = D.free_space(acc)
--   local ok = D.create_file(acc, "/hole/commit_data", size)
--
-- Key: the this pointer must be a FileSystemAccessor instance (mount.accessor),
-- not mount.impl. impl is FileSystemServiceObjectAdapter with different vtable slots.
-- DeleteFile returns 0xE02 (InvalidPointer) on Nora 2, so it is not used; cleanup can use
-- overwrite + directory delete, or simply leave it for the next run to overwrite.

local M = {}

local function u64(s, off)
  local v = 0
  for i = 7, 0, -1 do v = v * 256 + (s:byte(off + i + 1) or 0) end
  return v
end

-- Nora 2 SDK offsets (file offset == runtime offset)
local SDK_OFF = {
  CREATE_FILE        = 0x572f0,
  DELETE_FILE        = 0x573a0,
  CREATE_DIR         = 0x57430,
  DELETE_DIR         = 0x574c0,
  DELETE_DIR_REC     = 0x57550,
  RENAME_FILE        = 0x57670,
  RENAME_DIR         = 0x57740,
  GET_ENTRY_TYPE     = 0x57810,
  GET_FREE_SPACE     = 0x578c0,
  GET_TOTAL_SPACE    = 0x57970,
  OPEN_FILE          = 0x57a20,
  OPEN_DIR           = 0x57ba0,
  FILE_WRITE         = 0x56c80,
  FILE_FLUSH         = 0x56dc0,
  FILE_SET_SIZE      = 0x56e30,
  FILE_GET_SIZE      = 0x56eb0,
}

-- Mount table walk: uses n2h MEMCPY + string buffer, the exact same stable path as diag.lua.
-- Does not depend on s2_rt (bind_n2h crashes in the current environment); only relies on _G.n2h.
local function n2h()
  local N = _G.n2h
  assert(type(N) == "table", "fsdirect: _G.n2h missing")
  return N
end

-- Keep the source strings reachable from this module's own upvalue table.
-- Storing them in _G was enough inside /eval chunks but not from a required
-- module on this engine; the GC could move/reclaim them before the native
-- call read the pointer.
local PIN = {}

local function pin(obj)
  PIN[#PIN + 1] = obj
  if #PIN > 32 then table.remove(PIN, 1) end
  return obj
end

local function memcpy_to_string(N, addr, len)
  local buf = pin(string.rep("\0", len))
  local dst = N.str_addr(buf) + 0x18
  N.call_deep(N.sdk_base + 0x489890, dst, addr, len, 0, 0)
  return buf
end

local function list_mounts()
  local N = n2h()
  local SDK = N.sdk_base
  local head = SDK + 0xB166F0
  local hb = memcpy_to_string(N, head, 0x20)
  local cur = u64(hb, 8)
  local out = {}
  for _ = 1, 16 do
    if cur == head or cur == 0 then break end
    local ab = memcpy_to_string(N, cur, 0x40)
    local name = (ab:sub(0x11, 0x20):gsub("%z.*$", ""))
    -- `cur` is the list node; the FileSystemAccessor starts 8 bytes before it
    -- (same convention as rt.list_mounts and diag.lua).
    out[#out + 1] = {
      name = name,
      accessor = cur - 8,
      impl = u64(ab, 0x20),
      next = u64(ab, 0x08),
    }
    cur = out[#out].next
  end
  return out
end

function M.find_mount(rt_or_nil, P_or_nil, name)
  local list = list_mounts()
  for _, m in ipairs(list) do
    if m.name == name then return m end
  end
  return nil
end

-- Call FileSystemAccessor member functions in the SDK directly, this = m.accessor
local function call_acc(rt_or_nil, m, off, a1, a2, a3, a4)
  local N = n2h()
  return N.call_deep(N.sdk_base + off, m.accessor, a1 or 0, a2 or 0, a3 or 0, a4 or 0)
end

-- GetFreeSpaceSize: returns the byte count, or -1 on failure
function M.free_space(rt, m)
  local N = n2h()
  local buf = pin(string.rep("\0", 0x400))
  local ba = N.str_addr(buf) + 0x18
  local path = pin("/\0")
  local pa = N.str_addr(path) + 0x18
  local rc = N.call_deep(N.sdk_base + SDK_OFF.GET_FREE_SPACE, m.accessor, ba, pa, 0, 0)
  if rc ~= 0 then return -1, rc end
  local v = 0
  for i = 7, 0, -1 do v = v * 256 + (buf:byte(i + 1) or 0) end
  return v
end

-- CreateFile(path, size, option)
function M.create_file(rt, m, path, size)
  local N = n2h()
  local buf = pin(path .. "\0")
  local pa = N.str_addr(buf) + 0x18
  return N.call_deep(N.sdk_base + SDK_OFF.CREATE_FILE, m.accessor, pa, size or 0, 0, 0, 0)
end

-- DeleteFile(path)
function M.delete_file(rt, m, path)
  local N = n2h()
  local buf = pin(path .. "\0")
  local pa = N.str_addr(buf) + 0x18
  return N.call_deep(N.sdk_base + SDK_OFF.DELETE_FILE, m.accessor, pa, 0, 0, 0, 0)
end

-- CreateDirectory(path)
function M.create_dir(rt, m, path)
  local N = n2h()
  local buf = pin(path .. "\0")
  local pa = N.str_addr(buf) + 0x18
  return N.call_deep(N.sdk_base + SDK_OFF.CREATE_DIR, m.accessor, pa, 0, 0, 0, 0)
end

-- DeleteDirectory(path)
function M.delete_dir(rt, m, path)
  local N = n2h()
  local buf = pin(path .. "\0")
  local pa = N.str_addr(buf) + 0x18
  return N.call_deep(N.sdk_base + SDK_OFF.DELETE_DIR, m.accessor, pa, 0, 0, 0, 0)
end

-- DeleteDirectoryRecursively(path)
function M.delete_dir_recursive(rt, m, path)
  local N = n2h()
  local buf = pin(path .. "\0")
  local pa = N.str_addr(buf) + 0x18
  return N.call_deep(N.sdk_base + SDK_OFF.DELETE_DIR_REC, m.accessor, pa, 0, 0, 0, 0)
end

-- RenameFile(old, new)
function M.rename_file(rt, m, old_path, new_path)
  local N = n2h()
  local a = pin(old_path .. "\0")
  local b = pin(new_path .. "\0")
  return N.call_deep(N.sdk_base + SDK_OFF.RENAME_FILE, m.accessor,
    N.str_addr(a) + 0x18, N.str_addr(b) + 0x18, 0, 0)
end

-- RenameDirectory(old, new)
function M.rename_dir(rt, m, old_path, new_path)
  local N = n2h()
  local a = pin(old_path .. "\0")
  local b = pin(new_path .. "\0")
  return N.call_deep(N.sdk_base + SDK_OFF.RENAME_DIR, m.accessor,
    N.str_addr(a) + 0x18, N.str_addr(b) + 0x18, 0, 0)
end

-- GetEntryType(u32* out, path)
function M.entry_type(rt, m, path)
  local N = n2h()
  local out = pin(string.rep("\0", 4))
  local p = pin(path .. "\0")
  local rc = N.call_deep(N.sdk_base + SDK_OFF.GET_ENTRY_TYPE, m.accessor,
    N.str_addr(out) + 0x18, N.str_addr(p) + 0x18, 0, 0)
  return rc, (out:byte(1) or 0)
end

-- OpenFile(path, mode) -> file_accessor
function M.open_file(rt, m, path, mode)
  local N = n2h()
  local out = pin(string.rep("\0", 8))
  local p = pin(path .. "\0")
  local rc = N.call_deep(N.sdk_base + SDK_OFF.OPEN_FILE, m.accessor,
    N.str_addr(out) + 0x18, N.str_addr(p) + 0x18, mode or 3, 0)
  if rc ~= 0 then return 0, rc end
  return u64(out, 0)
end

-- FileAccessor::Write(offset, buf, size, option=1 Flush)
function M.file_write(rt, fa, offset, buf, size)
  local N = n2h()
  local opt = pin(string.char(1, 0, 0, 0))
  return N.call_deep(N.sdk_base + SDK_OFF.FILE_WRITE, fa, offset, buf, size,
    N.str_addr(opt) + 0x18)
end

function M.file_get_size(rt, fa)
  local N = n2h()
  local out = pin(string.rep("\0", 8))
  local rc = N.call_deep(N.sdk_base + SDK_OFF.FILE_GET_SIZE, fa,
    N.str_addr(out) + 0x18, 0, 0, 0)
  if rc ~= 0 then return nil, rc end
  return u64(out, 0)
end

function M.file_flush(rt, fa)
  local N = n2h()
  return N.call_deep(N.sdk_base + SDK_OFF.FILE_FLUSH, fa, 0, 0, 0, 0)
end

return M
