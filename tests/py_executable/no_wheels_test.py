"""Execution test for pycross_py_test with zero wheel dependencies."""

import unittest


class NoWheelsTest(unittest.TestCase):
    def test_runs_cleanly_without_wheel_plan(self) -> None:
        self.assertEqual(2 + 2, 4)


if __name__ == "__main__":
    unittest.main()
