import importlib
import sys
import unittest

import click


class MarkersTest(unittest.TestCase):
    def test_unmarked_dep_imports(self):
        self.assertTrue(click.__version__)

    def test_python_version_omitted_dep_not_on_sys_path(self):
        # MODULE.bazel configures Python 3.14.2, so tomli (python_version < '3.11')
        # resolves to //:_empty_library instead of skipping the test or leaking onto sys.path.
        with self.assertRaises(ModuleNotFoundError):
            importlib.import_module("tomli")

    def test_platform_marker_matches_host(self):
        if sys.platform == "win32":
            colorama = importlib.import_module("colorama")
            self.assertTrue(colorama.__version__)
        else:
            with self.assertRaises(ModuleNotFoundError):
                importlib.import_module("colorama")


if __name__ == "__main__":
    unittest.main()
