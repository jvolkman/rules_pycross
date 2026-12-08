"""First-party py_library sitting between pycross_py_test and wheel libraries."""

import importlib


def load_values() -> dict[str, object]:
    ns = importlib.import_module("shared_ns")
    alpha = importlib.import_module("shared_ns.alpha.mod")
    beta = importlib.import_module("shared_ns.beta.mod")
    only_alpha = importlib.import_module("alpha_only.mod")
    return {
        "real_init": getattr(ns, "REAL_INIT", None),
        "alpha": alpha.VALUE,
        "beta": beta.VALUE,
        "only_alpha": only_alpha.VALUE,
    }
