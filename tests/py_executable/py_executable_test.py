"""End-to-end execution tests for pycross_py_binary and pycross_py_test."""

import importlib.metadata
import json
import os
import shutil
import site
import subprocess
import sys
import tarfile
import tempfile
import unittest
from pathlib import Path

from tests.py_executable.mid_lib import load_values


class PycrossPyExecutableTest(unittest.TestCase):
    def test_merged_namespace_and_metadata(self) -> None:
        vals = load_values()
        self.assertIs(vals["real_init"], True)
        self.assertEqual(vals["alpha"], "alpha")
        self.assertEqual(vals["beta"], "beta")
        self.assertEqual(vals["only_alpha"], "only_alpha")
        self.assertEqual(importlib.metadata.version("ns-alpha"), "1.0.0")
        self.assertEqual(importlib.metadata.version("ns-beta"), "2.0.0")

    def test_strict_unified_venv_sys_path(self) -> None:
        """Every site-packages on sys.path must belong to this venv or base_prefix."""
        self.assertNotEqual(sys.prefix, sys.base_prefix)
        allowed = {os.path.realpath(p) for p in site.getsitepackages()}
        base_real = os.path.realpath(sys.base_prefix)
        unexpected = [
            p
            for p in sys.path
            if (p.endswith("/site-packages") or p.endswith("\\site-packages"))
            and os.path.realpath(p) not in allowed
            and not os.path.realpath(p).startswith(base_real + os.sep)
        ]
        self.assertEqual(
            unexpected,
            [],
            f"Unexpected site-packages on sys.path (allowed={allowed}): {sys.path}",
        )

    def test_interpreter_args_env_and_cli_args(self) -> None:
        if os.environ.get("EXPECT_OPTIMIZED") == "1":
            self.assertFalse(__debug__)
        if os.environ.get("EXPECT_ARG"):
            self.assertIn(os.environ["EXPECT_ARG"], sys.argv)

    def test_bin_calls_bin_data_isolation_and_baked_fast_path(self) -> None:
        pycross_bin = os.environ.get("HELPER_PYCROSS_BIN")
        if pycross_bin:
            # 1. Run twice under PYCROSS_VENV_MOUNT=never to exercise cold disk
            #    materialization and warm _materialized/<mat_key> hit, plus
            #    RULES_PYTHON_ADDITIONAL_INTERPRETER_ARGS forwarding.
            env = dict(os.environ)
            env["PYCROSS_VENV_MOUNT"] = "never"
            env["RULES_PYTHON_ADDITIONAL_INTERPRETER_ARGS"] = "-O"
            for run_idx in range(2):
                out = subprocess.check_output(
                    [pycross_bin, f"--run={run_idx}"],
                    env=env,
                    text=True,
                )
                payload = json.loads(out)
                self.assertTrue(payload["in_venv"])
                self.assertFalse(payload["debug"])
                self.assertEqual(payload["values"]["real_init"], True)
                self.assertEqual(payload["values"]["alpha"], "alpha")
                self.assertEqual(payload["values"]["beta"], "beta")
                self.assertEqual(payload["args"], [f"--run={run_idx}"])
                self.assertEqual(payload["unexpected_site_packages"], [])

        # 2. Invoke stock py_binary helper from BOTH direct data and transitive
        #    py_library.data to confirm zero pollution.
        for env_key in ("HELPER_STOCK_BIN", "TRANSITIVE_STOCK_BIN"):
            stock_bin = os.environ.get(env_key)
            if stock_bin:
                out = subprocess.check_output([stock_bin], text=True)
                payload = json.loads(out)
                self.assertEqual(payload["only_alpha"], "only_alpha")

        # 3. Verify baked .venv_plan_<hash> fast path: extract venv_symlinks_tar
        #    over a copied runfiles tree and run with PYCROSS_VENV_PLAN_DEBUG=1.
        tar_path = os.environ.get("HELPER_VENV_TAR")
        if pycross_bin and tar_path and os.name != "nt":
            rf_root = Path(os.environ["RUNFILES_DIR"])
            with tempfile.TemporaryDirectory() as td:
                baked_rf = Path(td) / "baked.runfiles"
                shutil.copytree(rf_root, baked_rf, symlinks=True)
                with tarfile.open(tar_path, "r") as tf:
                    tf.extractall(baked_rf, filter="fully_trusted")
                baked_env = dict(os.environ)
                baked_env["RUNFILES_DIR"] = str(baked_rf)
                baked_env["PYCROSS_VENV_PLAN_DEBUG"] = "1"
                baked_bin = baked_rf / "_main" / pycross_bin
                proc = subprocess.run(
                    [str(baked_bin), "--baked"],
                    env=baked_env,
                    capture_output=True,
                    text=True,
                    check=True,
                )
                self.assertIn("venv_launcher: baked", proc.stderr)
                payload = json.loads(proc.stdout)
                self.assertEqual(payload["values"]["alpha"], "alpha")
                self.assertEqual(payload["values"]["beta"], "beta")
                self.assertEqual(payload["unexpected_site_packages"], [])

    def test_venv_symlinks_tar_output_group(self) -> None:
        tar_path = os.environ.get("HELPER_VENV_TAR")
        if not tar_path:
            return
        with tarfile.open(tar_path, "r") as tf:
            names = tf.getnames()
            members = {m.name: m for m in tf.getmembers()}
        self.assertTrue(any(".venv_plan_" in n for n in names), f"Missing plan stamp in {names}")
        alpha_links = [m for n, m in members.items() if n.endswith("/shared_ns/alpha")]
        beta_links = [m for n, m in members.items() if n.endswith("/shared_ns/beta")]
        self.assertEqual(len(alpha_links), 1)
        self.assertEqual(len(beta_links), 1)
        self.assertTrue(alpha_links[0].issym())
        self.assertTrue(beta_links[0].issym())
        self.assertFalse(alpha_links[0].linkname.startswith("/"))


if __name__ == "__main__":
    unittest_argv = [sys.argv[0]] + [a for a in sys.argv[1:] if a != "--custom-cli-arg"]
    unittest.main(argv=unittest_argv)
