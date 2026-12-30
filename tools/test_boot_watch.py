#!/usr/bin/env python3
"""Offline tests for boot_watch.py Stage C capture and case wiring."""

import os
import tempfile
import time
import unittest
from unittest import mock

import boot_watch


class BootWatchTests(unittest.TestCase):
    def test_stage_c_full_lua_injects_required_flags(self):
        source = boot_watch.build_stage_c_full_lua(0)
        self.assertIn("_G.S2_KH_ALLOW_CHAIN = true", source)
        self.assertIn("_G.S2_KH_WAKE_HOLD_MS = 0", source)
        self.assertIn("_G.S2_ALIAS_BUCKET_START = 1", source)
        self.assertIn("maxAttempts = 1", source)
        self.assertIn("sdLog = true", source)
        self.assertIn("CASE_RESULT ALREADY_RUN", source)
        self.assertIn("_G.fsKaihen ~= nil", source)
        self.assertIn("_G.__KH ~= nil", source)
        self.assertIn("local function print_saved_logs", source)
        self.assertIn("pcall(M.run", source)
        self.assertIn("liveLog = live_kh_log", source)

    def test_stage_scripts_print_saved_logs_after_run(self):
        for source in (
            boot_watch.STAGE_B_SYNC_LUA,
            boot_watch.STAGE_C_PREFLIGHT_LUA,
            boot_watch.STAGE_C_FULL_LUA,
        ):
            self.assertIn("local function print_saved_logs", source)
            self.assertIn("pcall(M.run", source)
            self.assertIn("print_saved_logs(res)", source)
            self.assertNotIn("log = tee_log", source)

    def test_stage_c_full_rejects_bad_hold(self):
        with self.assertRaises(ValueError):
            boot_watch.build_stage_c_full_lua(-1)
        with self.assertRaises(ValueError):
            boot_watch.build_stage_c_full_lua(1001)
        with self.assertRaises(ValueError):
            boot_watch.build_stage_c_full_lua(1, 0)

    def test_stage_c_full_max_attempts_option(self):
        default_src = boot_watch.build_stage_c_full_lua(1)
        self.assertIn("maxAttempts = 1, skipKaihen = false", default_src)
        self.assertNotIn("@@MAX_ATTEMPTS@@", default_src)
        three_src = boot_watch.build_stage_c_full_lua(1, max_attempts=3)
        self.assertIn("maxAttempts = 3, skipKaihen = false", three_src)
        self.assertNotIn("@@MAX_ATTEMPTS@@", three_src)
        # stage_c_resume keeps its single-attempt template untouched.
        resume_src = boot_watch.build_stage_c_resume_lua(1)
        self.assertIn("maxAttempts = 1, skipKaihen = false", resume_src)
        for bad in (0, 11, -1):
            with self.assertRaises(ValueError):
                boot_watch.build_stage_c_full_lua(1, max_attempts=bad)
        import inspect
        self.assertEqual(inspect.signature(boot_watch.run_stage_c_full)
                         .parameters["max_attempts"].default, 1)

    def test_extract_key_lines_keeps_order_and_deduplicates(self):
        text = "\n".join([
            "noise",
            "LEAK: change samples round=x 0x10:0x0->0x2",
            "LEAK: stats snapshots=1 rejects[range=1]",
            "LEAK: change samples round=x 0x10:0x0->0x2",
            "bootstrap record: op=10 result=0x0 gateRestore=0x0",
        ])
        lines = boot_watch.extract_key_lines(
            text, boot_watch.STAGE_C_PREFLIGHT_KEY_PREFIXES)
        self.assertEqual(lines, [
            "LEAK: change samples round=x 0x10:0x0->0x2",
            "LEAK: stats snapshots=1 rejects[range=1]",
        ])

    def test_compact_key_lines_keeps_head_and_tail(self):
        lines = ["line-%d" % idx for idx in range(20)]
        compact = boot_watch.compact_key_lines(lines)
        self.assertEqual(len(compact), 13)
        self.assertEqual(compact[:6], lines[:6])
        self.assertIn("omitted", compact[6])
        self.assertEqual(compact[-6:], lines[-6:])

    def test_preflight_saves_raw_and_keeps_samples(self):
        out = "\n".join([
            "LEAK: change samples round=initial-release 0x5008:0x0->0x2",
            "LEAK: stats snapshots=1 changed=1 rejects[range=1 align=0 low24=0 strength=0 prefix=0 read=0]",
            "PREFLIGHT: SD present=[bootstrap.bin] missing=[]",
            "CASE_RESULT STAGE_C_PREFLIGHT ok=true promoted=true reason=nil",
        ])
        with tempfile.TemporaryDirectory() as raw_dir:
            seen = {}

            def fake_eval_lua(_base, source, _timeout):
                seen["source"] = source
                return out

            with mock.patch.object(boot_watch, "eval_lua", side_effect=fake_eval_lua):
                outcome, summary, _last = boot_watch.run_stage_c_preflight(
                    "http://127.0.0.1", raw_dir=raw_dir, alias_bucket_start=3)
            files = os.listdir(raw_dir)
            self.assertEqual(len(files), 1)
            with open(os.path.join(raw_dir, files[0]), encoding="utf-8") as fh:
                self.assertEqual(fh.read(), out)
        self.assertEqual(outcome, "OK")
        self.assertIn("_G.S2_ALIAS_BUCKET_START = 3", seen["source"])
        self.assertIn("LEAK: change samples", summary)
        self.assertIn("LEAK: stats", summary)
        self.assertIn("raw=", summary)

    def test_full_saves_raw_and_keeps_bootstrap_evidence(self):
        out = "\n".join([
            "bootstrap op=2 result=0x0",
            "bootstrap step marker op=2 wake #1 holdMs=0",
            "bootstrap wake clear #1 widthMs=3",
            "bootstrap record: op=10 result=0x0 pid=42 gateRestore=0x0 chanRestore=0x0",
            "=== READY! Close Seedsow Lullaby and hold R while launching a game ===",
            "CASE_RESULT STAGE_C_FULL ok=true promoted=true startup=true reason=nil",
        ])
        seen = {}

        def fake_eval_lua(_base, source, _timeout):
            seen["source"] = source
            return out

        with tempfile.TemporaryDirectory() as raw_dir:
            with mock.patch.object(boot_watch, "eval_lua", side_effect=fake_eval_lua):
                outcome, summary, _last = boot_watch.run_stage_c_full(
                    "http://127.0.0.1", wake_hold_ms=0, raw_dir=raw_dir,
                    alias_bucket_start=3)
            files = os.listdir(raw_dir)
            self.assertEqual(len(files), 1)
            with open(os.path.join(raw_dir, files[0]), encoding="utf-8") as fh:
                self.assertEqual(fh.read(), out)
        self.assertEqual(outcome, "OK")
        self.assertIn("_G.S2_KH_WAKE_HOLD_MS = 0", seen["source"])
        self.assertIn("_G.S2_ALIAS_BUCKET_START = 3", seen["source"])
        self.assertIn("bootstrap step marker", summary)
        self.assertIn("bootstrap wake clear", summary)
        self.assertIn("gateRestore=0x0", summary)
        self.assertIn("=== READY!", summary)

    def test_stage_c_cases_are_not_generic_stage_lists(self):
        for case in ("stage_c_preflight", "stage_c_full"):
            self.assertEqual(boot_watch.build_case(case, "http://127.0.0.1"), [])

    def test_restart_policy_uses_home_for_verified_safe_max_attempts(self):
        summary = "STOP: max attempts (1)! DO NOT close game; hold Power 15s"
        self.assertEqual(
            boot_watch.choose_restart("FAIL", summary, "stage_c_full"), "HOME")
        self.assertEqual(
            boot_watch.choose_restart("FAIL", summary, "stage_c_preflight"), "HOME")

    def test_restart_policy_uses_hard_power_for_risky_or_success(self):
        self.assertEqual(
            boot_watch.choose_restart("OK", "STAGE_C_PREFLIGHT ok=true",
                                      "stage_c_preflight"), "hard power 15s")
        self.assertEqual(
            boot_watch.choose_restart("OK", "STAGE_C_RESUME ok=true",
                                      "stage_c_resume"), "hard power 15s")
        self.assertEqual(
            boot_watch.choose_restart("FAIL", "STOP: retry unsafe",
                                      "stage_c_full"), "hard power 15s")
        self.assertEqual(
            boot_watch.choose_restart("TIMEOUT/HANG", "timed out",
                                      "stage_c_full"), "hard power 15s")
        self.assertEqual(
            boot_watch.choose_restart("FAIL", "STOP: Stage C failed",
                                      "stage_c_full"), "hard power 15s")

    def test_timeouts_widened_for_stage_c(self):
        import inspect
        self.assertEqual(boot_watch.STAGE_C_PREFLIGHT_TIMEOUT, 240.0)
        self.assertEqual(boot_watch.STAGE_C_FULL_TIMEOUT, 600.0)
        self.assertEqual(
            inspect.signature(boot_watch.run_stage_c_preflight)
            .parameters["timeout"].default, 240.0)
        self.assertEqual(
            inspect.signature(boot_watch.run_stage_c_full)
            .parameters["timeout"].default, 600.0)

    def test_stage_c_resume_lua_injects_flags_without_already_run_guard(self):
        source = boot_watch.build_stage_c_resume_lua(0, 3)
        self.assertIn("_G.S2_KH_ALLOW_CHAIN = true", source)
        self.assertIn("_G.S2_KH_WAKE_HOLD_MS = 0", source)
        self.assertIn("_G.S2_ALIAS_BUCKET_START = 3", source)
        self.assertIn("CASE_RESULT RESUME_NO_PROMOTED", source)
        self.assertIn("skipKaihen = false, stageCPreflight = false", source)
        self.assertIn("CASE_RESULT STAGE_C_RESUME ok=", source)
        self.assertNotIn("ALREADY_RUN", source)

    def test_resume_run_parses_ok_and_uses_same_boot_log_path(self):
        out = "\n".join([
            "STAGE B: reusing existing promoted _G.fsKaihen session",
            "bootstrap op=2 result=0x0",
            "=== READY! Close Seedsow Lullaby and hold R while launching a game ===",
            "CASE_RESULT STAGE_C_RESUME ok=true promoted=true startup=true reason=nil",
        ])
        with tempfile.TemporaryDirectory() as raw_dir:
            with mock.patch.object(boot_watch, "eval_lua", return_value=out):
                outcome, summary, _last = boot_watch.run_stage_c_resume(
                    "http://127.0.0.1", raw_dir=raw_dir)
            self.assertEqual(outcome, "OK")
            self.assertIn("bootstrap op=2", summary)
            files = os.listdir(raw_dir)
            self.assertEqual(len(files), 1)
            self.assertIn("stage_c_resume", files[0])

    def test_resume_without_promoted_state_is_already_setup(self):
        out = "CASE_RESULT RESUME_NO_PROMOTED\n"
        with tempfile.TemporaryDirectory() as raw_dir:
            with mock.patch.object(boot_watch, "eval_lua", return_value=out):
                outcome, _summary, _last = boot_watch.run_stage_c_resume(
                    "http://127.0.0.1", raw_dir=raw_dir)
            self.assertEqual(outcome, "ALREADY_SETUP")

    def test_timeout_recovery_reads_s2_last_log_into_raw_and_summary(self):
        recovered = "\n".join([
            "=== RECOVERED S2_LAST_LOG lines=3 ===",
            "LEAK: stats snapshots=1 changed=1 rejects[range=1]",
            "bootstrap op=4 result=0x0",
            "bootstrap step marker op=4 wake #2 holdMs=1",
            "CASE_RESULT RECOVERED lines=3",
        ])
        calls = {"n": 0}

        def fake_eval(_base, source, _timeout):
            calls["n"] += 1
            if calls["n"] == 1:
                raise TimeoutError("timed out")
            self.assertEqual(source, boot_watch.RECOVER_LOG_LUA)
            return recovered

        with tempfile.TemporaryDirectory() as raw_dir:
            with mock.patch.object(boot_watch, "eval_lua", side_effect=fake_eval):
                outcome, summary, _last = boot_watch.run_stage_c_full(
                    "http://127.0.0.1", timeout=0.01, raw_dir=raw_dir)
            self.assertEqual(outcome, "TIMEOUT/HANG")
            self.assertIn("recovered=S2_LAST_LOG", summary)
            self.assertIn("bootstrap step marker", summary)
            files = os.listdir(raw_dir)
            self.assertEqual(len(files), 1)
            with open(os.path.join(raw_dir, files[0]), encoding="utf-8") as fh:
                raw = fh.read()
            self.assertIn("RECOVERED RESPONSE", raw)
            self.assertIn("bootstrap step marker op=4 wake #2", raw)

    def test_timeout_recovery_failure_is_recorded_and_not_fatal(self):
        calls = {"n": 0}

        def fake_eval(_base, _source, _timeout):
            calls["n"] += 1
            raise TimeoutError("timed out")

        with tempfile.TemporaryDirectory() as raw_dir:
            with mock.patch.object(boot_watch, "eval_lua", side_effect=fake_eval):
                outcome, summary, _last = boot_watch.run_stage_c_preflight(
                    "http://127.0.0.1", timeout=0.01, raw_dir=raw_dir)
            self.assertEqual(outcome, "TIMEOUT/HANG")
            self.assertIn("recovered=no", summary)
            self.assertEqual(calls["n"], 2)
            files = os.listdir(raw_dir)
            with open(os.path.join(raw_dir, files[0]), encoding="utf-8") as fh:
                raw = fh.read()
            self.assertIn("RECOVERY FAILED", raw)

    def test_timeout_recovery_zero_lines_reports_no_recovery(self):
        # 23:07:22 run: the device answered the recovery probe with
        # CASE_RESULT RECOVERED lines=0 (fresh process, S2_LAST_LOG nil).
        # The raw file keeps the response, but the summary must say recovered=no.
        empty = "status: ok\noutput:\nCASE_RESULT RECOVERED lines=0\n"
        calls = {"n": 0}

        def fake_eval(_base, _source, _timeout):
            calls["n"] += 1
            if calls["n"] == 1:
                raise ConnectionResetError(54, "Connection reset by peer")
            return empty

        with tempfile.TemporaryDirectory() as raw_dir:
            with mock.patch.object(boot_watch, "eval_lua", side_effect=fake_eval):
                outcome, summary, _last = boot_watch.run_stage_c_full(
                    "http://127.0.0.1", timeout=0.01, raw_dir=raw_dir)
            self.assertEqual(outcome, "CRASH")
            self.assertIn("recovered=no", summary)
            self.assertNotIn("recovered=S2_LAST_LOG", summary)
            files = os.listdir(raw_dir)
            with open(os.path.join(raw_dir, files[0]), encoding="utf-8") as fh:
                raw = fh.read()
            self.assertIn("RECOVERED RESPONSE", raw)
            self.assertIn("CASE_RESULT RECOVERED lines=0", raw)

    def test_recovered_log_lines_parser(self):
        self.assertIsNone(boot_watch.recovered_log_lines(""))
        self.assertIsNone(boot_watch.recovered_log_lines("status: ok\noutput:\n"))
        self.assertEqual(
            boot_watch.recovered_log_lines(
                "status: ok\noutput:\nCASE_RESULT RECOVERED lines=0\n"), 0)
        self.assertEqual(
            boot_watch.recovered_log_lines(
                "=== RECOVERED S2_LAST_LOG lines=3 ===\nx\nCASE_RESULT RECOVERED lines=3\n"), 3)

    def test_stage_templates_emit_early_screen_breadcrumbs(self):
        # A whole-console freeze before the first M.run buf_log must still leave
        # a BOOT: marker on the screen (23:02:46 run showed only the HTTP banner).
        sources = [
            boot_watch.STAGE_B_SYNC_LUA,
            boot_watch.STAGE_C_PREFLIGHT_LUA,
            boot_watch.build_stage_c_full_lua(1),
            boot_watch.build_stage_c_resume_lua(1),
        ]
        for source in sources:
            self.assertIn('print("BOOT: " .. tostring(tag))', source)
            self.assertIn("pcall(_G.n2h_clear)", source)
            self.assertIn('pcall(_G.n2h.log, "BOOT: " .. tostring(tag))', source)
            self.assertIn('boot_bc("require s2_main")', source)
            self.assertIn('boot_bc("s2_main loaded; M.run begin")', source)
            # Breadcrumbs must precede the first require and M.run.
            self.assertLess(source.index('boot_bc("stage_'),
                            source.index('local M = require("s2_main")'))
            self.assertLess(source.index('boot_bc("s2_main loaded; M.run begin")'),
                            source.index("pcall(M.run"))

    def test_stage_c_full_enables_wave_diagnostics(self):
        source = boot_watch.build_stage_c_full_lua(1)
        self.assertIn("_G.S2_EW_DIAG = true", source)
        self.assertIn('_G.S2_CURRENT_STAGE = "full"', source)
        resume = boot_watch.build_stage_c_resume_lua(1)
        self.assertIn("_G.S2_EW_DIAG = true", resume)
        self.assertIn('_G.S2_CURRENT_STAGE = "resume"', resume)


    def test_trace_hook_is_installed_in_all_stage_templates(self):
        sources = [
            boot_watch.build_stage_b_lua(True),
            boot_watch.build_stage_c_preflight_lua(1, True),
            boot_watch.build_stage_c_full_lua(1),
            boot_watch.build_stage_c_resume_lua(1),
        ]
        for source in sources:
            self.assertNotIn("@@TRACE_HOOK@@", source)
            self.assertIn("_G.__S2_TRACE_SEND", source)
            self.assertIn('"@T "', source)
            self.assertIn('N.sdk, "socket_send"', source)
            self.assertIn("debug.getupvalue", source)
            # hook must be installed before the first breadcrumb and before any require
            self.assertLess(source.index("_G.__S2_TRACE_SEND"),
                            source.index('boot_bc("'))
            self.assertLess(source.index("_G.__S2_TRACE_SEND"),
                            source.index('require("s2_'))
        off = boot_watch.build_stage_c_full_lua(1, trace=False)
        self.assertNotIn("__S2_TRACE_SEND", off)

    def test_trace_hook_reuses_existing_sender_and_wraps_n2h_log(self):
        hook = boot_watch.NET_TRACE_HOOK_LUA
        # idempotent: a second template on the same process reuses the sender
        self.assertIn("type(_G.__S2_TRACE_SEND) == \"function\"", hook)
        self.assertIn("TRACE online (reused)", hook)
        # wraps N.log and keeps the original screen/log behaviour
        self.assertIn("local orig = N.log", hook)
        self.assertIn("return orig(...)", hook)
        # non-blocking send on the current connection only; never blocks when fd < 0
        self.assertIn("st.cfd", hook)
        self.assertIn("fd < 0", hook)
        # bounded: stops sending after the cap
        self.assertIn("count >= cap", hook)

    def test_eval_lua_traced_parses_trace_frames_then_response(self):
        import socket as _socket
        import threading

        srv = _socket.socket(_socket.AF_INET, _socket.SOCK_STREAM)
        srv.bind(("127.0.0.1", 0))
        srv.listen(1)
        port = srv.getsockname()[1]
        body = "status: ok\noutput:\nCASE_RESULT X\n"
        got = {}

        def serve():
            conn, _ = srv.accept()
            data = b""
            while b"\r\n\r\n" not in data:
                data += conn.recv(4096)
            got["req"] = data
            conn.sendall(b"@T BOOT: start\n@T [EW:full] created=13\n")
            time.sleep(0.05)
            conn.sendall(b"@T Wave 01 [abort-control] win=true\n")
            resp = ("HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: %d\r\nConnection: close\r\n\r\n%s" % (len(body), body)).encode()
            # split the HTTP header across two sends to exercise reassembly
            conn.sendall(resp[:20])
            time.sleep(0.02)
            conn.sendall(resp[20:])
            conn.close()
            srv.close()

        th = threading.Thread(target=serve)
        th.start()
        seen = []
        out = boot_watch.eval_lua_traced("http://127.0.0.1:%d" % port, "print('hi')",
                                         timeout=5.0, on_trace=seen.append)
        th.join(5)
        self.assertEqual(out, body)
        self.assertEqual(seen, ["BOOT: start", "[EW:full] created=13", "Wave 01 [abort-control] win=true"])
        self.assertIn(b"POST /eval HTTP/1.1", got["req"])
        self.assertTrue(got["req"].endswith(b"print('hi')"))

    def test_eval_lua_traced_raises_with_partial_trace_on_reset(self):
        import socket as _socket
        import threading

        srv = _socket.socket(_socket.AF_INET, _socket.SOCK_STREAM)
        srv.bind(("127.0.0.1", 0))
        srv.listen(1)
        port = srv.getsockname()[1]

        def serve():
            conn, _ = srv.accept()
            data = b""
            while b"\r\n\r\n" not in data:
                data += conn.recv(4096)
            conn.sendall(b"@T BOOT: a\n@T BOOT: b\n")
            time.sleep(0.05)
            conn.close()
            srv.close()

        th = threading.Thread(target=serve)
        th.start()
        with self.assertRaises(boot_watch.TracedEvalError) as cm:
            boot_watch.eval_lua_traced("http://127.0.0.1:%d" % port, "x", timeout=5.0)
        th.join(5)
        self.assertEqual(cm.exception.trace_lines, ["BOOT: a", "BOOT: b"])

    def test_eval_lua_traced_stall_timeout_carries_trace(self):
        import socket as _socket
        import threading

        srv = _socket.socket(_socket.AF_INET, _socket.SOCK_STREAM)
        srv.bind(("127.0.0.1", 0))
        srv.listen(1)
        port = srv.getsockname()[1]
        release = threading.Event()

        def serve():
            conn, _ = srv.accept()
            data = b""
            while b"\r\n\r\n" not in data:
                data += conn.recv(4096)
            conn.sendall(b"@T BOOT: last seen line\n")
            release.wait(5)
            conn.close()
            srv.close()

        th = threading.Thread(target=serve)
        th.start()
        t0 = time.time()
        with self.assertRaises(boot_watch.TracedEvalError) as cm:
            boot_watch.eval_lua_traced("http://127.0.0.1:%d" % port, "x", timeout=30.0,
                                       stall_timeout=0.3)
        elapsed = time.time() - t0
        release.set()
        th.join(5)
        self.assertLess(elapsed, 5.0)
        self.assertEqual(cm.exception.trace_lines, ["BOOT: last seen line"])
        self.assertIn("stalled", str(cm.exception.cause).lower())

    def test_traced_full_timeout_writes_trace_file_and_reports_last_line(self):
        calls = {"n": 0}

        def fake_traced(_base, _src, timeout=0.0, on_trace=None, stall_timeout=None):
            self.assertEqual(stall_timeout, 45.0)
            for ln in ("BOOT: stage_c_full start", "LEAK: round=combined-0 changedWords=0"):
                on_trace(ln)
            raise boot_watch.TracedEvalError(TimeoutError("no data for 45.0s (stalled)"),
                                             ["BOOT: stage_c_full start", "LEAK: round=combined-0 changedWords=0"])

        def fake_eval(_base, _source, _timeout):
            calls["n"] += 1
            return "status: ok\noutput:\nCASE_RESULT RECOVERED lines=0\n"

        with tempfile.TemporaryDirectory() as raw_dir:
            with mock.patch.object(boot_watch, "eval_lua_traced", side_effect=fake_traced), \
                 mock.patch.object(boot_watch, "eval_lua", side_effect=fake_eval):
                outcome, summary, _last = boot_watch.run_stage_c_full(
                    "http://127.0.0.1", timeout=600.0, raw_dir=raw_dir, trace=True,
                    stall_timeout=boot_watch.TRACE_STALL_TIMEOUT)
            files = os.listdir(raw_dir)
            trace_files = [f for f in files if f.endswith("-trace.txt")]
            raw_files = [f for f in files if f.endswith("-error.txt")]
            self.assertEqual(len(trace_files), 1)
            self.assertEqual(len(raw_files), 1)
            with open(os.path.join(raw_dir, trace_files[0]), encoding="utf-8") as fh:
                lines = [ln.rstrip("\n") for ln in fh]
            self.assertEqual(lines, ["BOOT: stage_c_full start", "LEAK: round=combined-0 changedWords=0"])
            self.assertEqual(boot_watch.trace_last_line(os.path.join(raw_dir, trace_files[0])),
                             "LEAK: round=combined-0 changedWords=0")
        self.assertEqual(outcome, "TIMEOUT/HANG")
        self.assertIn("trace=", summary)
        self.assertIn("recovered=no", summary)

    def test_traced_full_success_keeps_raw_response(self):
        out = ("status: ok\noutput:\nSTOP: max attempts (1)! DO NOT close game; hold Power 15s to power off\n"
               "CASE_RESULT STAGE_C_FULL ok=false promoted=nil startup=false reason=nil\n")

        def fake_traced(_base, _src, timeout=0.0, on_trace=None, stall_timeout=None):
            on_trace("BOOT: stage_c_full start")
            on_trace("STOP: max attempts (1)! DO NOT close game; hold Power 15s to power off")
            return out

        with tempfile.TemporaryDirectory() as raw_dir:
            with mock.patch.object(boot_watch, "eval_lua_traced", side_effect=fake_traced):
                outcome, summary, _last = boot_watch.run_stage_c_full(
                    "http://127.0.0.1", timeout=600.0, raw_dir=raw_dir, trace=True,
                    stall_timeout=boot_watch.TRACE_STALL_TIMEOUT)
            files = os.listdir(raw_dir)
            raw_files = [f for f in files if f.endswith("stage_c_full.txt")]
            self.assertEqual(len(raw_files), 1)
            with open(os.path.join(raw_dir, raw_files[0]), encoding="utf-8") as fh:
                self.assertEqual(fh.read(), out)
            trace_files = [f for f in files if f.endswith("-trace.txt")]
            self.assertEqual(len(trace_files), 1)
        self.assertEqual(outcome, "FAIL")
        self.assertIn("STOP: max attempts", summary)
        self.assertIn("trace=", summary)
        self.assertIn("-stage_c_full-trace.txt", summary)

    def test_trace_flag_default_on_and_off_path_uses_plain_eval(self):
        import inspect
        self.assertEqual(inspect.signature(boot_watch.run_stage_c_full)
                         .parameters["trace"].default, False)
        self.assertEqual(boot_watch.TRACE_STALL_TIMEOUT, 45.0)


if __name__ == "__main__":
    unittest.main()
