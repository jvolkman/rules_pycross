"""Helper stock rules_python py_binary passed in `data` of pycross_py_test."""

import importlib
import json


def main() -> None:
    only_alpha = importlib.import_module("alpha_only.mod")
    print(json.dumps({"only_alpha": only_alpha.VALUE}))


if __name__ == "__main__":
    main()
