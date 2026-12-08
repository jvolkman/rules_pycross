"""Verify an sdist whose setup.py expects its own directory first on sys.path builds."""

import unittest

import legacy_setup_pkg


class LegacySetupTest(unittest.TestCase):
    def test_imports_built_package(self):
        self.assertEqual(legacy_setup_pkg.VALUE, 42)


if __name__ == "__main__":
    unittest.main()
