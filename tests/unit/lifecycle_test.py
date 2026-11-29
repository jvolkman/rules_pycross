import json
import os
import sys
import unittest
import venv
from pathlib import Path
from tempfile import TemporaryDirectory
from types import SimpleNamespace
from unittest.mock import patch

from pycross.private.build.tools.utils.lifecycle import BackendStrategy
from pycross.private.build.tools.utils.lifecycle import _apply_pre_build_patches
from pycross.private.build.tools.utils.lifecycle import run_standard_build_lifecycle
from pycross.private.build.tools.utils.lifecycle import setup_pkg_config
from pycross.private.build.tools.utils.pep517_runner import run_pep517_build
from pycross.private.build.tools.utils.venv_utils import venv_python_path


class LifecycleTest(unittest.TestCase):
    def setUp(self):
        self.temp_dir = TemporaryDirectory()
        self.temp_path = Path(self.temp_dir.name)

        # Create minimal config JSON
        self.config_path = self.temp_path / "config.json"
        with open(self.config_path, "w") as f:
            json.dump(
                {
                    "sdist": "dummy_sdist.tar.gz",
                    "exec_python": "python3",
                    "target_python": "python3",
                    "wheel_dir": "out_wheel_dir",
                    "layers": [],
                },
                f,
            )

        os.environ["PYCROSS_BUILD_ROOT"] = str(self.temp_path / "build_root")
        os.environ["PYCROSS_SDIST_DIR"] = str(self.temp_path / "sdist_dir")

    def tearDown(self):
        self.temp_dir.cleanup()
        os.environ.pop("PYCROSS_BUILD_ROOT", None)
        os.environ.pop("PYCROSS_SDIST_DIR", None)

    @patch("pycross.private.build.tools.utils.lifecycle.extract_sdist")
    @patch("pycross.private.build.tools.utils.lifecycle.os.chdir")
    @patch("pycross.private.build.tools.utils.lifecycle.setup_path_tools")
    @patch("pycross.private.build.tools.utils.lifecycle.apply_sysconfig_overrides")
    @patch("pycross.private.build.tools.utils.lifecycle.run_pep517_build")
    @patch("pycross.private.build.tools.utils.lifecycle.load_target_sysconfig")
    def test_lifecycle_ordering(
        self, mock_load_sysconfig, mock_pep517, mock_apply_sys, mock_setup_path, mock_chdir, mock_extract
    ):
        call_order = []

        def setup_venv(ctx):
            call_order.append("setup_venv")

        def pre_build(ctx):
            call_order.append("pre_build")

        def prepare_env(ctx):
            call_order.append("prepare_env")

        strategy = BackendStrategy(setup_venv=setup_venv, pre_build=pre_build, prepare_env=prepare_env)

        run_standard_build_lifecycle(str(self.config_path), strategy)

        self.assertEqual(call_order, ["setup_venv", "pre_build", "prepare_env"])

    @patch("pycross.private.build.tools.utils.lifecycle.extract_sdist")
    @patch("pycross.private.build.tools.utils.lifecycle.os.chdir")
    @patch("pycross.private.build.tools.utils.lifecycle.setup_path_tools")
    @patch("pycross.private.build.tools.utils.lifecycle.apply_sysconfig_overrides")
    @patch("pycross.private.build.tools.utils.lifecycle.run_pep517_build")
    @patch("pycross.private.build.tools.utils.lifecycle.load_target_sysconfig", return_value={})
    def test_export_cc_env_false_visible_to_pre_build_hooks_and_stripped_before_build(
        self,
        _mock_load_sysconfig,
        mock_pep517,
        _mock_apply_sys,
        _mock_setup_path,
        _mock_chdir,
        _mock_extract,
    ):
        cc_layer_path = self.temp_path / "cc_layer.json"
        cc_layer_path.write_text(
            json.dumps(
                {
                    "CC": "/usr/bin/cc",
                    "CXX": "/usr/bin/c++",
                    "CFLAGS": ["-O2"],
                    "CXXFLAGS": ["-O2"],
                    "LDFLAGS": [],
                    "LDSHAREDFLAGS": ["-shared"],
                    "AR": "/usr/bin/ar",
                    "ARFLAGS": ["rcs"],
                }
            )
        )
        cfg = json.loads(self.config_path.read_text())
        cfg["layers"] = [str(cc_layer_path)]
        self.config_path.write_text(json.dumps(cfg))

        seen_in_hook = {}
        seen_in_prepare_env = {}
        seen_in_build = {}

        def fake_hooks(ctx):
            seen_in_hook.update(ctx.build_env)

        def prepare_env(ctx):
            seen_in_prepare_env.update(ctx.build_env)

        def fake_build(ctx):
            seen_in_build.update(ctx.build_env)
            return "out.whl"

        mock_pep517.side_effect = fake_build
        strategy = BackendStrategy(
            setup_venv=lambda ctx: None,
            prepare_env=prepare_env,
            export_cc_env=False,
        )
        with patch(
            "pycross.private.build.tools.utils.lifecycle.run_pre_build_hooks_from_config",
            side_effect=fake_hooks,
        ):
            run_standard_build_lifecycle(str(self.config_path), strategy)

        for key in ("CC", "CXX", "CFLAGS", "CXXFLAGS", "LDFLAGS", "AR", "ARFLAGS"):
            self.assertIn(key, seen_in_hook)
            self.assertNotIn(key, seen_in_prepare_env)
            self.assertNotIn(key, seen_in_build)

    @patch("pycross.private.build.tools.utils.lifecycle.os.chdir")
    @patch("pycross.private.build.tools.utils.lifecycle.setup_path_tools")
    @patch("pycross.private.build.tools.utils.lifecycle.apply_sysconfig_overrides")
    @patch("pycross.private.build.tools.utils.lifecycle.run_pep517_build", return_value="out.whl")
    @patch("pycross.private.build.tools.utils.lifecycle.load_target_sysconfig", return_value={})
    def test_lifecycle_creates_isolated_home_after_extract_wipes_temp_dir(
        self,
        _mock_load_sysconfig,
        _mock_pep517,
        _mock_apply_sys,
        _mock_setup_path,
        _mock_chdir,
    ):
        import shutil

        build_root = (self.temp_path / "build_root").resolve()
        seen_dirs = {}

        def fake_extract(ctx):
            if ctx.temp_dir.exists():
                shutil.rmtree(ctx.temp_dir)

        def check_venv(ctx):
            seen_dirs["home"] = Path(ctx.build_env["HOME"])
            seen_dirs["cache"] = Path(ctx.build_env["XDG_CACHE_HOME"])
            seen_dirs["home_exists"] = seen_dirs["home"].is_dir()
            seen_dirs["cache_exists"] = seen_dirs["cache"].is_dir()

        with (
            patch.dict(os.environ, {"PYCROSS_BUILD_ROOT": str(build_root)}),
            patch("pycross.private.build.tools.utils.lifecycle.extract_sdist", side_effect=fake_extract),
        ):
            run_standard_build_lifecycle(str(self.config_path), BackendStrategy(setup_venv=check_venv))

        self.assertEqual(seen_dirs["home"], build_root / "home")
        self.assertEqual(seen_dirs["cache"], build_root / "home" / ".cache")
        self.assertTrue(seen_dirs["home_exists"])
        self.assertTrue(seen_dirs["cache_exists"])


class PreBuildPatchesTest(unittest.TestCase):
    def setUp(self):
        self.temp_dir = TemporaryDirectory()
        self.prefix = Path(self.temp_dir.name)
        self.sdist_dir = self.prefix / "sdist" / "pkg-1.0"
        (self.sdist_dir / "pkg").mkdir(parents=True)
        (self.sdist_dir / "pkg/__init__.py").write_bytes(b"A = 1\n")
        (self.prefix / "patches").mkdir()

    def tearDown(self):
        self.temp_dir.cleanup()

    def _ctx(self, patches):
        return SimpleNamespace(
            prefix=self.prefix, sdist_dir=self.sdist_dir, bazel_config={"pre_build_patches": patches}
        )

    def test_git_style_patch_applies_relative_to_prefix(self):
        (self.prefix / "patches/fix.patch").write_bytes(
            b"--- a/pkg/__init__.py\t2026-06-04 13:22:25 +0000\n"
            b"+++ b/pkg/__init__.py\t2026-06-04 13:23:03 +0000\n"
            b"@@ -1 +1,2 @@\n A = 1\n+PATCHED = True\n"
        )
        _apply_pre_build_patches(self._ctx(["patches/fix.patch"]))
        self.assertEqual((self.sdist_dir / "pkg/__init__.py").read_bytes(), b"A = 1\nPATCHED = True\n")

    def test_unapplicable_patch_exits(self):
        (self.prefix / "patches/bad.patch").write_bytes(
            b"--- a/pkg/missing.py\n+++ b/pkg/missing.py\n@@ -1 +1 @@\n-x\n+y\n"
        )
        with self.assertRaises(SystemExit) as ctx:
            _apply_pre_build_patches(self._ctx(["patches/bad.patch"]))
        self.assertIn("failed to apply patch file", str(ctx.exception))
        self.assertIn("targets non-existent file 'pkg/missing.py'", str(ctx.exception))


class SetupPkgConfigTest(unittest.TestCase):
    def setUp(self):
        self.temp_dir = TemporaryDirectory()
        self.prefix = Path(self.temp_dir.name)
        self.temp_build = self.prefix / "tmp"
        self.temp_build.mkdir()
        self.sdist_dir = self.prefix / "sdist"
        self.sdist_dir.mkdir()

    def tearDown(self):
        self.temp_dir.cleanup()

    def test_materializes_in_temp_dir_and_prepends_pkg_config_path(self):
        pc_src = self.prefix / "foo.pc"
        pc_src.write_text("prefix=$$EXT_BUILD_ROOT$$/libs/foo\nName: foo\n")
        pc_src.chmod(0o444)

        ctx = SimpleNamespace(
            prefix=self.prefix,
            temp_dir=self.temp_build,
            sdist_dir=self.sdist_dir,
            pkg_config_files=[pc_src],
            build_env={"PKG_CONFIG_PATH": "/existing/pc"},
        )

        pc_dir = setup_pkg_config(ctx)
        self.assertEqual(pc_dir, self.temp_build / "pkgconfig")
        self.assertFalse((self.sdist_dir / "pkgconfig").exists())

        dest = pc_dir / "foo.pc"
        self.assertTrue(dest.exists())
        self.assertEqual(dest.read_text(), f"prefix={self.prefix}/libs/foo\nName: foo\n")
        self.assertEqual(
            ctx.build_env["PKG_CONFIG_PATH"],
            f"{pc_dir.resolve().as_posix()}{os.pathsep}/existing/pc",
        )

        # Calling a second time (e.g. from meson_utils after pre-build hooks)
        # preserves hook edits to .pc files and PKG_CONFIG_PATH.
        dest.write_text("prefix=/hook/override\n")
        ctx.build_env.pop("PKG_CONFIG_PATH")
        setup_pkg_config(ctx)
        self.assertEqual(dest.read_text(), "prefix=/hook/override\n")
        self.assertNotIn("PKG_CONFIG_PATH", ctx.build_env)


class Pep517RunnerTest(unittest.TestCase):
    def setUp(self):
        self.temp_dir = TemporaryDirectory()
        self.root = Path(self.temp_dir.name)
        self.sdist_dir = self.root / "sdist"
        self.sdist_dir.mkdir()
        (self.sdist_dir / "pyproject.toml").write_text(
            '[build-system]\nrequires = []\nbuild-backend = "fake_backend"\nbackend-path = ["."]\n'
        )
        (self.sdist_dir / "fake_backend.py").write_text(
            "import sys\n"
            "def build_wheel(wheel_directory, config_settings=None, metadata_directory=None):\n"
            '    print("COMPILER_ERROR_SENTINEL: missing foo.h", flush=True)\n'
            "    sys.exit(42)\n"
        )
        self.env_dir = self.root / "env"
        if os.name == "nt":
            venv.EnvBuilder().create(self.env_dir)
        else:
            python_exe = venv_python_path(self.env_dir)
            python_exe.parent.mkdir(parents=True)
            python_exe.symlink_to(sys.executable)
        self.temp_build = self.root / "tmp"
        self.temp_build.mkdir()
        self.wheel_dir = self.root / "wheel"
        self.tools_dir = self.root / "tools"
        self.tools_dir.mkdir()

    def tearDown(self):
        self.temp_dir.cleanup()

    def _ctx(self):
        return SimpleNamespace(
            prefix=self.root,
            temp_dir=self.temp_build,
            sdist_path=self.root / "pkg-1.0.tar.gz",
            sdist_dir=self.sdist_dir,
            env_dir=self.env_dir,
            wheel_dir=self.wheel_dir,
            tools_dir=self.tools_dir,
            exec_python=Path(sys.executable),
            target_python=Path(sys.executable),
            sysconfig_vars={},
            config_settings={},
            build_env={"PATH": os.environ.get("PATH", ""), "PYTHONPATH": str(self.sdist_dir)},
            bazel_config={},
        )

    def test_build_failed_log_preserves_subprocess_output_and_metadata(self):
        import io

        for debug_val in ("0", "1"):
            with self.subTest(debug=debug_val):
                log_file = self.temp_build / "build_failed.log"
                log_file.unlink(missing_ok=True)
                stderr_buf = io.StringIO()
                ctx = self._ctx()
                with (
                    patch.dict(os.environ, {"RULES_PYCROSS_DEBUG": debug_val}),
                    patch("sys.stderr", stderr_buf),
                ):
                    with self.assertRaises(Exception):
                        run_pep517_build(ctx)

                self.assertEqual(ctx.build_env["PATH"].split(os.pathsep)[1], str(venv_python_path(self.env_dir).parent))
                self.assertTrue(log_file.exists())
                log_text = log_file.read_text()
                self.assertIn("exit code 42", log_text)
                self.assertIn("Command:", log_text)
                self.assertIn("Working directory:", log_text)
                self.assertIn("COMPILER_ERROR_SENTINEL: missing foo.h", log_text)
                self.assertNotIn("Traceback (most recent call last):\n  File", log_text)
                # Ensure output is printed once to stderr (streamed in debug mode, dumped on error otherwise).
                self.assertEqual(stderr_buf.getvalue().count("COMPILER_ERROR_SENTINEL: missing foo.h"), 1)

    def test_build_failed_log_captures_non_subprocess_exception(self):
        (self.sdist_dir / "pyproject.toml").write_text("[invalid toml\n")
        log_file = self.temp_build / "build_failed.log"
        with self.assertRaises(Exception):
            run_pep517_build(self._ctx())
        self.assertTrue(log_file.exists())
        self.assertIn("Traceback (most recent call last):", log_file.read_text())

    def test_unavailable_build_backend_emits_concise_error(self):
        import io

        (self.sdist_dir / "pyproject.toml").write_text(
            '[build-system]\nrequires = []\nbuild-backend = "nonexistent_pycross_backend"\n'
        )
        log_file = self.temp_build / "build_failed.log"
        stderr_buf = io.StringIO()
        with patch("sys.stderr", stderr_buf):
            with self.assertRaises(SystemExit) as cm:
                run_pep517_build(self._ctx())
        self.assertEqual(cm.exception.code, 1)
        stderr_text = stderr_buf.getvalue()
        self.assertIn("ERROR: PEP 517 build backend for 'pkg-1.0.tar.gz' is unavailable", stderr_text)
        self.assertIn("build_tools_repo", stderr_text)
        self.assertNotIn("Traceback (most recent call last):", stderr_text)
        self.assertTrue(log_file.exists())
        self.assertIn("Traceback (most recent call last):", log_file.read_text())


if __name__ == "__main__":
    unittest.main()
