"""Shared factory for creating per-format lock module extensions.

Each per-format extension (uv, pdm, poetry, pylock) follows the same pattern:
  1. Collect workspace/repo/package tags
  2. Process workspaces (discover members, register repos)
  3. Run translators + resolver inline
  4. Call create_repos()

This factory eliminates the boilerplate, similar to make_override_extension()
for backend extensions.
"""

load("@bazel_features//:features.bzl", "bazel_features")
load("@pypackaging.bzl", "pypackaging")
load(
    "@rules_pycross_internal_config//:defaults.bzl",
    _default_glibc_version = "glibc_version",
    _default_macos_version = "macos_version",
    _default_musl_version = "musl_version",
)
load(
    ":lock_common.bzl",
    "process_workspaces",
    "validate_transition_attrs",
)
load(":lock_repo_creation.bzl", "create_repos")
load(":lock_resolver.bzl", "PASSTHROUGH_PACKAGE_ATTRS", "resolve_workspace")
load(":pep508_marker_values.bzl", "PLATFORMS_CPU", "PLATFORMS_OS")
load(":util.bzl", "canonicalize_package_key", "parse_flag_arg", "parse_package_key")

# Shared attrs for workspace tags.
WORKSPACE_COMMON_ATTRS = dict(
    name = attr.string(
        doc = "Workspace name. Used to link members to this workspace.",
        mandatory = True,
    ),
    lock_file = attr.label(
        doc = "The shared lock file for the workspace.",
        allow_single_file = True,
        mandatory = True,
    ),
    local_wheels = attr.label_list(
        doc = "A list of local .whl files to consider when processing lock files.",
    ),
    pypi_indexes = attr.string_list(
        doc = "Simple Repository API (PEP 503/691) index URLs, e.g. `https://pypi.org/simple`. Lock entries without " +
              "a download URL or per-package index are looked up in each index in order. Defaults to PyPI.",
    ),
    extra_project_files = attr.label_list(
        doc = "Optional list of extra pyproject.toml files to consider.",
    ),
)

# Shared attrs for member override project tags (within workspace).
REPO_ATTRS = dict(
    workspace = attr.string(
        doc = "Name of the workspace this member belongs to.",
        mandatory = True,
    ),
    projects = attr.string_list(
        doc = "A list of project names to include. Use ['*'] to include all discovered projects.",
    ),
    name = attr.string(
        doc = "Override the repo name.",
    ),
    dependency_groups = attr.string_list(
        doc = "A list of target groups to include. E.g. ['default', 'group:foo', '*']. Use 'transitive' to generate aliases for transitively-reachable packages. Defaults to ['default'].",
        default = ["default"],
    ),
)

# Transition attrs for repo tags.
TRANSITION_ATTRS = dict(
    constraint_values = attr.label_list(
        doc = "A list of constraint values to apply to the generated platform.",
    ),
    flags = attr.string_list(
        doc = (
            "Flags applied to this repo's targets via a transition, written like the command line: " +
            "`--<flag>[=<value>]` (a missing value means `True`), e.g. `--@repo//_variants:extra_x=True` " +
            "or `--compilation_mode=opt`. Repeat an entry to pass multiple values to a list setting; " +
            "each entry is one element (no comma splitting). `@repo` labels must be visible to " +
            "rules_pycross (e.g. repos from this extension); use `settings` for other build settings."
        ),
    ),
    settings = attr.label_keyed_string_dict(
        doc = (
            "Build settings applied to this repo's targets via a transition, as `{label: value}`. " +
            "Labels resolve relative to the declaring module. List settings split the value on commas. " +
            "Use `flags` for built-in options."
        ),
    ),
    platform = attr.label(
        doc = "An existing platform target to use directly.",
    ),
)

# Attrs for the package tag.
PACKAGE_ATTRS = dict(
    name = attr.string(
        doc = "The package key (name or name@version). Can be '*' to apply to all packages in the workspace.",
        mandatory = True,
    ),
    source = attr.string(
        default = "",
        doc = (
            "Optional lockfile source value (e.g. index or git URL) to disambiguate when multiple " +
            "packages share the same name@version. Use '*' to apply to all sources of that name@version."
        ),
    ),
    workspace = attr.string(
        doc = "The workspace name (optional if inferable).",
    ),
    build_backend = attr.string(
        doc = (
            "An explicit pycross build rule name to use for this package (e.g. 'maturin_build'), " +
            "overriding the rule auto-selected from pyproject.toml's build-backend. " +
            "The sdist's declared PEP 517 backend is still invoked, and its build-system.requires " +
            "are still added as build dependencies."
        ),
    ),
    build_target = attr.label(
        doc = "An optional override build target to use when building from source.",
    ),
    build_mode = attr.string(
        doc = (
            "How to choose between pre-built wheels and building from source. " +
            "`auto` (the default): use a matching wheel if there is one, otherwise build the sdist. " +
            "`always`: always build from source. " +
            "`never`: never build the sdist; fail if no wheel matches (a `build_target` is still used). " +
            "Unset (`\"\"`) inherits from the `*` entry, then project defaults (such as `[tool.uv]` " +
            "`no-binary` / `no-binary-package` / `no-build` / `no-build-package`), then `auto`."
        ),
        values = ["", "auto", "always", "never"],
        default = "",
    ),
    extra_build_tools = attr.string_list(
        doc = "A list of additional package keys to use when building this package from source.",
    ),
    build_tools_repo = attr.string(
        doc = "Optional repo to use for resolving sdist build dependencies for this package.",
    ),
    ignore_dependencies = attr.string_list(
        doc = "A list of package keys to drop from this package's declared dependencies.",
    ),
    extra_dependencies = attr.string_list(
        doc = "A list of package keys to add to this package's runtime dependencies.",
    ),
    install_exclude_globs = attr.string_list(
        doc = "A list of globs for files to exclude during installation.",
    ),
    post_install_patches = attr.label_list(
        doc = (
            "Deprecated shorthand for `<fmt>.wheel(package = ..., match = \"*\", patches = ...)`. " +
            "Patches matching wheels directly (with updated `.dist-info/RECORD`) rather than mutating " +
            "extracted `site-packages/` after installation."
        ),
        allow_files = True,
    ),
    pre_build_patches = attr.label_list(
        doc = "A list of patches to apply to the sdist source tree before building.",
        allow_files = True,
    ),
    site_hooks = attr.string_list(
        doc = "A list of Python code snippets to execute on interpreter startup during builds.",
    ),
    site_paths = attr.string_list(
        doc = "Override the auto-detected top-level importable paths.",
    ),
    bin_paths = attr.string_list(
        doc = "Override the auto-detected bin paths.",
    ),
    data_paths = attr.string_list(
        doc = "Override the auto-detected data paths.",
    ),
    include_paths = attr.string_list(
        doc = "Override the auto-detected include paths.",
    ),
    wheel_library_tags = attr.string_list(
        doc = "Optional tags to apply to the generated pycross_wheel_library target.",
    ),
    precompile = attr.string(
        default = "",
        values = ["", "auto", "enabled", "disabled"],
        doc = "Whether to precompile `.pyc` files when installing this package's wheel (`\"auto\"`, `\"enabled\"`, or `\"disabled\"`). `\"auto\"` follows the `--@rules_python//python/config_settings:precompile` flag. Defaults to inheriting from `*` if set, or `\"auto\"`.",
    ),
)

# Attrs for the wheel tag.
WHEEL_ATTRS = dict(
    package = attr.string(
        doc = "The package key (`name` or `name@version`) whose wheel(s) to customize.",
        mandatory = True,
    ),
    match = attr.string(
        default = "*",
        doc = (
            "Case-sensitive `fnmatch` glob matched against the wheel filename " +
            "(e.g. `\"*manylinux*\"`, `\"*win_amd64*\"`). Defaults to `\"*\"` (all wheels of the package, " +
            "including prebuilt, local, sdist-built, and `build_target` wheels)."
        ),
    ),
    source = attr.string(
        default = "",
        doc = (
            "Optional lockfile source value (e.g. index or git URL) to disambiguate when multiple " +
            "packages share the same `name@version`. Use `\"*\"` to apply to all sources of that `name@version`."
        ),
    ),
    workspace = attr.string(
        doc = (
            "The workspace name (optional if the declaring module defines one workspace). " +
            "Use `\"*\"` to apply across all workspaces declared by this module."
        ),
    ),
    patches = attr.label_list(
        doc = (
            "Unified diff patches applied to matching wheel archives (relative to wheel archive root). " +
            "Prebuilt and local wheels are patched before inspection and `.dist-info/RECORD` is regenerated; " +
            "sdist-built and `build_target` wheels are patched in a separate action without invalidating sdist compilation."
        ),
        allow_files = True,
    ),
    exclude_globs = attr.string_list(
        doc = "Globs of files inside matching wheels to exclude during installation.",
    ),
    site_paths = attr.string_list(
        doc = "Override auto-detected top-level site-packages paths for matching wheels.",
    ),
    bin_paths = attr.string_list(
        doc = "Override auto-detected bin paths for matching wheels.",
    ),
    data_paths = attr.string_list(
        doc = "Override auto-detected data paths for matching wheels.",
    ),
    include_paths = attr.string_list(
        doc = "Override auto-detected include paths for matching wheels.",
    ),
)

# Attrs for the environment tag.
ENVIRONMENT_ATTRS = dict(
    workspace = attr.string(
        doc = (
            "The workspace name (optional if the declaring module defines one workspace). " +
            "Use `\"*\"` to apply across all workspaces declared by this module."
        ),
    ),
    os = attr.string(
        mandatory = True,
        doc = "Target `@platforms//os` constraint name (e.g. `\"linux\"`, `\"osx\"`, `\"windows\"`).",
    ),
    cpu = attr.string(
        mandatory = True,
        doc = "Target `@platforms//cpu` constraint name (e.g. `\"x86_64\"`, `\"aarch64\"`).",
    ),
    python_versions = attr.string_list(
        mandatory = True,
        doc = (
            "Non-empty list of Python versions (e.g. `[\"3.12\"]` or `[\"3.12.8\"]`) supported on " +
            "this environment. `X.Y` covers final `X.Y.0+` releases; pass the full string (e.g. " +
            "`\"3.15.0a3\"`) when matching prerelease `python_full_version` markers."
        ),
    ),
    libc = attr.string(
        default = "",
        values = ["", "glibc", "musl", "none"],
        doc = (
            "Linux C library (`\"glibc\"`, `\"musl\"`, or `\"none\"` for bare `linux_<arch>` tags). " +
            "Defaults to `\"glibc\"` when `os = \"linux\"`; invalid on other operating systems."
        ),
    ),
    glibc_version = attr.string(
        default = "",
        doc = (
            "Target glibc version (`\"2.X\"`) when `os = \"linux\"` and `libc = \"glibc\"`. " +
            "Defaults to the value configured in `pycross.configure_toolchains()`."
        ),
    ),
    musl_version = attr.string(
        default = "",
        doc = (
            "Target musl version (`\"X.Y\"`) when `os = \"linux\"` and `libc = \"musl\"`. " +
            "Defaults to the value configured in `pycross.configure_toolchains()`."
        ),
    ),
    macos_version = attr.string(
        default = "",
        doc = (
            "Target macOS version (`\"X.Y\"`) when `os = \"osx\"`. " +
            "Defaults to the value configured in `pycross.configure_toolchains()`."
        ),
    ),
    freethreaded = attr.bool(
        default = False,
        doc = "Whether the target interpreter is free-threaded (CPython only, selecting `cpXYt` ABIs).",
    ),
    implementation = attr.string(
        default = "cpython",
        values = ["cpython", "pypy"],
        doc = "Target Python implementation (`\"cpython\"` or `\"pypy\"`).",
    ),
)

_PLATFORMS_OS_SET = {v: True for v in PLATFORMS_OS}
_PLATFORMS_CPU_SET = {v: True for v in PLATFORMS_CPU}
_OS_ALIASES = {"darwin": "osx", "macos": "osx", "win32": "windows"}
_CPU_ALIASES = {"amd64": "x86_64", "arm": "aarch32", "arm64": "aarch64", "x64": "x86_64"}

_WHEEL_PATH_ATTRS = ("site_paths", "bin_paths", "data_paths", "include_paths")

_DEP_PACKAGE_ATTRS = ("extra_build_tools", "ignore_dependencies", "extra_dependencies")

def _package_tag_to_dict(tag):
    """Convert a raw package() tag into a sparse annotation dict, omitting unset/falsy defaults."""
    data = {}
    for field, (_, mode) in PASSTHROUGH_PACKAGE_ATTRS.items():
        val = getattr(tag, field, None)
        if not val:
            continue
        if mode == "label":
            data[field] = str(val)
        elif mode == "label_list":
            data[field] = [str(v) for v in val]
        else:
            data[field] = val
    for field in _DEP_PACKAGE_ATTRS:
        val = getattr(tag, field, None)
        if val:
            data[field] = val
    return data

package_tag_to_dict_for_testing = _package_tag_to_dict

def _normalize_flag(flag, is_root):
    """Validate a `--<flag>[=<value>]` repo flag and make its label resolve from the generated repo.

    Bare names (`--compilation_mode=opt`) become `//command_line_option:<name>`.
    In the root module, main-repo-relative labels (`//pkg:x`, `:x`) become
    canonical `@@//` labels; flag labels are otherwise resolved from inside the
    generated repo.
    """
    parsed = parse_flag_arg(flag)
    name = parsed.label
    if not name.startswith(("@", "/", ":")):
        name = "//command_line_option:" + name
    elif is_root and name.startswith(":"):
        name = "@@//" + name
    elif is_root and name.startswith("//") and not name.startswith("//command_line_option:"):
        name = "@@" + name
    if name == "//command_line_option:platforms":
        fail("Invalid repo flag {}: use 'platform' or 'constraint_values' instead".format(repr(flag)))

    # Expand package-default target shorthand (e.g. `@repo//_variants` ->
    # `@repo//_variants:_variants`) so duplicate checks and transition inputs
    # treat shorthand and explicit target syntax identically.
    _, slash_sep, pkg = name.partition("//")
    if slash_sep and ":" not in pkg:
        leaf = pkg.rpartition("/")[2]
        if leaf:
            name = name + ":" + leaf
    return "--" + name + ("=" + parsed.value if parsed.has_value else "")

def _canonicalize_package_tag_name(name):
    """Canonicalize a package() tag name ('*', 'name', 'name[extra]', 'name@ver', 'name[extra]@ver')."""
    return canonicalize_package_key(name, allow_wildcard = True).canonical

def _normalize_settings(settings, flags):
    """Stringify `settings` labels, rejecting built-in options and settings also set in `flags`."""
    flag_labels = {}
    for f in flags:
        flag_label = parse_flag_arg(f).label
        if flag_label.startswith("@"):
            flag_labels[Label(flag_label)] = True
    result = {}
    for label, value in settings.items():
        if label.package == "command_line_option":
            fail("repo settings key {} is a built-in option; use flags = [\"--{}=...\"] instead".format(label, label.name))
        if label in flag_labels:
            fail("Build setting {} is set in both flags and settings".format(label))
        result[str(label)] = value
    return result

canonicalize_package_tag_name_for_testing = _canonicalize_package_tag_name

def _collect_package_and_wheel_tags(modules, module_workspaces, workspaces):
    """Collect and validate `package` and `wheel` tags across modules.

    Desugars `package(..., post_install_patches = [...])` directly into a
    `wheel` rule with `match = "*"` so every wheel source (prebuilt, local,
    sdist-built, and `build_target`) shares one patching pipeline.
    """
    workspace_packages = {}
    workspace_wheel_rules = {}
    wildcard_rules = []
    rule_seq = 0

    for module in modules:
        workspaces_in_module = module_workspaces[module.name]

        for tag in getattr(module.tags, "package", []):
            ws_name = tag.workspace
            if not ws_name:
                if len(workspaces_in_module) != 1:
                    fail("package '{}' must specify workspace (module defines workspaces: {})".format(
                        tag.name,
                        ", ".join(workspaces_in_module) if workspaces_in_module else "none",
                    ))
                ws_name = workspaces_in_module[0]

            if ws_name not in workspaces_in_module:
                fail("package '{}': workspace '{}' not declared by this module".format(tag.name, ws_name))

            if ws_name not in workspaces:
                fail("Package override specifies workspace '{}' which does not exist".format(ws_name))

            source = getattr(tag, "source", "")
            pkg_key = _canonicalize_package_tag_name(tag.name)
            if pkg_key == "*" and source:
                fail("package '*' cannot specify 'source' in workspace '{}'".format(ws_name))
            ann_key = (pkg_key, source) if source else pkg_key
            ws_pkgs = workspace_packages.setdefault(ws_name, {})
            if ann_key in ws_pkgs:
                if source:
                    fail("Multiple package entries for package '{}' (source '{}') in workspace '{}'".format(tag.name, source, ws_name))
                fail("Multiple package entries for package '{}' in workspace '{}'".format(tag.name, ws_name))
            ws_pkgs[ann_key] = _package_tag_to_dict(tag)

            post_patches = getattr(tag, "post_install_patches", [])
            if post_patches:
                if pkg_key == "*":
                    fail(
                        ("package '*' cannot specify 'post_install_patches' in workspace '{}'; " +
                         "use wheel(package = ..., patches = [...]) on specific packages instead").format(ws_name),
                    )
                if parse_package_key(pkg_key).extra:
                    fail("package '{}' cannot specify 'post_install_patches' on an extra; target the base package instead".format(tag.name))
                rule_id = "pkg_post_install_{}".format(rule_seq)
                rule_seq += 1
                workspace_wheel_rules.setdefault(ws_name, []).append({
                    "id": rule_id,
                    "package": pkg_key,
                    "source": source,
                    "match": "*",
                    "patches": [str(p) for p in post_patches],
                    "allow_missing_package": False,
                    "allow_zero_match": False,
                    "origin": "package(name = {}, post_install_patches = ...)".format(repr(tag.name)),
                })

        for tag in getattr(module.tags, "wheel", []):
            ws_name = getattr(tag, "workspace", "")
            target_workspaces, is_wildcard_ws = _resolve_tag_workspaces(
                "wheel '{}'".format(tag.package),
                ws_name,
                workspaces_in_module,
                workspaces,
                module.name,
            )

            parsed_pkg = canonicalize_package_key(tag.package, allow_wildcard = True)
            if parsed_pkg.canonical == "*":
                fail(
                    "wheel() does not support package = '*'; specify a package name " +
                    "(use package(name = '*', install_exclude_globs = [...]) for workspace-wide excludes)",
                )
            if parsed_pkg.extra:
                fail("wheel '{}' cannot specify an extra '[{}]'; target the base package instead".format(
                    tag.package,
                    parsed_pkg.extra,
                ))

            match_glob = getattr(tag, "match", "*")
            if not match_glob:
                fail("wheel '{}': 'match' must be non-empty".format(tag.package))

            patches = [str(p) for p in getattr(tag, "patches", [])]
            exclude_globs = list(getattr(tag, "exclude_globs", []))
            path_overrides = {}
            for attr_name in _WHEEL_PATH_ATTRS:
                val = getattr(tag, attr_name, [])
                if val:
                    path_overrides[attr_name] = list(val)

            if not patches and not exclude_globs and not path_overrides:
                fail(
                    ("wheel '{}' must set at least one of patches, exclude_globs, " +
                     "site_paths, bin_paths, data_paths, or include_paths").format(tag.package),
                )

            source = getattr(tag, "source", "")
            rule_id = "wheel_{}".format(rule_seq)
            rule_seq += 1
            rule = {
                "id": rule_id,
                "package": parsed_pkg.canonical,
                "source": source,
                "match": match_glob,
                "patches": patches,
                "exclude_globs": exclude_globs,
                "allow_missing_package": is_wildcard_ws,
                "allow_zero_match": is_wildcard_ws,
                "origin": "wheel(package = {})".format(repr(tag.package)),
            }
            for attr_name, val in path_overrides.items():
                rule[attr_name] = val

            for target_ws in target_workspaces:
                workspace_wheel_rules.setdefault(target_ws, []).append(rule)

            if is_wildcard_ws:
                wildcard_rules.append(struct(
                    id = rule_id,
                    package = tag.package,
                    source = source,
                    match = match_glob,
                    module = module.name,
                    workspaces = target_workspaces,
                    path_override_attrs = sorted(path_overrides.keys()),
                ))

    return struct(
        workspace_packages = workspace_packages,
        workspace_wheel_rules = workspace_wheel_rules,
        wildcard_rules = wildcard_rules,
    )

def _validate_wildcard_wheel_rules(wildcard_rules, wheel_rule_matches):
    """Verify every `workspace = '*'` wheel rule matched at least once in its declaring module."""
    for meta in wildcard_rules:
        stats = wheel_rule_matches.get(meta.id)
        if not stats or not stats.get("matched_packages"):
            src_detail = " (source = '{}')".format(meta.source) if meta.source else ""
            fail("wheel '{}'{src} (workspace = '*') matches no packages in any workspace of module '{}' (checked: {})".format(
                meta.package,
                meta.module,
                ", ".join(meta.workspaces),
                src = src_detail,
            ))
        if not stats.get("matched_wheels") and not stats.get("matched_sdist"):
            avail = sorted({w: True for w in stats.get("available_wheels", [])}.keys())
            fail("wheel '{}' with match = '{}' (workspace = '*') matched no wheels in any workspace of module '{}' (available wheels: {})".format(
                meta.package,
                meta.match,
                meta.module,
                ", ".join(avail) if avail else "<none>",
            ))
        if meta.path_override_attrs and meta.match != "*" and not stats.get("matched_wheels"):
            fail(
                ("wheel '{}' (workspace = '*') sets {} with non-wildcard match '{}' and matched no " +
                 "prebuilt wheels in any workspace of module '{}'; path overrides cannot be evaluated " +
                 "conditionally at analysis time for sdist/build_target wheels (use match = '*' or package() instead)").format(
                    meta.package,
                    ", ".join(meta.path_override_attrs),
                    meta.match,
                    meta.module,
                ),
            )

def _resolve_tag_workspaces(tag_desc, ws_name, workspaces_in_module, workspaces, module_name):
    """Resolve `workspace` (empty, explicit, or `'*'`) for a module-scoped extension tag."""
    if not ws_name:
        if len(workspaces_in_module) != 1:
            fail("{} must specify workspace (module defines workspaces: {})".format(
                tag_desc,
                ", ".join(workspaces_in_module) if workspaces_in_module else "none",
            ))
        return [workspaces_in_module[0]], False
    if ws_name == "*":
        if not workspaces_in_module:
            fail("{} with workspace = '*' requires at least one workspace declared by this module".format(tag_desc))
        target_workspaces = [w for w in workspaces_in_module if w in workspaces]
        if not target_workspaces:
            fail("{} with workspace = '*' matched no active workspaces in module '{}'".format(tag_desc, module_name))
        return target_workspaces, True
    if ws_name not in workspaces_in_module:
        fail("{}: workspace '{}' not declared by this module".format(tag_desc, ws_name))
    if ws_name not in workspaces:
        fail("{} specifies workspace '{}' which does not exist".format(tag_desc, ws_name))
    return [ws_name], False

def _validate_major_minor(tag_desc, attr_name, value, required_major = None):
    parts = value.split(".")
    if len(parts) != 2 or not parts[0].isdigit() or not parts[1].isdigit():
        expected = "'{}.X'".format(required_major) if required_major else "'X.Y'"
        fail("{}: invalid {} {} (expected {})".format(tag_desc, attr_name, repr(value), expected))
    if required_major != None and parts[0] != required_major:
        fail("{}: invalid {} {} (expected '{}.X')".format(tag_desc, attr_name, repr(value), required_major))

def _collect_environment_tags(
        modules,
        module_workspaces,
        workspaces,
        default_glibc = _default_glibc_version,
        default_musl = _default_musl_version,
        default_macos = _default_macos_version):
    """Collect, validate, and expand `environment` tags into concrete per-workspace env dicts."""
    workspace_envs = {}
    seen_per_ws = {}

    for module in modules:
        workspaces_in_module = module_workspaces[module.name]
        for tag in getattr(module.tags, "environment", []):
            os_name = tag.os
            cpu = tag.cpu
            tag_desc = "environment(os = {}, cpu = {})".format(repr(os_name), repr(cpu))

            if os_name not in _PLATFORMS_OS_SET:
                hint = _OS_ALIASES.get(os_name.lower())
                if hint:
                    fail("{}: unknown os {} (use @platforms name {})".format(tag_desc, repr(os_name), repr(hint)))
                fail("{}: unknown os {} (expected one of: {})".format(tag_desc, repr(os_name), ", ".join(PLATFORMS_OS)))

            if cpu not in _PLATFORMS_CPU_SET:
                hint = _CPU_ALIASES.get(cpu.lower())
                if hint:
                    fail("{}: unknown cpu {} (use @platforms name {})".format(tag_desc, repr(cpu), repr(hint)))
                fail("{}: unknown cpu {} (expected one of: {})".format(tag_desc, repr(cpu), ", ".join(PLATFORMS_CPU)))

            py_versions = list(tag.python_versions)
            if not py_versions:
                fail("{}: python_versions must be non-empty (e.g. ['3.12'])".format(tag_desc))
            for py in py_versions:
                parts = py.split(".")
                parsed_py = pypackaging.version.try_parse(py) if py == py.strip() else None
                has_leading_zero = any([len(p) > 1 and p.startswith("0") for p in parts[:2]])
                if (
                    parsed_py == None or
                    parsed_py.epoch != 0 or
                    len(parsed_py.release) < 2 or
                    len(parts) < 2 or
                    not parts[0].isdigit() or
                    not parts[1].isdigit() or
                    has_leading_zero
                ):
                    fail("{}: invalid python_versions entry {} (expected 'X.Y' or 'X.Y.Z')".format(tag_desc, repr(py)))

            impl = getattr(tag, "implementation", "cpython") or "cpython"
            freethreaded = bool(getattr(tag, "freethreaded", False))
            if freethreaded and impl != "cpython":
                fail("{}: freethreaded = True is only supported when implementation = 'cpython'".format(tag_desc))

            raw_libc = getattr(tag, "libc", "") or ""
            raw_glibc = getattr(tag, "glibc_version", "") or ""
            raw_musl = getattr(tag, "musl_version", "") or ""
            raw_macos = getattr(tag, "macos_version", "") or ""
            eff_libc = ""
            eff_glibc = ""
            eff_musl = ""
            eff_macos = ""

            if os_name == "linux":
                if raw_macos:
                    fail("{}: macos_version is only valid when os = 'osx'".format(tag_desc))
                eff_libc = raw_libc or "glibc"
                if eff_libc == "glibc":
                    if raw_musl:
                        fail("{}: musl_version is only valid when libc = 'musl'".format(tag_desc))
                    eff_glibc = raw_glibc or default_glibc
                    _validate_major_minor(tag_desc, "glibc_version", eff_glibc, required_major = "2")
                elif eff_libc == "musl":
                    if raw_glibc:
                        fail("{}: glibc_version is only valid when libc = 'glibc'".format(tag_desc))
                    eff_musl = raw_musl or default_musl
                    _validate_major_minor(tag_desc, "musl_version", eff_musl)
                elif eff_libc == "none":
                    if raw_glibc or raw_musl:
                        fail("{}: glibc_version and musl_version cannot be set when libc = 'none'".format(tag_desc))
            else:
                if raw_libc or raw_glibc or raw_musl:
                    fail("{}: libc, glibc_version, and musl_version are only valid when os = 'linux'".format(tag_desc))
                if os_name == "osx":
                    eff_macos = raw_macos or default_macos
                    _validate_major_minor(tag_desc, "macos_version", eff_macos)
                elif raw_macos:
                    fail("{}: macos_version is only valid when os = 'osx'".format(tag_desc))

            target_workspaces, _ = _resolve_tag_workspaces(
                tag_desc,
                getattr(tag, "workspace", ""),
                workspaces_in_module,
                workspaces,
                module.name,
            )

            for py in py_versions:
                env_dict = {
                    "os": os_name,
                    "cpu": cpu,
                    "python_version": py,
                    "implementation": impl,
                    "libc": eff_libc,
                    "glibc_version": eff_glibc,
                    "musl_version": eff_musl,
                    "macos_version": eff_macos,
                    "freethreaded": freethreaded,
                }
                dedup_key = (os_name, cpu, py, impl, eff_libc, eff_glibc, eff_musl, eff_macos, freethreaded)
                for target_ws in target_workspaces:
                    ws_seen = seen_per_ws.setdefault(target_ws, {})
                    if dedup_key not in ws_seen:
                        ws_seen[dedup_key] = True
                        workspace_envs.setdefault(target_ws, []).append(env_dict)

    return workspace_envs

def _resolve_workspace_inline(
        module_ctx,
        ws,
        annotations_data,
        repo_create_model_fn,
        toml_cache = None,
        wheel_rules = None,
        wheel_rule_matches = None,
        environments = None):
    """Translate all repos in a workspace with a shared cache, then resolve them together.

    Args:
        module_ctx: The module_ctx object.
        ws: Structured workspace descriptor from `process_workspaces()`.
        annotations_data: Sparse annotation dicts for this workspace (`{pkg_key: dict}` or None).
        repo_create_model_fn: The format-specific translator function.
        toml_cache: Optional dict caching decoded TOML files by label.
        wheel_rules: Optional list of per-wheel customization rule dicts for this workspace.
        wheel_rule_matches: Optional mutable dict populated with per-rule match statistics.
        environments: Optional list of concrete environment dicts for pruning.

    Returns:
        Dict mapping each repo name in `ws.repos` to its resolved lock dict.
    """
    ws_cache = {}
    member_entries = []
    for repo in ws.repos:
        lock_model = repo.lock_model
        raw_lock_data = repo_create_model_fn(
            module_ctx,
            lock_model.extra_project_files,
            lock_model.lock_file,
            lock_model,
            toml_cache = toml_cache,
            workspace_cache = ws_cache,
        )
        member_entries.append(struct(
            name = repo.name,
            lock_model_data = raw_lock_data,
            include_transitive = lock_model.include_transitive,
            transitive_testonly = lock_model.transitive_testonly,
            # The workspace's build tools repo serves sdist builds from every repo, so
            # its variant-only pins get an unconditional fallback. Repos named in
            # `build_tools_repo` annotations are left alone: they're user repos that
            # may also serve runtime targets, where an unselected variant must fail.
            ungated_fallback = repo.is_build_tools_repo,
        ))

    # process_workspaces() copies the workspace's local_wheels uniformly onto every repo in ws.repos.
    local_wheels = {
        module_ctx.path(w).basename: str(w)
        for w in (ws.repos[0].local_wheels if ws.repos else [])
    }

    return resolve_workspace(
        member_entries,
        local_wheels = local_wheels,
        annotations_data = annotations_data,
        shared_packages = bool(ws_cache.get("shared_packages")),
        wheel_rules = wheel_rules,
        wheel_rule_matches = wheel_rule_matches,
        environments = environments,
    )

def make_format_extension(
        model_type,
        discover_members_fn = None,
        repo_create_model_fn = None):
    """Create a module_extension for a specific lock format.

    Args:
        model_type: The lock model type string (e.g. "uv", "pdm", "poetry", "pylock").
        discover_members_fn: Required function(module_ctx, lock_file_label, toml_cache) -> [struct(name, path)]
            that auto-discovers workspace members from the project configuration.
        repo_create_model_fn: Required function(module_ctx, extra_project_files, lock_file, lock_model, toml_cache = ..., workspace_cache = ...) -> dict
            that runs the format-specific translator to produce raw lock data.

    Returns:
        A module_extension value.
    """

    def _impl(module_ctx):
        workspace_tags = []
        member_tags = []
        module_workspaces = {}

        has_is_dev_dep = hasattr(module_ctx, "is_dev_dependency")

        for module in module_ctx.modules:
            module_workspaces[module.name] = [tag.name for tag in module.tags.workspace]

            # 1. Process workspace tags.
            for tag in module.tags.workspace:
                workspace_tags.append(struct(
                    tag = tag,
                    module = module,
                    is_dev_dependency = module_ctx.is_dev_dependency(tag) if has_is_dev_dep else False,
                ))

            # 2. Process repo tags (member overrides).
            for tag in module.tags.repo:
                validate_transition_attrs(tag, "repo")
                flags = [_normalize_flag(f, module.is_root) for f in getattr(tag, "flags", [])]
                transition = struct(
                    flags = flags,
                    settings = _normalize_settings(getattr(tag, "settings", {}), flags),
                    constraint_values = [str(c) for c in getattr(tag, "constraint_values", [])],
                    platform = str(tag.platform) if getattr(tag, "platform", None) else None,
                )
                member_tags.append(struct(
                    tag = tag,
                    transition = transition,
                    module = module,
                    is_dev_dependency = module_ctx.is_dev_dependency(tag) if has_is_dev_dep else False,
                ))

        toml_cache = {}
        processed = process_workspaces(
            module_ctx,
            workspace_tags,
            member_tags,
            discover_members_fn,
            toml_cache = toml_cache,
        )
        workspaces = processed.workspaces

        # Process package and wheel annotations.
        collected = _collect_package_and_wheel_tags(
            module_ctx.modules,
            module_workspaces,
            workspaces,
        )
        workspace_packages = collected.workspace_packages
        workspace_wheel_rules = collected.workspace_wheel_rules
        workspace_environments = _collect_environment_tags(
            module_ctx.modules,
            module_workspaces,
            workspaces,
        )

        if not workspaces:
            if bazel_features.external_deps.extension_metadata_has_reproducible:
                return module_ctx.extension_metadata(reproducible = True)
            return module_ctx.extension_metadata()

        # Run translators + resolver inline once per workspace.
        resolved_locks = {}
        wheel_rule_matches = {}

        for ws_name, ws in workspaces.items():
            ws_annotations = workspace_packages.get(ws_name)
            ws_wheel_rules = workspace_wheel_rules.get(ws_name)
            ws_environments = workspace_environments.get(ws_name)
            resolved_locks.update(_resolve_workspace_inline(
                module_ctx,
                ws,
                ws_annotations,
                repo_create_model_fn,
                toml_cache = toml_cache,
                wheel_rules = ws_wheel_rules,
                wheel_rule_matches = wheel_rule_matches,
                environments = ws_environments,
            ))

        _validate_wildcard_wheel_rules(collected.wildcard_rules, wheel_rule_matches)

        create_repos(
            module_ctx = module_ctx,
            workspaces = workspaces,
            resolved_locks = resolved_locks,
        )

        if bazel_features.external_deps.extension_metadata_has_reproducible:
            return module_ctx.extension_metadata(
                root_module_direct_deps = processed.root_direct_deps,
                root_module_direct_dev_deps = processed.root_direct_dev_deps,
                reproducible = True,
            )
        return module_ctx.extension_metadata(
            root_module_direct_deps = processed.root_direct_deps,
            root_module_direct_dev_deps = processed.root_direct_dev_deps,
        )

    # Build the repo tag_class by merging shared and transition attrs.
    repo_tag_attrs = dict(REPO_ATTRS)
    repo_tag_attrs.update(TRANSITION_ATTRS)

    tag_classes = {
        "repo": tag_class(
            doc = "Override a %s workspace member's settings." % model_type,
            attrs = repo_tag_attrs,
        ),
        "package": tag_class(
            doc = "Specify package-specific settings.",
            attrs = PACKAGE_ATTRS,
        ),
        "wheel": tag_class(
            doc = "Patch or customize matching wheels of a locked package.",
            attrs = WHEEL_ATTRS,
        ),
        "environment": tag_class(
            doc = (
                "Declare a concrete target environment for a workspace to prune non-winning " +
                "wheels, covered sdist fallbacks, and unsatisfiable marker edges/pin rules. " +
                "When omitted, all locked artifacts remain selectable. When cross-compiling " +
                "packages built from sdist with native build tools, also declare the exec host " +
                "environment (using the target Python version and default libc/version)."
            ),
            attrs = ENVIRONMENT_ATTRS,
        ),
        "workspace": tag_class(
            doc = "Declare a %s workspace from a shared lock file." % model_type,
            attrs = WORKSPACE_COMMON_ATTRS,
        ),
    }

    return module_extension(
        implementation = _impl,
        tag_classes = tag_classes,
    )

normalize_flag_for_testing = _normalize_flag
normalize_settings_for_testing = _normalize_settings
collect_package_and_wheel_tags_for_testing = _collect_package_and_wheel_tags
collect_environment_tags_for_testing = _collect_environment_tags
validate_wildcard_wheel_rules_for_testing = _validate_wildcard_wheel_rules
