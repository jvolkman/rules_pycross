import base64
import csv
import hashlib
import io
import os
import unittest
import zipfile
from pathlib import Path

import setproctitle


class TestSetproctitle(unittest.TestCase):
    def test_import(self):
        title = setproctitle.getproctitle()
        self.assertIsNotNone(title)
        self.assertTrue(setproctitle.PATCHED)
        self.assertTrue(setproctitle.POST_PATCHED)
        self.assertTrue(setproctitle.SITE_HOOK_RAN)

    def test_wheel_artifact_contains_patch_and_valid_record(self):
        wheel_dir = Path(os.environ["SETPROCTITLE_WHEEL_DIR"])
        wheels = list(wheel_dir.glob("*.whl"))
        self.assertEqual(len(wheels), 1, f"Expected 1 wheel in {wheel_dir}, got {wheels}")
        with zipfile.ZipFile(wheels[0], "r") as zf:
            self.assertIsNone(zf.testzip())
            init_bytes = zf.read("setproctitle/__init__.py")
            self.assertIn(b"POST_PATCHED = True", init_bytes)
            record_names = [n for n in zf.namelist() if n.endswith(".dist-info/RECORD")]
            self.assertEqual(len(record_names), 1)
            rows = list(csv.reader(io.StringIO(zf.read(record_names[0]).decode("utf-8"))))
            record_map = {r[0]: (r[1], r[2]) for r in rows}
            expected_digest = "sha256=" + base64.urlsafe_b64encode(hashlib.sha256(init_bytes).digest()).rstrip(
                b"="
            ).decode("ascii")
            self.assertEqual(record_map["setproctitle/__init__.py"], (expected_digest, str(len(init_bytes))))


if __name__ == "__main__":
    unittest.main()
