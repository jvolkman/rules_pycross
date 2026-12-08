"""Verify an sdist whose backend runs a build requirement's script from PATH builds."""

import unittest

import script_backend_pkg


class ScriptBackendTest(unittest.TestCase):
    def test_imports_built_package(self):
        self.assertEqual(script_backend_pkg.VALUE, 42)


if __name__ == "__main__":
    unittest.main()
