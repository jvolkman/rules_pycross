"""
A tool that adds packages to the Gazelle modules mapping from the site_paths that their install actions find.

`pycross_modules_mapping` builds the mapping in Starlark from the site_paths it knows during
analysis. It runs this tool only when a package reports its site_paths from the install action
instead. `get_module_name` and `build_modules_mapping` mirror `_get_module_name` and
`_build_modules_mapping` in `pycross/private/modules_mapping.bzl`: keep them in sync.
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path
from typing import Any

_IDENTIFIER = re.compile(r"[A-Za-z_][A-Za-z0-9_]*")


def _strip_extensions(module_name: str) -> str:
    for ext in (".pth", ".so", ".py", ".pyd"):
        if not module_name.endswith(ext):
            continue
        module_name = module_name[: -len(ext)]
        if ext in (".so", ".pyd"):
            dot_idx = module_name.find(".")
            if dot_idx > 0:
                tag = module_name[dot_idx + 1 :]
                if (
                    tag.startswith("cpython-")
                    or (tag.startswith("cp") and len(tag) > 2 and tag[2].isdigit())
                    or tag in ("abi3", "abi3t")
                    or tag.startswith(("abi3-", "abi3t-", "pypy"))
                ):
                    module_name = module_name[:dot_idx]
        break
    return module_name


def get_module_name(site_path: str) -> str | None:
    """Converts a site-packages path to a Python import name."""
    if not site_path:
        return None
    parts = site_path.split("/")
    parts[-1] = _strip_extensions(parts[-1])
    if parts[-1] == "__init__":
        parts = parts[:-1]
    if not parts or not all(_IDENTIFIER.fullmatch(part) for part in parts):
        return None
    return ".".join(parts)


def build_modules_mapping(exact_modules: dict[str, str], installed_site_paths: dict[str, list[str]]) -> dict[str, str]:
    """Builds the modules mapping.

    Args:
        exact_modules: Module name -> package, for the packages with exact site_paths. Submodules
            are not collapsed yet.
        installed_site_paths: Package -> the site_paths that its install action found.
    """
    mapping = dict(exact_modules)
    for pkg_name, site_paths in installed_site_paths.items():
        for site_path in site_paths:
            module_name = get_module_name(site_path)

            # Of the packages that provide a module, the one that sorts first owns it.
            if module_name and pkg_name <= mapping.get(module_name, pkg_name):
                mapping[module_name] = pkg_name

    simplified = {}
    for module_name, pkg_name in mapping.items():
        parts = module_name.split(".")
        if not any(mapping.get(".".join(parts[:i])) == pkg_name for i in range(1, len(parts))):
            simplified[module_name] = pkg_name
    return simplified


def main(args: Any) -> None:
    exact_modules = json.loads(args.exact_modules.read_text(encoding="utf-8"))
    installed_site_paths: dict[str, list[str]] = {}
    for pkg_name, site_paths_file in args.installed_site_paths:
        site_paths = json.loads(Path(site_paths_file).read_text(encoding="utf-8"))
        installed_site_paths.setdefault(pkg_name, []).extend(site_paths)

    mapping = build_modules_mapping(exact_modules, installed_site_paths)
    args.output.write_text(json.dumps(mapping, sort_keys=True, separators=(",", ":")), encoding="utf-8")


def _expand_param_files(argv: list[str]) -> list[str]:
    """Expand Bazel multiline `--params-file=<path>` arguments as UTF-8."""
    expanded: list[str] = []
    for arg in argv:
        if arg.startswith("--params-file="):
            with open(arg[len("--params-file=") :], encoding="utf-8", newline="\n") as f:
                content = f.read()
            expanded.extend(content.removesuffix("\n").split("\n") if content else [])
        else:
            expanded.append(arg)
    return expanded


def parse_flags(argv: list[str] | None = None) -> Any:
    parser = argparse.ArgumentParser(description="Build the Gazelle modules mapping.")

    parser.add_argument(
        "--exact-modules",
        type=Path,
        required=True,
        help="JSON file mapping module names to the packages with exact site_paths that provide them.",
    )

    parser.add_argument(
        "--installed-site-paths",
        action="append",
        nargs=2,
        metavar=("PACKAGE", "SITE_PATHS_FILE"),
        default=[],
        help="A package and the JSON file listing the site_paths that its install action found.",
    )

    parser.add_argument(
        "--output",
        type=Path,
        required=True,
        help="Path to write the modules mapping to.",
    )

    raw_argv = sys.argv[1:] if argv is None else argv
    return parser.parse_args(_expand_param_files(raw_argv))


if __name__ == "__main__":
    main(parse_flags())
