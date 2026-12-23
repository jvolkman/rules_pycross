"""Shared helpers for `pycross.environment()` collection and workspace resolution."""

load("@pypackaging.bzl", "pypackaging")
load(":lock_attrs.bzl", "DEFAULT_GLIBC_VERSION", "DEFAULT_MACOS_VERSION", "DEFAULT_MUSL_VERSION")
load(":pep508_marker_values.bzl", "PLATFORMS_CPU", "PLATFORMS_OS")

# Attrs for the `pycross.environment` tag (root module only).
ENVIRONMENT_ATTRS = dict(
    name = attr.string(
        default = "",
        doc = (
            "Optional unique name so root-module workspaces can select this environment via " +
            "`environments = [\"<name>\"]`. Must not be `\"*\"`. Unnamed environments are still " +
            "included when a workspace uses `environments = [\"*\"]` (the default)."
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
            "this environment. Only the `X.Y` major and minor components affect PEP 425 wheel-tag " +
            "selection."
        ),
    ),
    libc = attr.string(
        default = "",
        values = ["", "glibc", "musl"],
        doc = (
            "Linux C library (`\"glibc\"` or `\"musl\"`). Defaults to `\"glibc\"` when " +
            "`os = \"linux\"`; invalid on other operating systems."
        ),
    ),
    glibc_version = attr.string(
        default = "",
        doc = (
            "Maximum glibc version (`\"2.X\"`) accepted when `os = \"linux\"` and `libc = \"glibc\"` " +
            "(wheels tagged up to `2.X` match, keeping the highest-priority compatible wheel). " +
            "Defaults to the value configured in `pycross.configure_toolchains()`."
        ),
    ),
    musl_version = attr.string(
        default = "",
        doc = (
            "Maximum musl version (`\"X.Y\"`) accepted when `os = \"linux\"` and `libc = \"musl\"` " +
            "(wheels tagged up to `X.Y` match, keeping the highest-priority compatible wheel). " +
            "Defaults to the value configured in `pycross.configure_toolchains()`."
        ),
    ),
    macos_version = attr.string(
        default = "",
        doc = (
            "Maximum macOS version (`\"X.Y\"`) accepted when `os = \"osx\"` " +
            "(wheels tagged up to `X.Y` match, keeping the highest-priority compatible wheel). " +
            "Defaults to the value configured in `pycross.configure_toolchains()`."
        ),
    ),
    freethreaded = attr.string(
        default = "no",
        values = ["no", "yes"],
        doc = (
            "Whether the target interpreter is free-threaded (`\"yes\"` or `\"no\"`; " +
            "CPython only, selecting `cpXYt` ABIs)."
        ),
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

# Internal workspace declared by rules_pycross itself. All current wheels are
# pure-Python (`none-any`); keep it unfiltered when rules_pycross is a
# dependency module to guard against a future native internal tool wheel.
_EXEMPT_INTERNAL_MODULE = "rules_pycross"
_EXEMPT_INTERNAL_WORKSPACE = "pycross_internal_deps"

def env_tag_cache_key(env_dict):
    """Return a hashable tuple key for PEP 425 tag computation.

    Args:
        env_dict: Normalized concrete environment dict from `collect_environments()`.

    Returns:
        Tuple keyed by `X.Y` Python version plus OS, CPU, ABI, libc, and OS version fields.
    """
    py_minor = ".".join(env_dict["python_version"].split(".")[:2])
    return (
        env_dict["os"],
        env_dict["cpu"],
        py_minor,
        env_dict["implementation"],
        env_dict["libc"],
        env_dict["glibc_version"],
        env_dict["musl_version"],
        env_dict["macos_version"],
        env_dict["freethreaded"],
    )

def env_dedup_key(env_dict):
    """Return a hashable tuple key uniquely identifying a concrete environment dict."""
    return (
        env_dict["os"],
        env_dict["cpu"],
        env_dict["python_version"],
        env_dict["implementation"],
        env_dict["libc"],
        env_dict["glibc_version"],
        env_dict["musl_version"],
        env_dict["macos_version"],
        env_dict["freethreaded"],
    )

def _validate_major_minor(source_desc, attr_name, value, required_major = None):
    parts = value.split(".")
    has_leading_zero = any([len(p) > 1 and p.startswith("0") for p in parts])
    if len(parts) != 2 or not parts[0].isdigit() or not parts[1].isdigit() or has_leading_zero:
        expected = "'{}.X'".format(required_major) if required_major else "'X.Y'"
        fail("{}: invalid {} {} (expected {})".format(source_desc, attr_name, repr(value), expected))
    if required_major != None and parts[0] != required_major:
        fail("{}: invalid {} {} (expected '{}.X')".format(source_desc, attr_name, repr(value), required_major))

def collect_environments(
        modules,
        default_glibc = DEFAULT_GLIBC_VERSION,
        default_musl = DEFAULT_MUSL_VERSION,
        default_macos = DEFAULT_MACOS_VERSION):
    """Collect, validate, and expand root-module `pycross.environment` tags.

    Tags declared by non-root modules are ignored, matching
    `pycross.configure_interpreter()` and `pycross.configure_toolchains()`.

    Args:
        modules: Iterable of `bazel_module` objects from `module_ctx.modules`.
        default_glibc: Default glibc version (`"2.X"`) from `pycross.configure_toolchains()`.
        default_musl: Default musl version (`"X.Y"`) from `pycross.configure_toolchains()`.
        default_macos: Default macOS version (`"X.Y"`) from `pycross.configure_toolchains()`.

    Returns:
        Dict `{"all": [...], "by_name": {name: [...]}}` for the root module, or
        `{}` when the root module declared no `environment` tags.
    """
    all_envs = []
    seen_all = {}
    by_name = {}

    for module in modules:
        if not module.is_root:
            continue
        for tag in getattr(module.tags, "environment", []):
            name = getattr(tag, "name", "")
            os_name = tag.os
            cpu = tag.cpu
            tag_desc = (
                "environment {}".format(repr(name)) if name else "environment(os = {}, cpu = {})".format(repr(os_name), repr(cpu))
            )

            if name == "*":
                fail("environment: name cannot be '*' (reserved for matching all environments)")
            if name and name != name.strip():
                fail("{}: name cannot have leading or trailing whitespace".format(tag_desc))
            if name and name in by_name:
                fail("{}: duplicate environment name in root module '{}'".format(tag_desc, module.name))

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
                bad_patch = False
                if len(parts) == 3:
                    patch_digits = ""
                    for ch in parts[2].elems():
                        if not ch.isdigit():
                            break
                        patch_digits += ch
                    if not patch_digits or (len(patch_digits) > 1 and patch_digits.startswith("0")):
                        bad_patch = True
                if (
                    parsed_py == None or
                    parsed_py.epoch != 0 or
                    parsed_py.post != None or
                    parsed_py.dev != None or
                    parsed_py.local != None or
                    len(parsed_py.release) not in (2, 3) or
                    len(parts) not in (2, 3) or
                    not parts[0].isdigit() or
                    not parts[1].isdigit() or
                    has_leading_zero or
                    bad_patch
                ):
                    fail("{}: invalid python_versions entry {} (expected 'X.Y', 'X.Y.Z', or 'X.Y.Z<pre>' such as '3.15.0a3')".format(tag_desc, repr(py)))

            impl = getattr(tag, "implementation", "cpython")
            freethreaded = getattr(tag, "freethreaded", "no") == "yes"
            if freethreaded and impl != "cpython":
                fail("{}: freethreaded = 'yes' is only supported when implementation = 'cpython'".format(tag_desc))

            raw_libc = getattr(tag, "libc", "")
            raw_glibc = getattr(tag, "glibc_version", "")
            raw_musl = getattr(tag, "musl_version", "")
            raw_macos = getattr(tag, "macos_version", "")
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
                    source_desc = tag_desc if raw_glibc else "pycross.configure_toolchains()"
                    _validate_major_minor(source_desc, "glibc_version", eff_glibc, required_major = "2")
                elif eff_libc == "musl":
                    if raw_glibc:
                        fail("{}: glibc_version is only valid when libc = 'glibc'".format(tag_desc))
                    eff_musl = raw_musl or default_musl
                    source_desc = tag_desc if raw_musl else "pycross.configure_toolchains()"
                    _validate_major_minor(source_desc, "musl_version", eff_musl)
                else:
                    fail("{}: invalid libc {} (expected 'glibc' or 'musl')".format(tag_desc, repr(eff_libc)))
            else:
                if raw_libc or raw_glibc or raw_musl:
                    fail("{}: libc, glibc_version, and musl_version are only valid when os = 'linux'".format(tag_desc))
                if os_name == "osx":
                    eff_macos = raw_macos or default_macos
                    source_desc = tag_desc if raw_macos else "pycross.configure_toolchains()"
                    _validate_major_minor(source_desc, "macos_version", eff_macos)
                elif raw_macos:
                    fail("{}: macos_version is only valid when os = 'osx'".format(tag_desc))

            tag_envs = []
            seen_tag = {}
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
                dkey = env_dedup_key(env_dict)
                if dkey not in seen_tag:
                    seen_tag[dkey] = True
                    tag_envs.append(env_dict)
                if dkey not in seen_all:
                    seen_all[dkey] = True
                    all_envs.append(env_dict)

            if name:
                by_name[name] = tag_envs

    if not all_envs:
        return {}
    return {
        "all": all_envs,
        "by_name": {k: by_name[k] for k in sorted(by_name.keys())},
    }

def resolve_workspace_environments(
        ws_name,
        requested,
        root_environments,
        is_root = True,
        module_name = ""):
    """Resolve a workspace's `environments` list against `ROOT_ENVIRONMENTS`.

    Dependency-module workspaces (`is_root = False`) ignore their own `requested`
    list and always inherit the root module's `["*"]`, except `rules_pycross`'s
    own `pycross_internal_deps` workspace (which stays unfiltered).

    Args:
        ws_name: Workspace name for error messages (and internal-workspace exemption).
        requested: Sequence of requested environment names (or `"*"` for all environments
            declared by the root module). An empty sequence opts out of pruning when
            `is_root` is True.
        root_environments: Dict returned by `collect_environments`.
        is_root: Whether the declaring module is the root module.
        module_name: Declaring Bzlmod module name.

    Returns:
        Deduplicated list of concrete environment dicts, or None if unfiltered (when
        exempted, when `is_root` and `requested` is empty, or when the effective list
        contains only `"*"` and the root module declared no environments).
    """
    if not is_root:
        if module_name == _EXEMPT_INTERNAL_MODULE and ws_name == _EXEMPT_INTERNAL_WORKSPACE:
            return None
        requested = ["*"]
    if not requested:
        return None

    all_envs = root_environments.get("all", []) if root_environments else []
    by_name = root_environments.get("by_name", {}) if root_environments else {}

    resolved = []
    seen = {}
    for entry in requested:
        if entry == "":
            fail("workspace '{}': environments entries cannot be empty strings".format(ws_name))
        if entry == "*":
            candidates = all_envs
        elif entry in by_name:
            candidates = by_name[entry]
        else:
            known = sorted(by_name.keys())
            known_desc = ", ".join(known) if known else "none"
            fail("workspace '{}': unknown environment '{}' (declared named environments: {})".format(
                ws_name,
                entry,
                known_desc,
            ))
        for env_dict in candidates:
            dkey = env_dedup_key(env_dict)
            if dkey not in seen:
                seen[dkey] = True
                resolved.append(env_dict)

    return resolved if resolved else None

def format_environment(env_dict):
    """Return a concise human-readable description of a concrete environment dict.

    Args:
        env_dict: Concrete environment dict emitted by `collect_environments`.

    Returns:
        Formatted string such as `"linux/x86_64 py3.14 glibc<=2.28"`.
    """
    parts = [
        "{}/{}".format(env_dict["os"], env_dict["cpu"]),
        "py{}".format(env_dict["python_version"]),
    ]
    if env_dict.get("glibc_version"):
        parts.append("glibc<={}".format(env_dict["glibc_version"]))
    elif env_dict.get("musl_version"):
        parts.append("musl<={}".format(env_dict["musl_version"]))
    elif env_dict.get("macos_version"):
        parts.append("macos<={}".format(env_dict["macos_version"]))
    if env_dict.get("freethreaded"):
        parts.append("freethreaded")
    if env_dict.get("implementation", "cpython") != "cpython":
        parts.append(env_dict["implementation"])
    return " ".join(parts)

def format_environments(envs):
    """Return a formatted list string for a sequence of concrete environment dicts."""
    if not envs:
        return "none"
    return "[" + ", ".join([format_environment(e) for e in envs]) + "]"
