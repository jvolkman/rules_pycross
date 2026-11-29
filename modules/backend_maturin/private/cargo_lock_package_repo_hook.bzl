"""Package repo hook for cargo lock generating backends (e.g. maturin, setuptools-rust).

Generates a _cargo/ sub-directory in each overridden package's spoke repo with
pycross_generate_cargo_lock targets for each locked version of that package.
Targets are versioned (e.g., _cargo:jiter@0.5.0) to handle multiple
versions of the same package; the spoke aliases them to version-free targets
for thin repos.
"""

load("@rules_pycross//pycross:backend.bzl", "merge_backend_overrides")

# Resolve at load time so str() gives the canonical label form.
_GENERATE_CARGO_LOCK_BZL = str(Label("@rules_pycross_backend_maturin//rules:generate_cargo_lock.bzl"))
_CARGO_OVERRIDE_KEY = "_cargo"

def cargo_lock_package_repo_hook(packages_info, override_packages):
    """Generate _cargo/ directory with cargo lock generation targets.

    Args:
        packages_info: dict of normalized_name -> {"versions": [struct(version, package_key, has_sdist)]}.
            Contains the package(s) in the spoke repo being generated.
        override_packages: dict of pkg_name -> dict of backend_attrs.
            Only packages that have overrides.

    Returns:
        A list of structs with dir and files fields.
    """

    if not override_packages:
        return []

    scoped_overrides = {key: {_CARGO_OVERRIDE_KEY: attrs} for key, attrs in override_packages.items()}

    lines = [
        'load("{}", "pycross_generate_cargo_lock")'.format(_GENERATE_CARGO_LOCK_BZL),
        'package(default_visibility = ["//visibility:public"])',
        "",
    ]

    has_targets = False
    for pkg_name in sorted(packages_info.keys()):
        pkg_info = packages_info[pkg_name]
        for version_info in pkg_info["versions"]:
            if not version_info.has_sdist:
                continue

            versioned_name = "{}@{}".format(pkg_name, version_info.version)
            target_name = getattr(version_info, "package_key", "") or versioned_name
            merged = merge_backend_overrides(scoped_overrides, pkg_name, version_info.version)
            if _CARGO_OVERRIDE_KEY not in merged:
                continue
            attrs = merged[_CARGO_OVERRIDE_KEY]

            lines.append("pycross_generate_cargo_lock(")
            lines.append('    name = "%s",' % target_name)
            lines.append('    sdist = "//_sdist:%s",' % target_name)

            cargo_lock_json = attrs.get("cargo_lock")
            if cargo_lock_json:
                cargo_lock_label = json.decode(cargo_lock_json)
                lbl = Label(cargo_lock_label)
                output_path = lbl.package + "/" + lbl.name if lbl.package else lbl.name
                lines.append('    output = "%s",' % output_path)

            lines.append(")")
            lines.append("")
            has_targets = True

    if not has_targets:
        return []

    return [struct(
        dir = "_cargo",
        files = {"BUILD.bazel": "\n".join(lines)},
    )]
