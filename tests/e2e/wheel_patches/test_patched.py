import base64
import csv
import hashlib
import io
import os
import unittest
import zipfile
from pathlib import Path

import cowsay
import pygments
import pygments_injected


def _verify_record_entry(whl_path: Path, member: str) -> bytes:
    with zipfile.ZipFile(whl_path, "r") as zf:
        assert zf.testzip() is None
        data = zf.read(member)
        rec_names = [n for n in zf.namelist() if n.endswith(".dist-info/RECORD")]
        assert len(rec_names) == 1
        rows = list(csv.reader(io.StringIO(zf.read(rec_names[0]).decode("utf-8"))))
        rec_map = {r[0]: (r[1], r[2]) for r in rows}
        digest = "sha256=" + base64.urlsafe_b64encode(hashlib.sha256(data).digest()).rstrip(b"=").decode("ascii")
        assert rec_map[member] == (digest, str(len(data))), f"RECORD mismatch for {member}: {rec_map.get(member)}"
        return data


class TestWheelPatches(unittest.TestCase):
    def test_remote_wheel_patch_and_new_top_level_module(self):
        # New top-level module added by uv.wheel patch must be auto-linked into
        # venvs_site_packages without manual site_paths.
        self.assertTrue(getattr(pygments, "PYCROSS_WHEEL_PATCHED", False))
        self.assertEqual(pygments_injected.INJECTED_MARKER, "from_wheel_patch")

        # exclude_globs on uv.wheel must exclude the file from site-packages.
        pygments_dir = Path(pygments.__file__).parent
        self.assertFalse((pygments_dir / "lexers" / "actionscript.py").exists())

        # :wheel artifact itself contains the patched files with valid RECORD digests.
        wheels = list(Path(os.environ["PYGMENTS_WHEEL_DIR"]).glob("*.whl"))
        self.assertEqual(len(wheels), 1)
        self.assertIn(b"PYCROSS_WHEEL_PATCHED = True", _verify_record_entry(wheels[0], "pygments/__init__.py"))
        self.assertIn(b"INJECTED_MARKER", _verify_record_entry(wheels[0], "pygments_injected.py"))

    def test_local_wheel_patch_via_wildcard_workspace(self):
        self.assertTrue(getattr(cowsay, "LOCAL_WHEEL_PATCHED", False))
        wheels = list(Path(os.environ["COWSAY_WHEEL_DIR"]).glob("*.whl"))
        self.assertEqual(len(wheels), 1)
        self.assertIn(b"LOCAL_WHEEL_PATCHED = True", _verify_record_entry(wheels[0], "cowsay/__init__.py"))


if __name__ == "__main__":
    unittest.main()
