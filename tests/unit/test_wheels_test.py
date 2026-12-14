import tempfile
import unittest
from pathlib import Path

from tests.e2e.tools.test_wheels import detect_target
from tests.e2e.tools.test_wheels import select_wheels
from tests.e2e.tools.test_wheels import workspace_supported


class TestWheelsTest(unittest.TestCase):
    def test_detect_target(self):
        self.assertEqual(detect_target("darwin", "arm64"), "macos")
        self.assertEqual(detect_target("linux", "x86_64", "glibc"), "linux_x86_64")
        self.assertEqual(detect_target("linux", "x86_64", ""), "linux_x86_64_musl")
        self.assertEqual(detect_target("linux", "aarch64", "glibc"), "linux_aarch64")
        self.assertEqual(detect_target("linux", "arm64", "glibc"), "linux_aarch64")
        with self.assertRaises(ValueError):
            detect_target("linux", "aarch64", "")
        with self.assertRaises(ValueError):
            detect_target("win32", "AMD64")

    def test_workspace_supported(self):
        self.assertTrue(workspace_supported("build_maturin", "linux_x86_64"))
        self.assertTrue(workspace_supported("build_maturin", "macos"))
        self.assertFalse(workspace_supported("build_maturin", "linux_aarch64"))
        self.assertTrue(workspace_supported("build_meson", "linux_aarch64"))
        self.assertFalse(workspace_supported("build_pure_python", "linux_x86_64_musl"))
        self.assertTrue(workspace_supported("build_cmake", "linux_x86_64_musl"))
        # Unknown/new workspaces default to supported so they fail loudly if missing wheels.
        self.assertTrue(workspace_supported("build_future", "linux_aarch64"))
        self.assertTrue(workspace_supported("build_future", "linux_x86_64_musl"))

    def test_select_wheels_filters_by_target_and_includes_pure(self):
        with tempfile.TemporaryDirectory() as tmp:
            d = Path(tmp)
            for name in (
                "pkg-1.0-cp314-cp314-manylinux_2_28_x86_64.whl",
                "pkg-1.0-cp314-cp314-manylinux2014_aarch64.manylinux_2_17_aarch64.whl",
                "pkg-1.0-cp314-cp314-musllinux_1_2_x86_64.whl",
                "pkg-1.0-cp314-cp314-macosx_14_0_arm64.whl",
                "pure-1.0-py3-none-any.whl",
            ):
                (d / name).write_bytes(b"")

            self.assertEqual(
                [p.name for p in select_wheels(d, "linux_x86_64")],
                ["pkg-1.0-cp314-cp314-manylinux_2_28_x86_64.whl", "pure-1.0-py3-none-any.whl"],
            )
            self.assertEqual(
                [p.name for p in select_wheels(d, "linux_aarch64")],
                [
                    "pkg-1.0-cp314-cp314-manylinux2014_aarch64.manylinux_2_17_aarch64.whl",
                    "pure-1.0-py3-none-any.whl",
                ],
            )
            self.assertEqual(
                [p.name for p in select_wheels(d, "linux_x86_64_musl")],
                ["pkg-1.0-cp314-cp314-musllinux_1_2_x86_64.whl", "pure-1.0-py3-none-any.whl"],
            )
            self.assertEqual(
                [p.name for p in select_wheels(d, "macos")],
                ["pkg-1.0-cp314-cp314-macosx_14_0_arm64.whl", "pure-1.0-py3-none-any.whl"],
            )

    def test_select_wheels_raises_when_missing(self):
        with tempfile.TemporaryDirectory() as tmp:
            empty = Path(tmp) / "empty"
            empty.mkdir()
            with self.assertRaises(FileNotFoundError):
                select_wheels(empty, "macos")
            other = Path(tmp) / "other"
            other.mkdir()
            (other / "pkg-1.0-cp314-cp314-manylinux_2_28_x86_64.whl").write_bytes(b"")
            with self.assertRaises(FileNotFoundError):
                select_wheels(other, "macos")
            with self.assertRaises(FileNotFoundError):
                select_wheels(Path(tmp) / "nonexistent", "macos")


if __name__ == "__main__":
    unittest.main()
