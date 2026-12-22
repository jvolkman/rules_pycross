"""Rules for Gazelle modules mapping."""

load(":providers.bzl", "PycrossPackageInfo")
load(":util.bzl", "underscore_name")

def _is_valid_identifier(s):
    """Checks if a given string is a valid Python identifier.

    A valid identifier must start with a letter or an underscore, followed by
    zero or more letters, underscores, and digits.

    Args:
        s: The string to check.

    Returns:
        True if the string is a valid identifier, False otherwise.
    """
    if not s or not (s[0].isalpha() or s[0] == "_"):
        return False
    for c in s[1:].elems():
        if not (c.isalnum() or c == "_"):
            return False
    return True

def _strip_extensions(module_name):
    for ext in [".pth", ".so", ".py", ".pyd"]:
        if not module_name.endswith(ext):
            continue
        module_name = module_name[:-len(ext)]
        if ext in (".so", ".pyd"):
            dot_idx = module_name.find(".")
            if dot_idx > 0:
                tag = module_name[dot_idx + 1:]
                if (
                    tag.startswith("cpython-") or
                    (tag.startswith("cp") and len(tag) > 2 and tag[2].isdigit()) or
                    tag == "abi3" or
                    tag.startswith("abi3-") or
                    tag == "abi3t" or
                    tag.startswith("abi3t-") or
                    tag.startswith("pypy")
                ):
                    module_name = module_name[:dot_idx]
        break
    return module_name

def _get_module_name(tlp):
    """Converts a top-level path (from site_paths) to a Python import name."""
    if not tlp:
        return None
    parts = tlp.split("/")
    parts[-1] = _strip_extensions(parts[-1])
    if parts[-1] == "__init__":
        parts = parts[:-1]
    if not parts:
        return None
    for part in parts:
        if not _is_valid_identifier(part):
            return None
    return ".".join(parts)

def _claim_modules(pkg_infos):
    """Maps each module name in the site_paths of the packages to the package that owns it."""
    mapping = {}

    # Sort by normalized package name and use first-wins so shared module names
    # (e.g. sibling wheels both shipping a namespace __init__.py) resolve
    # deterministically regardless of deps/select ordering, preferring the shorter
    # canonical base name (e.g. "foo" over "foo_runtime").
    for pkg_info in sorted(pkg_infos, key = lambda p: underscore_name(p.package_name)):
        pkg_name = underscore_name(pkg_info.package_name)
        for tlp in pkg_info.site_paths:
            module_name = _get_module_name(tlp)
            if not module_name:
                continue
            if module_name not in mapping:
                mapping[module_name] = pkg_name
    return mapping

def _collapse_submodules(mapping):
    """Drops each module name that has a parent module in the same package."""
    simplified = {}
    for module_name, pkg_name in mapping.items():
        parts = module_name.split(".")
        has_same_pkg_ancestor = False
        for i in range(1, len(parts)):
            if mapping.get(".".join(parts[:i])) == pkg_name:
                has_same_pkg_ancestor = True
                break
        if not has_same_pkg_ancestor:
            simplified[module_name] = pkg_name

    return simplified

def _build_modules_mapping(pkg_infos):
    return _collapse_submodules(_claim_modules(pkg_infos))

def _pycross_modules_mapping_impl(ctx):
    pkg_infos = [
        dep[PycrossPackageInfo]
        for dep in ctx.attr.deps
        if PycrossPackageInfo in dep
    ]
    out = ctx.actions.declare_file(ctx.attr.name + ".json")

    # A package whose site_paths are not exact reports the paths that its
    # install action finds. Only an action can read those, so run one only when
    # there is such a package.
    exact = []
    installed = {}
    for pkg_info in pkg_infos:
        site_paths_file = getattr(pkg_info, "installed_site_paths", None)
        if site_paths_file:
            installed[site_paths_file] = underscore_name(pkg_info.package_name)
        else:
            exact.append(pkg_info)
    if not installed:
        ctx.actions.write(out, json.encode(_build_modules_mapping(pkg_infos)))
        return DefaultInfo(files = depset([out]))

    exact_modules = ctx.actions.declare_file(ctx.attr.name + ".exact.json")
    ctx.actions.write(exact_modules, json.encode(_claim_modules(exact)))

    args = ctx.actions.args().set_param_file_format("multiline").use_param_file("--params-file=%s")
    args.add("--exact-modules", exact_modules)
    for site_paths_file, pkg_name in installed.items():
        args.add("--installed-site-paths", pkg_name)
        args.add(site_paths_file)
    args.add("--output", out)
    ctx.actions.run(
        inputs = [exact_modules] + installed.keys(),
        outputs = [out],
        executable = ctx.executable._tool,
        mnemonic = "PycrossModulesMapping",
        execution_requirements = {"supports-path-mapping": "1"},
        arguments = [args],
        progress_message = "Building modules mapping %{label}",
    )
    return DefaultInfo(files = depset([out]))

# Visible for testing
get_module_name_for_testing = _get_module_name
build_modules_mapping_for_testing = _build_modules_mapping

pycross_modules_mapping = rule(
    implementation = _pycross_modules_mapping_impl,
    doc = """
    Generates a modules_mapping.json file mapping top-level Python import paths to package names.
    This is intended to be used with rules_python_gazelle_plugin to resolve third-party imports.

    The mapping comes from the `site_paths` of each package. Where those are not exact (a package
    built from an sdist or by a `build_target`, with no `site_paths` annotation), it reads the paths
    that the install action finds instead, so building this target builds that package.
    """,
    attrs = {
        "deps": attr.label_list(
            doc = "A list of package targets. Targets providing PycrossPackageInfo will be included in the mapping; others are silently skipped.",
        ),
        "_tool": attr.label(
            default = Label("//pycross/private/tools:modules_mapping"),
            cfg = "exec",
            executable = True,
        ),
    },
)
