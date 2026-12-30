#!/usr/bin/env python3
"""Tests for upload_resume.py --check / prepare_wire_bytes.

These run locally, no console required.
"""
import importlib.util
import io
from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock


def load_module():
    module_path = Path(__file__).resolve().with_name("upload_resume.py")
    spec = importlib.util.spec_from_file_location(
        "upload_resume", module_path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


class WireBytesTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.m = load_module()
        cls._tmpdir = tempfile.TemporaryDirectory()
        cls._orig_state = cls.m.STATE
        cls.m.STATE = str(Path(cls._tmpdir.name) / "upload_state.json")

    @classmethod
    def tearDownClass(cls):
        cls.m.STATE = cls._orig_state
        cls._tmpdir.cleanup()

    def test_short_file_unmodified(self):
        raw = "local a = 1\n"
        out = self.m.prepare_wire_bytes(raw)
        self.assertEqual(out, b"local a = 1\n")

    def test_crlf_normalized(self):
        raw = "local a = 1\r\nlocal b = 2\r\n"
        out = self.m.prepare_wire_bytes(raw)
        self.assertEqual(out, b"local a = 1\nlocal b = 2\n")

    def test_long_comment_strip_fits(self):
        # 40KB comment line must be stripped so the result fits.
        comment = "--" + "x" * 60000 + "\n"
        body = "local a = 1\n"
        out = self.m.prepare_wire_bytes(comment + body)
        # Comment line removed -> a blank leading line remains (matches
        # upstream prepareWireBytes join behavior), then the body.
        self.assertEqual(out, b"\nlocal a = 1\n")

    def test_long_comment_and_code_fits_via_strip(self):
        # A block of heavily-indented real code over the cap is reduced by lstrip.
        raw = ("--" + "c" * 30000 + "\n") + ("        " + "y" * 100 + "\n") * 2
        out = self.m.prepare_wire_bytes(raw)
        self.assertTrue(len(out) <= self.m.WIRE_CAP)
        self.assertIn(b"y" * 100, out)

    def test_too_big_raises(self):
        raw = "local a = " + "x" * 90000 + "\n"
        with self.assertRaises(ValueError):
            self.m.prepare_wire_bytes(raw)


class CheckFilesTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.m = load_module()
        cls._tmpdir = tempfile.TemporaryDirectory()
        cls._orig_state = cls.m.STATE
        cls.m.STATE = str(Path(cls._tmpdir.name) / "upload_state.json")

    @classmethod
    def tearDownClass(cls):
        cls.m.STATE = cls._orig_state
        cls._tmpdir.cleanup()

    def test_all_default_files_ok(self):
        # Chunked uploader: --check only hard-fails on a missing file. All the
        # default files exist locally, so it must return 0 even though some
        # exceed the upstream single-shot caps.
        rc = self.m.check_files(self.m.DEFAULT_FILES)
        self.assertEqual(rc, 0)

    def test_missing_file_returns_1(self):
        rc = self.m.check_files(["does_not_exist.lua"])
        self.assertEqual(rc, 1)


class CompileGateTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.m = load_module()
        cls._tmpdir = tempfile.TemporaryDirectory()
        cls._orig_state = cls.m.STATE
        cls.m.STATE = str(Path(cls._tmpdir.name) / "upload_state.json")

    @classmethod
    def tearDownClass(cls):
        cls.m.STATE = cls._orig_state
        cls._tmpdir.cleanup()

    def test_gate_lua_has_compile_and_fallback(self):
        src = self.m.build_compile_gate_lua("tmp_a.lua", "a.lua")
        self.assertIn("loadstring", src)
        self.assertIn("save:/tmp_a.lua", src)
        self.assertIn("save:/a.lua", src)
        self.assertIn("os.rename", src)
        self.assertIn("INSTALL_VERIFY_OK", src)

    def test_upload_file_compile_gate_success(self):
        blob = b"local x=1\nlocal y=2\n"
        digest = self.m.sha256(blob)
        state = {"files": {}}
        evals = []

        def fake_eval(base, src):
            evals.append(src)
            if "INSTALL_VERIFY_OK" in src:
                return True, b"status: ok\nSYNTAX_OK\nINSTALLED_RENAME\nINSTALL_VERIFY_OK\n"
            return True, b"status: ok\nappended\n"

        with mock.patch.object(self.m, "put_save", return_value=(True, b"ok")) as put, \
                mock.patch.object(self.m, "eval_lua", side_effect=fake_eval), \
                mock.patch.object(self.m, "remote_delete", return_value=(True, b"ok")) as delete:
            rc, status = self.m.upload_file(
                "http://switch", state, "unused", "a.lua", "a.lua",
                blob, digest, 8, 1, True)

        self.assertEqual((rc, status), (0, "ok"))
        self.assertEqual(put.call_args.args[1], "tmp_a.lua")
        self.assertTrue(any("loadstring" in s for s in evals))
        delete.assert_called_once()
        self.assertTrue(state["files"]["a.lua"]["done"])

    def test_force_reuploads_even_when_state_says_done(self):
        blob = b"local x=1\n"
        digest = self.m.sha256(blob)
        state = {"files": {
            "a.lua": {
                "sha256": digest,
                "offset": len(blob),
                "done": True,
                "upload_target": "a.lua",
            }
        }}

        def fake_eval(_base, src):
            if "INSTALL_VERIFY_OK" in src:
                return True, b"status: ok\nSYNTAX_OK\nINSTALLED_RENAME\nINSTALL_VERIFY_OK\n"
            return True, b"status: ok\nappended\n"

        with mock.patch.object(self.m, "put_save", return_value=(True, b"ok")) as put, \
                mock.patch.object(self.m, "eval_lua", side_effect=fake_eval), \
                mock.patch.object(self.m, "remote_delete", return_value=(True, b"ok")):
            rc, status = self.m.upload_file(
                "http://switch", state, "unused", "a.lua", "a.lua",
                blob, digest, 8, 1, True, force=True)

        self.assertEqual((rc, status), (0, "ok"))
        put.assert_called_once()
        self.assertEqual(put.call_args.args[1], "tmp_a.lua")

    def test_upload_file_compile_failure_preserves_live(self):
        blob = b"local broken = \n"
        digest = self.m.sha256(blob)
        state = {"files": {}}

        with mock.patch.object(self.m, "put_save", return_value=(True, b"ok")), \
                mock.patch.object(
                    self.m, "eval_lua",
                    return_value=(True, b"status: ok\nSYNTAX_ERR unexpected eof\n")) as eval_mock, \
                mock.patch.object(self.m, "remote_delete", return_value=(True, b"ok")):
            rc, status = self.m.upload_file(
                "http://switch", state, "unused", "broken.lua", "broken.lua",
                blob, digest, 8, 1, True)

        self.assertEqual((rc, status), (5, "compile-failed"))
        self.assertNotIn("broken.lua", state["files"])
        self.assertGreaterEqual(eval_mock.call_count, 2)


class CommitSaveTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.m = load_module()

    def test_commit_lua_uses_core_commit_offset_and_nul_terminated_name(self):
        src = self.m.build_commit_save_lua()
        self.assertIn("fs_commit_save_data", src)
        self.assertIn('"save\\0"', src)
        self.assertIn("N.str_addr(name) + 0x18", src)
        self.assertIn("COMMIT rc=0x%x", src)
        with self.assertRaises(ValueError):
            self.m.build_commit_save_lua("bad name; x")

    def test_commit_save_data_success_requires_rc_zero(self):
        calls = []

        def fake_eval(_base, src, _timeout):
            calls.append(src)
            return True, b"status: ok\noutput:\nCOMMIT rc=0x0\n"

        with mock.patch.object(self.m, "eval_lua", side_effect=fake_eval):
            ok, body = self.m.commit_save_data("http://switch")
        self.assertTrue(ok)
        self.assertIn(b"COMMIT rc=0x0", body)
        self.assertEqual(len(calls), 1)

    def test_commit_save_data_failure_is_reported(self):
        with mock.patch.object(self.m, "eval_lua",
                               return_value=(True, b"status: ok\noutput:\nCOMMIT rc=0xe401\n")):
            ok, _body = self.m.commit_save_data("http://switch")
        self.assertFalse(ok)
        with mock.patch.object(self.m, "eval_lua",
                               side_effect=OSError("connection reset")):
            ok, body = self.m.commit_save_data("http://switch")
        self.assertFalse(ok)
        self.assertIn(b"connection reset", body)


if __name__ == "__main__":
    unittest.main(verbosity=2)
