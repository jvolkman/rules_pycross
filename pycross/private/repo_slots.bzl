"""Deterministic version-free fork slot naming for spoke target labels.

Assigns stable fork slots (`""` for single-version packages, `"s0"`, `"s1"`, ...
for multi-version/multi-source packages) so spoke target names (`:pkg`,
`:pkg_s0`, `:pkg_s1`, ...) stay version-free across routine version bumps.
"""

load("@pypackaging.bzl", "pypackaging")
load(":util.bzl", "base_package_key", "parse_package_key")

def _version_sort_key(version):
    if not version:
        return ()
    return pypackaging.version.parse(version).key

def assign_fork_slots(packages):
    """Assign a deterministic version-free fork slot to every key in `packages`.

    Packages with a single locked `(version, tag)` get slot `""` so common
    packages have clean target names (`:pkg`, `:wheel`, `:sdist`). Packages with
    multiple versions or multiple `~<tag>` sources get `"s0"`, `"s1"`, ...
    ordered by `(tag, parsed_version, base_key)` so routine version bumps
    preserve slot order. Extra keys (`name[extra]@version[~tag]`) inherit their
    base key's fork slot.

    Args:
        packages: Dict mapping package key -> resolved package dict.

    Returns:
        Dict mapping every package key in `packages` to its fork slot string
        (`""`, `"s0"`, `"s1"`, ...).
    """
    bases_by_name = {}  # canonical_name -> {base_key: (tag, version)}
    for pkg_key in packages.keys():
        parts = parse_package_key(pkg_key)
        canon_name = pypackaging.utils.canonicalize_name(parts.name)
        bkey = base_package_key(pkg_key)
        bases_by_name.setdefault(canon_name, {})[bkey] = (parts.tag, parts.version)

    slot_by_base = {}
    for _canon_name, base_map in bases_by_name.items():
        if len(base_map) == 1:
            slot_by_base[base_map.keys()[0]] = ""
            continue
        ordered = sorted(
            base_map.items(),
            key = lambda item: (item[1][0], _version_sort_key(item[1][1]), item[0]),
        )
        for idx, (bkey, _tv) in enumerate(ordered):
            slot_by_base[bkey] = "s{}".format(idx)

    return {
        pkg_key: slot_by_base[base_package_key(pkg_key)]
        for pkg_key in packages.keys()
    }
