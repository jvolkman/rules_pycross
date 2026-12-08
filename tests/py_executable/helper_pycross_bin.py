"""Helper pycross_py_binary invoked as a subprocess from py_executable_test."""

import json
import os
import site
import sys

from tests.py_executable.mid_lib import load_values


def main() -> None:
    allowed = {os.path.realpath(p) for p in site.getsitepackages()}
    base_real = os.path.realpath(sys.base_prefix)
    unexpected = [
        p
        for p in sys.path
        if (p.endswith("/site-packages") or p.endswith("\\site-packages"))
        and os.path.realpath(p) not in allowed
        and not os.path.realpath(p).startswith(base_real + os.sep)
    ]
    payload = {
        "values": load_values(),
        "args": sys.argv[1:],
        "in_venv": sys.prefix != sys.base_prefix,
        "debug": __debug__,
        "unexpected_site_packages": unexpected,
    }
    print(json.dumps(payload))


if __name__ == "__main__":
    main()
