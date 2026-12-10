import importlib
import unittest
from pathlib import Path

import cowsay
import pygments


class TestUnpatchedWorkspaceIsolation(unittest.TestCase):
    def test_pygments_unpatched_and_isolated(self):
        self.assertFalse(getattr(pygments, "PYCROSS_WHEEL_PATCHED", False))
        with self.assertRaises(ModuleNotFoundError):
            importlib.import_module("pygments_injected")

        # Excluded in ws_a/ws_b, still present in unpatched ws_c.
        pygments_dir = Path(pygments.__file__).parent
        self.assertTrue((pygments_dir / "lexers" / "actionscript.py").is_file())

    def test_cowsay_still_patched_by_wildcard_workspace(self):
        self.assertTrue(getattr(cowsay, "LOCAL_WHEEL_PATCHED", False))


if __name__ == "__main__":
    unittest.main()
