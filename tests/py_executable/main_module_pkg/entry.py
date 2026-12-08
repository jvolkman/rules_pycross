"""Entry module for pycross_py_test(main_module = ...)."""

import unittest

from tests.py_executable.mid_lib import load_values


class MainModuleTest(unittest.TestCase):
    def test_main_module_runs_with_planned_venv(self) -> None:
        vals = load_values()
        self.assertIs(vals["real_init"], True)
        self.assertEqual(vals["alpha"], "alpha")
        self.assertEqual(vals["beta"], "beta")


if __name__ == "__main__":
    unittest.main()
