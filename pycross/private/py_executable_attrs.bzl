"""Exported rule schemas used by `pycross_py_binary` and `pycross_py_test` symbolic macros.

Bazel finalizes a Starlark `rule()`'s `RuleClass` when its defining `.bzl` file
finishes loading, so rules passed to `macro(inherit_attrs = ...)` must be loaded
from another `.bzl` file.
"""

load("@rules_python//python/api:executables.bzl", "executables")

py_binary_attr_schema = executables.py_binary_rule_builder().build()
py_test_attr_schema_test = executables.py_test_rule_builder().build()
