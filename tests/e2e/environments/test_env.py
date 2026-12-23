"""Verify pruned environment packages, sdist build, and omitted pins."""

import importlib.util
import unittest

import click
import greenlet
import regex


class EnvironmentsTest(unittest.TestCase):
    def test_declared_packages_import(self):
        self.assertTrue(hasattr(click, "command"))
        self.assertEqual(greenlet.__version__, "3.5.3")
        self.assertIsNotNone(regex.match(r"\p{L}+", "hello"))

    def test_marker_omitted_pins(self):
        self.assertIsNone(importlib.util.find_spec("colorama"))
        self.assertIsNone(importlib.util.find_spec("tomli"))


if __name__ == "__main__":
    unittest.main()
