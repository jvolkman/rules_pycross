"""Verify the modules mapping lists what wheels built by Bazel install, not a repo-time guess."""

import json
import os
import unittest


class BuiltModulesMappingTest(unittest.TestCase):
    def test_maps_installed_modules(self):
        with open(os.environ["MODULES_MAPPING"], encoding="utf-8") as f:
            mapping = json.load(f)
        self.assertEqual(
            mapping,
            {
                "legacy_setup_pkg": "legacy_setup_pkg",
                "misleading_pkg": "misleading_pkg",
            },
        )


if __name__ == "__main__":
    unittest.main()
