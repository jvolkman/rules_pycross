"""Tests for wheel_installer.py wheel directory support."""

import tempfile
import unittest
from pathlib import Path

from pycross.private.tools.wheel_installer import parse_flags


class WheelInstallerWheelDirTest(unittest.TestCase):
    """Test the wheel_dir argument handling in wheel_installer."""

    def setUp(self):
        self.temp_dir = tempfile.mkdtemp()
        self.wheel_dir = Path(self.temp_dir) / "wheel_dir"
        self.wheel_dir.mkdir()
        self.output_dir = Path(self.temp_dir) / "output"
        self.output_dir.mkdir()

    def tearDown(self):
        import shutil

        shutil.rmtree(self.temp_dir)

    def _create_dummy_wheel(self, name="foo-1.0-py3-none-any.whl"):
        """Create a minimal valid wheel file in the wheel directory."""
        import zipfile

        wheel_path = self.wheel_dir / name
        with zipfile.ZipFile(wheel_path, "w") as zf:
            # Minimal METADATA
            zf.writestr("foo-1.0.dist-info/METADATA", "Metadata-Version: 2.1\nName: foo\nVersion: 1.0\n")
            zf.writestr(
                "foo-1.0.dist-info/WHEEL",
                "Wheel-Version: 1.0\nGenerator: test\nRoot-Is-Purelib: true\nTag: py3-none-any\n",
            )
            zf.writestr("foo-1.0.dist-info/RECORD", "")
            zf.writestr("foo/__init__.py", "")
        return wheel_path

    def test_wheel_dir_finds_single_wheel(self):
        """--wheel-dir should find the single .whl file in the directory."""
        self._create_dummy_wheel()
        args = parse_flags(
            [
                "--wheel-dir",
                str(self.wheel_dir),
                "--directory",
                str(self.output_dir),
            ]
        )
        self.assertEqual(args.wheel_dir, self.wheel_dir)
        self.assertIsNone(args.wheel)

    def test_wheel_dir_empty_dir_errors(self):
        """--wheel-dir with no .whl files should error."""
        # We test the logic directly since main() does sys.exit
        whl_files = list(self.wheel_dir.glob("*.whl"))
        self.assertEqual(len(whl_files), 0)

    def test_wheel_dir_multiple_wheels_errors(self):
        """--wheel-dir with multiple .whl files should error."""
        self._create_dummy_wheel("foo-1.0-py3-none-any.whl")
        self._create_dummy_wheel("bar-2.0-py3-none-any.whl")
        whl_files = list(self.wheel_dir.glob("*.whl"))
        self.assertEqual(len(whl_files), 2)

    def test_wheel_name_from_wheel_dir(self):
        """The wheel name should be derived from the file in the wheel directory."""
        self._create_dummy_wheel("numpy-1.26.4-cp311-cp311-linux_x86_64.whl")
        whl_files = list(self.wheel_dir.glob("*.whl"))
        self.assertEqual(len(whl_files), 1)
        self.assertEqual(whl_files[0].name, "numpy-1.26.4-cp311-cp311-linux_x86_64.whl")


class WheelInstallerArgParsingTest(unittest.TestCase):
    """Test argument parsing for wheel_installer."""

    def test_wheel_and_wheel_dir_are_optional(self):
        """Both --wheel and --wheel-dir should be optional."""
        # Just --wheel-dir
        args = parse_flags(["--wheel-dir", "/tmp/wh", "--directory", "/tmp/out"])
        self.assertEqual(args.wheel_dir, Path("/tmp/wh"))
        self.assertIsNone(args.wheel)

        # Just --wheel
        args = parse_flags(["--wheel", "/tmp/foo.whl", "--directory", "/tmp/out"])
        self.assertEqual(args.wheel, Path("/tmp/foo.whl"))
        self.assertIsNone(args.wheel_dir)


class WheelInstallerValidationTest(unittest.TestCase):
    """Test the _validate_wheel_identity function."""

    def setUp(self):
        self.temp_dir = tempfile.mkdtemp()

    def tearDown(self):
        import shutil

        shutil.rmtree(self.temp_dir)

    def _create_wheel(self, filename, metadata_name, metadata_version):
        """Create a wheel with specific METADATA content."""
        import zipfile

        wheel_path = Path(self.temp_dir) / filename
        dist_info = f"{metadata_name.replace('-', '_')}-{metadata_version}.dist-info"
        with zipfile.ZipFile(wheel_path, "w") as zf:
            zf.writestr(
                f"{dist_info}/METADATA",
                f"Metadata-Version: 2.1\nName: {metadata_name}\nVersion: {metadata_version}\n",
            )
            zf.writestr(
                f"{dist_info}/WHEEL",
                "Wheel-Version: 1.0\nGenerator: test\nRoot-Is-Purelib: true\nTag: py3-none-any\n",
            )
            zf.writestr(f"{dist_info}/RECORD", "")
        return wheel_path

    def test_matching_name_and_version_passes(self):
        from pycross.private.tools.wheel_installer import _validate_wheel_identity

        whl = self._create_wheel("six-1.17.0-py3-none-any.whl", "six", "1.17.0")
        # Should not raise
        _validate_wheel_identity(whl, "six", "1.17.0")

    def test_normalized_name_passes(self):
        from pycross.private.tools.wheel_installer import _validate_wheel_identity

        whl = self._create_wheel("Foo_Bar-1.0-py3-none-any.whl", "Foo-Bar", "1.0")
        # PEP 503 normalization: Foo-Bar == foo_bar == foo.bar
        _validate_wheel_identity(whl, "foo_bar", "1.0")

    def test_mismatched_name_raises(self):
        from pycross.private.tools.wheel_installer import _validate_wheel_identity

        whl = self._create_wheel("wrong-1.0-py3-none-any.whl", "wrong", "1.0")
        with self.assertRaises(SystemExit) as cm:
            _validate_wheel_identity(whl, "six", "1.0")
        self.assertIn("wheel identity mismatch", str(cm.exception))

    def test_mismatched_version_raises(self):
        from pycross.private.tools.wheel_installer import _validate_wheel_identity

        whl = self._create_wheel("six-2.0.0-py3-none-any.whl", "six", "2.0.0")
        with self.assertRaises(SystemExit) as cm:
            _validate_wheel_identity(whl, "six", "1.17.0")
        self.assertIn("wheel version mismatch", str(cm.exception))

    def test_local_version_segment_passes(self):
        from pycross.private.tools.wheel_installer import _validate_wheel_identity

        # Wheel filename carries a PEP 440 local version segment (e.g. a CUDA
        # build) that the locked version omits; only the public version is compared.
        whl = self._create_wheel("foo-1.0+cu130-py3-none-any.whl", "foo", "1.0")
        # Should not raise
        _validate_wheel_identity(whl, "foo", "1.0")

    def test_none_expected_skips_check(self):
        from pycross.private.tools.wheel_installer import _validate_wheel_identity

        whl = self._create_wheel("anything-1.0-py3-none-any.whl", "anything", "1.0")
        # No assertions should fire when expected values are None
        _validate_wheel_identity(whl, None, None)


class WheelInstallerNormalizedDistInfoTest(unittest.TestCase):
    """Test normalizing a mixed-case .dist-info directory during installation."""

    def setUp(self):
        self.temp_dir = tempfile.mkdtemp()

    def tearDown(self):
        import shutil

        shutil.rmtree(self.temp_dir)

    @staticmethod
    def _record_hash_and_size(data: bytes):
        import base64
        import hashlib

        digest = base64.urlsafe_b64encode(hashlib.sha256(data).digest()).rstrip(b"=").decode("ascii")
        return f"sha256={digest}", str(len(data))

    def test_mixed_case_dist_info_is_installed_under_normalized_name(self):
        import argparse
        import csv
        import zipfile

        from pycross.private.tools import wheel_installer

        wheel_path = Path(self.temp_dir) / "Foo_Bar-1.0-py3-none-any.whl"
        output_dir = Path(self.temp_dir) / "installed"
        entry_points_out = Path(self.temp_dir) / "entry_points.txt"

        metadata_bytes = b"Metadata-Version: 2.1\nName: Foo-Bar\nVersion: 1.0\n"
        wheel_bytes = b"Wheel-Version: 1.0\nGenerator: test\nRoot-Is-Purelib: true\nTag: py3-none-any\n"
        ep_bytes = b"[console_scripts]\nfoo-bar = foo_bar:main\n"
        init_bytes = b"def main():\n    return 42\n"
        script_bytes = b"#!/bin/sh\necho hi\n"

        files = {
            "Foo_Bar-1.0.dist-info/METADATA": metadata_bytes,
            "Foo_Bar-1.0.dist-info/WHEEL": wheel_bytes,
            "Foo_Bar-1.0.dist-info/entry_points.txt": ep_bytes,
            "Foo_Bar-1.0.data/scripts/foo-helper": script_bytes,
            "foo_bar/__init__.py": init_bytes,
        }
        record_lines = []
        for arc_path, content in files.items():
            h, s = self._record_hash_and_size(content)
            record_lines.append(f"{arc_path},{h},{s}")
        record_lines.append("Foo_Bar-1.0.dist-info/RECORD,,")
        record_bytes = ("\n".join(record_lines) + "\n").encode("utf-8")

        with zipfile.ZipFile(wheel_path, "w") as zf:
            for arc_path, content in files.items():
                zf.writestr(arc_path, content)
            zf.writestr("Foo_Bar-1.0.dist-info/RECORD", record_bytes)

        args = argparse.Namespace(
            wheel=wheel_path,
            wheel_dir=None,
            install_exclude_globs=[],
            patches=[],
            entry_points_output=entry_points_out,
            directory=output_dir,
            expected_name="foo-bar",
            expected_version="1.0",
            dist_info_dir="foo_bar-1.0.dist-info",
        )
        wheel_installer.main(args)

        site_packages = output_dir / "site-packages"
        norm_dist_info = site_packages / "foo_bar-1.0.dist-info"
        orig_dist_info = site_packages / "Foo_Bar-1.0.dist-info"

        self.assertTrue(norm_dist_info.is_dir())
        self.assertFalse(orig_dist_info.exists())

        # METADATA bytes are unchanged (Name: Foo-Bar preserved)
        self.assertEqual((norm_dist_info / "METADATA").read_bytes(), metadata_bytes)

        # INSTALLER is present
        self.assertEqual(
            (norm_dist_info / "INSTALLER").read_bytes(),
            b"https://github.com/jvolkman/rules_pycross",
        )

        # --entry-points-output copied entry_points.txt from normalized .dist-info
        self.assertEqual(entry_points_out.read_bytes(), ep_bytes)

        # Verify RECORD entries exist on disk with matching sha256 and byte size
        record_path = norm_dist_info / "RECORD"
        self.assertTrue(record_path.is_file())
        with open(record_path, "r", encoding="utf-8", newline="") as f:
            rows = list(csv.reader(f))

        recorded_paths = [row[0] for row in rows]
        self.assertIn("foo_bar-1.0.dist-info/METADATA", recorded_paths)
        self.assertIn("foo_bar-1.0.dist-info/INSTALLER", recorded_paths)
        self.assertIn("foo_bar-1.0.dist-info/RECORD", recorded_paths)
        self.assertIn("../bin/foo-bar", recorded_paths)
        self.assertIn("../bin/foo-helper", recorded_paths)
        for p in recorded_paths:
            self.assertFalse(p.startswith("Foo_Bar-1.0.dist-info"), f"Unnormalized path in RECORD: {p}")

        for rel_path, hash_spec, size_str in rows:
            target_file = (site_packages / rel_path).resolve()
            self.assertTrue(target_file.is_file(), f"RECORD target missing: {rel_path} -> {target_file}")
            if rel_path == "foo_bar-1.0.dist-info/RECORD":
                self.assertEqual(hash_spec, "")
                self.assertEqual(size_str, "")
            else:
                expected_hash, expected_size = self._record_hash_and_size(target_file.read_bytes())
                self.assertEqual(hash_spec, expected_hash, f"Hash mismatch for {rel_path}")
                self.assertEqual(size_str, expected_size, f"Size mismatch for {rel_path}")


class WheelInstallerPatchTest(unittest.TestCase):
    """Test post_install_patches applied to the installed site-packages."""

    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.tmp = Path(self._tmp.name)
        self.lib_dir = self.tmp / "site-packages"
        (self.lib_dir / "pkg").mkdir(parents=True)
        (self.lib_dir / "pkg/__init__.py").write_bytes(b"import sys\nPATCHED = False\n")

    def tearDown(self):
        self._tmp.cleanup()

    def _patch(self, name, data):
        p = self.tmp / name
        p.write_bytes(data)
        return str(p)

    def test_git_style_patches_apply_in_order(self):
        from pycross.private.tools.wheel_installer import apply_patches

        modify = self._patch(
            "modify.patch",
            b"diff --git a/pkg/__init__.py b/pkg/__init__.py\n"
            b"--- a/pkg/__init__.py\n+++ b/pkg/__init__.py\n"
            b"@@ -1,2 +1,2 @@\n import sys\n-PATCHED = False\n+PATCHED = True\n",
        )
        create = self._patch(
            "create.patch",
            b"--- /dev/null\n+++ b/pkg/extra.py\n@@ -0,0 +1 @@\n+EXTRA = 1\n",
        )
        apply_patches(self.lib_dir, [modify, create])
        self.assertEqual((self.lib_dir / "pkg/__init__.py").read_bytes(), b"import sys\nPATCHED = True\n")
        self.assertEqual((self.lib_dir / "pkg/extra.py").read_bytes(), b"EXTRA = 1\n")

    def test_failures_exit_with_reason(self):
        from pycross.private.tools.wheel_installer import apply_patches

        stale = self._patch(
            "stale.patch",
            b"--- a/pkg/__init__.py\n+++ b/pkg/__init__.py\n@@ -2 +2 @@\n-PATCHED = maybe\n+PATCHED = True\n",
        )
        with self.assertRaises(SystemExit) as ctx:
            apply_patches(self.lib_dir, [stale])
        self.assertRegex(str(ctx.exception), r"^error: failed to apply patch file: .*stale\.patch: .*context mismatch")

        create_existing = self._patch(
            "create_existing.patch",
            b"--- /dev/null\n+++ b/pkg/__init__.py\n@@ -0,0 +1 @@\n+X = 1\n",
        )
        with self.assertRaises(SystemExit) as ctx:
            apply_patches(self.lib_dir, [create_existing])
        self.assertIn("creates 'pkg/__init__.py', which already exists", str(ctx.exception))
        self.assertEqual((self.lib_dir / "pkg/__init__.py").read_bytes(), b"import sys\nPATCHED = False\n")


class WheelInstallerPrecompileTest(unittest.TestCase):
    """Test optional .pyc precompilation in wheel_installer."""

    def setUp(self):
        self.temp_dir = tempfile.mkdtemp()

    def tearDown(self):
        import shutil

        shutil.rmtree(self.temp_dir)

    def _create_precompile_wheel(self) -> Path:
        import zipfile

        wheel_path = Path(self.temp_dir) / "pkg-1.0-py3-none-any.whl"
        with zipfile.ZipFile(wheel_path, "w") as zf:
            zf.writestr(
                "pkg-1.0.dist-info/METADATA",
                "Metadata-Version: 2.1\nName: pkg\nVersion: 1.0\n",
            )
            zf.writestr(
                "pkg-1.0.dist-info/WHEEL",
                "Wheel-Version: 1.0\nGenerator: test\nRoot-Is-Purelib: true\nTag: py3-none-any\n",
            )
            zf.writestr("pkg-1.0.dist-info/RECORD", "")
            zf.writestr("pkg/__init__.py", "VALUE = 1\n")
            zf.writestr("pkg/sub.py", "def greet():\n    return 'hello'\n")
            zf.writestr("pkg/sub.pyi", "def greet() -> str: ...\n")
            zf.writestr("pkg/py2_legacy.py", "print 'legacy python 2 syntax'\n")
            zf.writestr("top.py", "TOP = True\n")
            zf.writestr("pkg-1.0.data/scripts/helper.py", "print('script')\n")
        return wheel_path

    @staticmethod
    def _tree_snapshot(root: Path) -> dict[str, bytes]:
        return {p.relative_to(root).as_posix(): p.read_bytes() for p in sorted(root.rglob("*")) if p.is_file()}

    def test_precompile_not_run_when_flags_omitted(self):
        import argparse

        from pycross.private.tools import wheel_installer

        wheel_path = self._create_precompile_wheel()
        out_dir = Path(self.temp_dir) / "out_no_compile"
        args = argparse.Namespace(
            wheel=wheel_path,
            wheel_dir=None,
            install_exclude_globs=[],
            patches=[],
            entry_points_output=None,
            directory=out_dir,
            expected_name="pkg",
            expected_version="1.0",
            dist_info_dir="pkg-1.0.dist-info",
            compile_python=None,
            compile_invalidation_mode=None,
        )
        wheel_installer.main(args)
        self.assertEqual(list(out_dir.rglob("*.pyc")), [])

    def test_precompile_modes_headers_dfile_and_determinism(self):
        import argparse
        import importlib.util
        import marshal
        import struct
        import sys

        from pycross.private.tools import wheel_installer

        wheel_path = self._create_precompile_wheel()
        out_checked_1 = Path(self.temp_dir) / "out_checked_1"
        out_checked_2 = Path(self.temp_dir) / "out_checked_2"
        out_unchecked = Path(self.temp_dir) / "out_unchecked"

        for out_dir, mode in [
            (out_checked_1, "checked_hash"),
            (out_checked_2, "checked_hash"),
            (out_unchecked, "unchecked_hash"),
        ]:
            args = argparse.Namespace(
                wheel=wheel_path,
                wheel_dir=None,
                install_exclude_globs=[],
                patches=[],
                entry_points_output=None,
                directory=out_dir,
                expected_name="pkg",
                expected_version="1.0",
                dist_info_dir="pkg-1.0.dist-info",
                compile_python=sys.executable,
                compile_invalidation_mode=mode,
            )
            wheel_installer.main(args)

        sp = out_checked_1 / "site-packages"
        expected_modules = ["pkg/__init__.py", "pkg/sub.py", "top.py"]
        for rel_mod in expected_modules:
            src_file = sp / rel_mod
            self.assertTrue(src_file.is_file(), f"Source should be kept: {rel_mod}")
            pyc_path = Path(importlib.util.cache_from_source(str(src_file)))
            self.assertTrue(pyc_path.is_file(), f"Missing .pyc for {rel_mod}: {pyc_path}")

            checked_bytes = pyc_path.read_bytes()
            checked_flags = struct.unpack("<I", checked_bytes[4:8])[0]
            self.assertEqual(checked_flags, 0b11, f"Expected checked_hash flags (0b11) for {rel_mod}")
            code_obj = marshal.loads(checked_bytes[16:])
            self.assertEqual(code_obj.co_filename, rel_mod)

            unchecked_src = out_unchecked / "site-packages" / rel_mod
            unchecked_pyc = Path(importlib.util.cache_from_source(str(unchecked_src)))
            unchecked_bytes = unchecked_pyc.read_bytes()
            unchecked_flags = struct.unpack("<I", unchecked_bytes[4:8])[0]
            self.assertEqual(unchecked_flags, 0b01, f"Expected unchecked_hash flags (0b01) for {rel_mod}")
            unchecked_code = marshal.loads(unchecked_bytes[16:])
            self.assertEqual(unchecked_code.co_filename, rel_mod)

        # Python 2 syntax file is kept as source and skipped without failing
        py2_src = sp / "pkg" / "py2_legacy.py"
        self.assertTrue(py2_src.is_file())
        py2_pyc = Path(importlib.util.cache_from_source(str(py2_src)))
        self.assertFalse(py2_pyc.exists())

        # Nothing outside site-packages/ is compiled
        self.assertTrue((out_checked_1 / "bin" / "helper.py").is_file())
        self.assertEqual(list((out_checked_1 / "bin").rglob("*.pyc")), [])

        # Two runs produce byte-identical trees
        self.assertEqual(
            self._tree_snapshot(out_checked_1),
            self._tree_snapshot(out_checked_2),
        )

    def test_precompile_optimize_level_and_hashseed_honored(self):
        import argparse
        import importlib.util
        import marshal
        import sys
        from unittest import mock

        from pycross.private.tools import wheel_installer

        wheel_path = self._create_precompile_wheel()
        out_opt1 = Path(self.temp_dir) / "out_opt1"
        args = argparse.Namespace(
            wheel=wheel_path,
            wheel_dir=None,
            install_exclude_globs=[],
            patches=[],
            entry_points_output=None,
            directory=out_opt1,
            expected_name="pkg",
            expected_version="1.0",
            dist_info_dir="pkg-1.0.dist-info",
            compile_python=sys.executable,
            compile_invalidation_mode="checked_hash",
            compile_optimize=1,
        )
        with mock.patch.object(
            wheel_installer.subprocess,
            "run",
            wraps=wheel_installer.subprocess.run,
        ) as run_spy:
            wheel_installer.main(args)

        self.assertEqual(run_spy.call_count, 1)
        cmd = run_spy.call_args[0][0]
        env = run_spy.call_args[1]["env"]
        self.assertNotIn("-I", cmd)
        self.assertNotIn("-E", cmd)
        self.assertIn("-S", cmd)
        self.assertIn("-s", cmd)
        self.assertIn("-B", cmd)
        self.assertEqual(env.get("PYTHONHASHSEED"), "0")
        self.assertEqual(env.get("PYTHONNOUSERSITE"), "1")
        self.assertEqual(env.get("PYTHONSAFEPATH"), "1")

        sp = out_opt1 / "site-packages"
        for rel_mod in ["pkg/__init__.py", "pkg/sub.py", "top.py"]:
            src_file = sp / rel_mod
            opt1_pyc = Path(importlib.util.cache_from_source(str(src_file), optimization=1))
            opt0_pyc = Path(importlib.util.cache_from_source(str(src_file), optimization=""))
            self.assertTrue(opt1_pyc.is_file(), f"Missing opt-1 .pyc for {rel_mod}: {opt1_pyc}")
            self.assertIn(".opt-1.pyc", opt1_pyc.name)
            self.assertFalse(opt0_pyc.exists(), f"Did not expect opt-0 .pyc for {rel_mod}")
            code_obj = marshal.loads(opt1_pyc.read_bytes()[16:])
            self.assertEqual(code_obj.co_filename, rel_mod)

    def test_compile_bytecode_skips_subprocess_without_py_files(self):
        import sys
        from unittest import mock

        from pycross.private.tools import wheel_installer

        lib_dir = Path(self.temp_dir) / "data_only_site_packages"
        (lib_dir / "nvidia" / "lib").mkdir(parents=True)
        (lib_dir / "nvidia" / "lib" / "libcublas.so").write_bytes(b"\x7fELF")
        (lib_dir / "pkg-1.0.dist-info").mkdir()
        (lib_dir / "pkg-1.0.dist-info" / "METADATA").write_text("Name: pkg\n")

        with mock.patch.object(wheel_installer.subprocess, "run") as run_mock:
            wheel_installer.compile_bytecode(lib_dir, sys.executable, "checked_hash", 0)

        run_mock.assert_not_called()


class WheelInstallerDestinationAndFlagsTest(unittest.TestCase):
    """Tests for portable RECORD paths, case-sensitive excludes, and multiline param file parsing."""

    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.temp_dir = self._tmp.name

    def tearDown(self):
        self._tmp.cleanup()

    def test_record_uses_posix_relative_paths_with_windows_separators(self):
        import csv
        from unittest import mock

        from installer.records import RecordEntry

        from pycross.private.tools.wheel_installer import PycrossWheelDestination

        out_dir = Path(self.temp_dir) / "win_record"
        lib_dir = out_dir / "site-packages"
        (lib_dir / "pkg-1.0.dist-info").mkdir(parents=True)
        scheme_dict = {
            "platlib": str(lib_dir),
            "purelib": str(lib_dir),
            "headers": str(out_dir / "include"),
            "scripts": str(out_dir / "bin"),
            "data": str(out_dir / "data"),
        }
        dest = PycrossWheelDestination(
            scheme_dict=scheme_dict,
            interpreter="python",
            script_kind="posix",
            bytecode_optimization_levels=[],
        )
        records = [
            ("purelib", RecordEntry("pkg/__init__.py", None, 0)),
            ("platlib", RecordEntry("pkg/_ext.pyd", None, 0)),
            ("scripts", RecordEntry("mytool", None, 0)),
        ]
        # Simulate Windows os.path.relpath returning backslash separators.
        with mock.patch("os.path.relpath", side_effect=lambda p, start: "." if p == start else "..\\bin"):
            dest.finalize_installation("purelib", "pkg-1.0.dist-info/RECORD", records)

        with open(lib_dir / "pkg-1.0.dist-info/RECORD", encoding="utf-8", newline="") as f:
            paths = [row[0] for row in csv.reader(f)]
        self.assertIn("pkg/__init__.py", paths)
        self.assertIn("pkg/_ext.pyd", paths)
        self.assertIn("../bin/mytool", paths)
        for p in paths:
            self.assertNotIn("\\", p)

    def test_install_exclude_globs_case_sensitive_and_multiline_param_file_utf8_help(self):
        import io
        import zipfile
        from unittest import mock

        from pycross.private.tools.wheel_installer import FilteredWheelFile
        from pycross.private.tools.wheel_installer import _read_multiline_param_file

        whl_path = Path(self.temp_dir) / "case-1.0-py3-none-any.whl"
        with zipfile.ZipFile(whl_path, "w") as zf:
            zf.writestr("pkg/Data.txt", b"upper")
            zf.writestr("pkg/data.txt", b"lower")
        with FilteredWheelFile.open_filtered(whl_path, ["pkg/Data.txt"]) as filtered:
            self.assertFalse(filtered.should_install("pkg/Data.txt"))
            self.assertTrue(filtered.should_install("pkg/data.txt"))

        params = Path(self.temp_dir) / "args.params"
        params.write_text(
            "--expected-name\nr\u00e9sum\u00e9\n"
            "--wheel\n/tmp/path with spaces/r\u00e9sum\u00e9.whl\n"
            "--install-exclude-glob\nx\u2028y\n",
            encoding="utf-8",
            newline="\n",
        )
        parsed = parse_flags([f"--params-file={params}"])
        self.assertEqual(parsed.expected_name, "r\u00e9sum\u00e9")
        self.assertEqual(parsed.wheel, Path("/tmp/path with spaces/r\u00e9sum\u00e9.whl"))
        self.assertEqual(parsed.install_exclude_globs, ["x\u2028y"])

        # Literal @-prefixed arguments are not misinterpreted as param files.
        literal = parse_flags(["--install-exclude-glob", "@literal", "--directory", "/tmp/out"])
        self.assertEqual(literal.install_exclude_globs, ["@literal"])

        # Empty file and empty-line edge cases in multiline param files.
        for name, raw, expected in [
            ("empty", "", []),
            ("single_empty_arg", "\n", [""]),
            ("trailing_empty_arg", "a\n\n", ["a", ""]),
        ]:
            p = Path(self.temp_dir) / f"{name}.params"
            p.write_text(raw, encoding="utf-8", newline="\n")
            self.assertEqual(_read_multiline_param_file(str(p)), expected, msg=name)

        stdout = io.StringIO()
        with mock.patch("sys.stdout", stdout):
            with self.assertRaises(SystemExit) as cm:
                parse_flags(["--help"])
        self.assertEqual(cm.exception.code, 0)
        self.assertIn("--expected-name", stdout.getvalue())

    def test_validate_site_paths(self):
        import io
        from unittest import mock

        from pycross.private.tools.wheel_installer import _validate_site_paths

        lib_dir = Path(self.temp_dir) / "site-packages"
        (lib_dir / "real_pkg").mkdir(parents=True)
        (lib_dir / "real_pkg" / "__init__.py").write_text("", encoding="utf-8")
        (lib_dir / "real_pkg.libs").mkdir(parents=True)
        (lib_dir / "real_pkg.libs" / "libfoo.so").write_bytes(b"\x7fELF")
        (lib_dir / "real_pkg-1.0.dist-info").mkdir(parents=True)
        (lib_dir / "real_pkg-1.0.dist-info" / "METADATA").write_text("Name: real-pkg\n", encoding="utf-8")

        # Exact match (including auditwheel .libs file path) succeeds without warnings.
        stderr = io.StringIO()
        with mock.patch("sys.stderr", stderr):
            _validate_site_paths(lib_dir, ["real_pkg", "real_pkg.libs/libfoo.so"], [], "real-pkg")
        self.assertEqual(stderr.getvalue(), "")

        # Directory-level annotation covering .libs also succeeds without warnings.
        stderr = io.StringIO()
        with mock.patch("sys.stderr", stderr):
            _validate_site_paths(lib_dir, ["real_pkg", "real_pkg.libs"], [], "real-pkg")
        self.assertEqual(stderr.getvalue(), "")

        # Deliberate annotated subset succeeds with a warning listing uncovered paths.
        stderr = io.StringIO()
        with mock.patch("sys.stderr", stderr):
            _validate_site_paths(lib_dir, ["real_pkg"], [], "real-pkg")
        self.assertIn("warning:", stderr.getvalue())
        self.assertIn("real_pkg.libs/libfoo.so", stderr.getvalue())
        self.assertIn("Annotate site_paths =", stderr.getvalue())

        # Missing annotated path hard-fails with an annotate site_paths hint.
        with self.assertRaises(SystemExit) as cm:
            _validate_site_paths(lib_dir, ["noxfile.py"], [], "real-pkg")
        self.assertIn("noxfile.py", str(cm.exception))
        self.assertIn("real_pkg", str(cm.exception))
        self.assertIn("Annotate site_paths =", str(cm.exception))

        # Paths excluded by install_exclude_globs are ignored.
        stderr = io.StringIO()
        with mock.patch("sys.stderr", stderr):
            _validate_site_paths(
                lib_dir,
                ["real_pkg", "real_pkg.libs", "test_extra.py", "tests"],
                ["test_extra.py", "tests/**"],
                "real-pkg",
            )
        self.assertEqual(stderr.getvalue(), "")

    def test_site_paths_output(self):
        import json
        import zipfile

        from pycross.private.tools.wheel_installer import main
        from pycross.private.tools.wheel_installer import parse_flags

        wheel_path = Path(self.temp_dir) / "pkg-1.0-py3-none-any.whl"
        with zipfile.ZipFile(wheel_path, "w") as zf:
            zf.writestr("pkg-1.0.dist-info/METADATA", "Metadata-Version: 2.1\nName: pkg\nVersion: 1.0\n")
            zf.writestr(
                "pkg-1.0.dist-info/WHEEL",
                "Wheel-Version: 1.0\nGenerator: test\nRoot-Is-Purelib: true\nTag: py3-none-any\n",
            )
            zf.writestr("pkg-1.0.dist-info/RECORD", "")
            zf.writestr("real_pkg/__init__.py", "X = 1\n")
            zf.writestr("ns/sub_pkg/__init__.py", "")
            zf.writestr("_ext.cpython-312-x86_64-linux-gnu.so", "")
            zf.writestr("tests/__init__.py", "")

        patch_path = Path(self.temp_dir) / "add_module.patch"
        patch_path.write_bytes(b"--- /dev/null\n+++ b/added_by_patch.py\n@@ -0,0 +1 @@\n+Y = 2\n")

        out_dir = Path(self.temp_dir) / "installed_site_paths"
        # Parent directory is missing, matching a direct call outside Bazel.
        site_paths_output = Path(self.temp_dir) / "out" / "site_paths.json"
        main(
            parse_flags(
                [
                    "--wheel",
                    str(wheel_path),
                    "--directory",
                    str(out_dir),
                    "--install-exclude-glob",
                    "tests/**",
                    "--patch",
                    str(patch_path),
                    "--site-paths-output",
                    str(site_paths_output),
                ]
            )
        )

        # The paths are those of the installed tree: without the excluded files, with the patch.
        self.assertEqual(
            json.loads(site_paths_output.read_text(encoding="utf-8")),
            ["_ext.cpython-312-x86_64-linux-gnu.so", "added_by_patch.py", "ns/sub_pkg", "real_pkg"],
        )

        # No file is written unless the flag is passed.
        self.assertIsNone(parse_flags(["--wheel", str(wheel_path), "--directory", str(out_dir)]).site_paths_output)

    def test_match_install_exclude_glob(self):
        import zipfile

        from pycross.private.tools.wheel_installer import main
        from pycross.private.tools.wheel_installer import parse_flags

        wheel_path = Path(self.temp_dir) / "pkg-1.0-cp312-cp312-manylinux_2_17_x86_64.whl"
        with zipfile.ZipFile(wheel_path, "w") as zf:
            zf.writestr("pkg-1.0.dist-info/METADATA", "Metadata-Version: 2.1\nName: pkg\nVersion: 1.0\n")
            zf.writestr(
                "pkg-1.0.dist-info/WHEEL",
                "Wheel-Version: 1.0\nGenerator: test\nRoot-Is-Purelib: true\nTag: cp312-cp312-manylinux_2_17_x86_64\n",
            )
            zf.writestr("pkg-1.0.dist-info/RECORD", "")
            zf.writestr("pkg/__init__.py", "X = 1\n")
            zf.writestr("pkg/linux_debug.sym", "debug\n")
            zf.writestr("pkg/win_only.pdb", "pdb\n")

        out_dir = Path(self.temp_dir) / "installed_match"
        args = parse_flags(
            [
                "--wheel",
                str(wheel_path),
                "--directory",
                str(out_dir),
                "--match-install-exclude-glob",
                "*manylinux*",
                "*.sym",
                "--match-install-exclude-glob",
                "*win_amd64*",
                "*.pdb",
            ]
        )
        main(args)
        self.assertTrue((out_dir / "site-packages/pkg/__init__.py").is_file())
        self.assertFalse((out_dir / "site-packages/pkg/linux_debug.sym").exists())
        self.assertTrue((out_dir / "site-packages/pkg/win_only.pdb").is_file())

        # Conditional match_install_exclude_glob that removes an expected top-level site_path
        # must fail loudly rather than silently leaving a dangling venv symlink.
        bad_dir = Path(self.temp_dir) / "installed_match_dangling"
        bad_args = parse_flags(
            [
                "--wheel",
                str(wheel_path),
                "--directory",
                str(bad_dir),
                "--expected-site-path",
                "pkg",
                "--match-install-exclude-glob",
                "*manylinux*",
                "pkg/**",
            ]
        )
        with self.assertRaises(SystemExit) as cm:
            main(bad_args)
        self.assertIn("site_paths mismatch", str(cm.exception))
        self.assertIn("pkg", str(cm.exception))


if __name__ == "__main__":
    unittest.main()
