-- Unit test for the SD diagnostic log cap/rotation decision (v1.3.2).
-- The SD write itself runs through fsp IPC on the console; here we cover the
-- pure helpers that decide when `/kaihen/nora2_run.log` rotates to `.1`.

package.path = "./?.lua;" .. (package.path or "")

local MAIN = require("s2_main")
local should = assert(MAIN.log_should_rotate, "s2_main.log_should_rotate export missing")
local max_bytes = assert(MAIN.log_max_bytes, "s2_main.log_max_bytes export missing")

local checks = 0
local function check(cond, msg)
    checks = checks + 1
    if not cond then error("FAIL: " .. tostring(msg), 2) end
end

-- 1. Default cap is 512 KiB; overrides work; <= 0 or false disables rotation.
_G.S2_LOG_MAX_BYTES = nil
check(MAIN.LOG_MAX_BYTES_DEFAULT == 524288, "default cap constant")
check(max_bytes() == 524288, "default cap")
_G.S2_LOG_MAX_BYTES = 4096
check(max_bytes() == 4096, "numeric override")
_G.S2_LOG_MAX_BYTES = "8192"
check(max_bytes() == 8192, "string override")
_G.S2_LOG_MAX_BYTES = 0
check(max_bytes() == 0, "zero disables")
_G.S2_LOG_MAX_BYTES = -1
check(max_bytes() == -1, "negative disables")
_G.S2_LOG_MAX_BYTES = false
check(max_bytes() == 0, "false disables")
_G.S2_LOG_MAX_BYTES = "bogus"
check(max_bytes() == 524288, "invalid override falls back to default")
_G.S2_LOG_MAX_BYTES = nil

-- 2. Rotate only when the existing file is non-empty and the append crosses the cap.
check(should(0, 30000, 524288) == false, "empty file never rotates")
check(should(0, 600000, 524288) == false, "single run larger than cap is written to an empty file")
check(should(500000, 30000, 524288) == true, "append crossing cap rotates")
check(should(494288, 30000, 524288) == false, "append landing exactly on cap does not rotate")
check(should(494289, 30000, 524288) == true, "one byte past cap rotates")
check(should(524288, 1, 524288) == true, "non-empty file at cap rotates on next append")
check(should(20000, 40000, 4096) == true, "small test cap rotates")
check(should(100, 50, 0) == false, "cap 0 disables rotation")
check(should(100, 50, -5) == false, "negative cap disables rotation")
check(should("100", "50", "120") == true, "string arguments are converted")
check(should(nil, nil, nil) == false, "nil arguments never rotate")

-- 3. The delivered cap keeps ~15-40 runs per file (observed run size 12.3-37.5 KB):
--    a 37.5 KB run still fits inside the 512 KiB default cap.
check(should(524288 - 37521, 37521, MAIN.LOG_MAX_BYTES_DEFAULT) == false,
    "largest observed run fits up to the cap")

print(string.format("LOG_ROTATION_TEST_PASS (%d checks)", checks))
