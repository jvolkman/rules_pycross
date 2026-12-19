"""PEP 508 marker constants, environment rule, and collection helpers.

Platform and Python toolchain marker values are resolved once per Bazel
configuration by the `//pycross/private/markers:env` target (`pep508_env`),
which provides `Pep508EnvInfo`. Rules that evaluate PEP 508 markers (such as
`pycross_pep508_evaluator`, `pycross_cycle_dep_needed`, and
`pycross_target_platform`) depend on that single target via
`marker_value_attrs()` instead of resolving separate marker targets and the
Python toolchain on every rule instance.
"""

load("@bazel_skylib//rules:common_settings.bzl", "BuildSettingInfo")
load("@pypackaging.bzl", "pypackaging")
load(":providers.bzl", "VariantStateInfo")

# @platforms//os constraint values recognized by pep508_env.
# Alias labels (such as @platforms//os:macos -> osx) are omitted to avoid
# duplicate select() conditions.
_PLATFORMS_OS = (
    "android",
    "emscripten",
    "freebsd",
    "ios",
    "linux",
    "netbsd",
    "openbsd",
    "osx",
    "tvos",
    "visionos",
    "wasi",
    "watchos",
    "windows",
)

PLATFORMS_OS = _PLATFORMS_OS

# @platforms//cpu constraint values recognized by pep508_env.
# Alias labels (such as arm -> aarch32 and arm64 -> aarch64) are omitted.
_PLATFORMS_CPU = (
    "aarch32",
    "aarch64",
    "arm64_32",
    "arm64e",
    "armv6-m",
    "armv7",
    "armv7-m",
    "armv7e-m",
    "armv7e-mf",
    "armv7k",
    "armv8-m",
    "cortex-r52",
    "cortex-r82",
    "i386",
    "mips64",
    "ppc",
    "ppc32",
    "ppc64le",
    "riscv32",
    "riscv64",
    "s390x",
    "wasm32",
    "wasm64",
    "x86_32",
    "x86_64",
)

PLATFORMS_CPU = _PLATFORMS_CPU

PLATFORM_OS_SELECT = {
    "@platforms//os:" + os: os
    for os in _PLATFORMS_OS
} | {"//conditions:default": ""}

PLATFORM_CPU_SELECT = {
    "@platforms//cpu:" + cpu: cpu
    for cpu in _PLATFORMS_CPU
} | {"//conditions:default": ""}

# Maps @platforms//os names to PEP 508 sys_platform values.
# Non-iOS Apple OSes (tvos, visionos, watchos) stay unmapped until CPython
# defines official sys.platform / platform.system() values for them.
_SYS_PLATFORM_BY_OS = {
    "android": "android",
    "emscripten": "emscripten",
    "freebsd": "freebsd",
    "ios": "ios",
    "linux": "linux",
    "netbsd": "netbsd",
    "openbsd": "openbsd",
    "osx": "darwin",
    "wasi": "wasi",
    "windows": "win32",
}

# Maps @platforms//os names to PEP 508 platform_system values.
_PLATFORM_SYSTEM_BY_OS = {
    "android": "Android",
    "freebsd": "FreeBSD",
    "ios": "iOS",
    "linux": "Linux",
    "netbsd": "NetBSD",
    "openbsd": "OpenBSD",
    "osx": "Darwin",
    "windows": "Windows",
}

# Maps (os, cpu) pairs to CPython's platform.machine() value where it differs
# from the @platforms//cpu constraint name.
_PLATFORM_MACHINE_BY_OS_CPU = {
    # Apple platforms report "arm64" for 64-bit ARM.
    ("ios", "aarch64"): "arm64",
    ("ios", "arm64e"): "arm64",
    ("osx", "aarch64"): "arm64",
    ("osx", "arm64e"): "arm64",
    ("tvos", "aarch64"): "arm64",
    ("tvos", "arm64e"): "arm64",
    ("visionos", "aarch64"): "arm64",
    ("visionos", "arm64e"): "arm64",
    ("watchos", "aarch64"): "arm64",
    ("watchos", "arm64e"): "arm64",
    # Windows reports "AMD64", "ARM64", and "x86".
    ("windows", "aarch64"): "ARM64",
    ("windows", "i386"): "x86",
    ("windows", "x86_32"): "x86",
    ("windows", "x86_64"): "AMD64",
    # 32-bit Linux and Android report uname -m values ("i686", "armv7l").
    ("android", "aarch32"): "armv7l",
    ("android", "armv7"): "armv7l",
    ("android", "i386"): "i686",
    ("android", "x86_32"): "i686",
    ("linux", "aarch32"): "armv7l",
    ("linux", "armv7"): "armv7l",
    ("linux", "i386"): "i686",
    ("linux", "x86_32"): "i686",
    # BSDs report uname -m values ("amd64", "arm64", "i386", NetBSD "evbarm").
    ("freebsd", "aarch64"): "arm64",
    ("freebsd", "x86_32"): "i386",
    ("freebsd", "x86_64"): "amd64",
    ("netbsd", "aarch32"): "evbarm",
    ("netbsd", "aarch64"): "evbarm",
    ("netbsd", "armv7"): "evbarm",
    ("netbsd", "x86_32"): "i386",
    ("netbsd", "x86_64"): "amd64",
    ("openbsd", "aarch64"): "arm64",
    ("openbsd", "x86_32"): "i386",
    ("openbsd", "x86_64"): "amd64",
}

def resolve_platform_markers(os, cpu):
    """Resolve @platforms OS and CPU constraint names to PEP 508 marker values.

    Args:
        os: A `@platforms//os` constraint name (e.g., `"linux"`, `"osx"`, `"windows"`), or `""`.
        cpu: A `@platforms//cpu` constraint name (e.g., `"x86_64"`, `"aarch64"`), or `""`.

    Returns:
        A struct with `os_name`, `sys_platform`, `platform_system`, and `platform_machine`.
    """
    return struct(
        os_name = "nt" if os == "windows" else "posix",
        sys_platform = _SYS_PLATFORM_BY_OS.get(os, ""),
        platform_system = _PLATFORM_SYSTEM_BY_OS.get(os, ""),
        platform_machine = _PLATFORM_MACHINE_BY_OS_CPU.get((os, cpu), cpu),
    )

# Maps rules_python libc flag to a libc identifier.
# Used by the wheel chooser to distinguish manylinux vs musllinux wheels.
LIBC_VALUES = {
    "@rules_python//python/config_settings:_is_py_linux_libc_glibc": "glibc",
    "@rules_python//python/config_settings:_is_py_linux_libc_musl": "musl",
    "//conditions:default": "",
}

# Maps rules_python freethreaded flag to a boolean-like string.
# Used by the wheel chooser to match cp313t (freethreaded) vs cp313 tags.
FREETHREADED_VALUES = {
    "@rules_python//python/config_settings:_is_py_freethreaded_yes": "yes",
    "@rules_python//python/config_settings:_is_py_freethreaded_no": "no",
    "//conditions:default": "no",
}

PYTHON_TOOLCHAIN_TYPE = Label("@rules_python//python:toolchain_type")

DEFAULT_PEP508_IMPLEMENTATION_NAME = "cpython"
DEFAULT_PEP508_PLATFORM_PYTHON_IMPLEMENTATION = "CPython"
DEFAULT_PEP508_PLATFORM_RELEASE = ""
DEFAULT_PEP508_PLATFORM_VERSION = ""

Pep508EnvInfo = provider(
    doc = "Resolved baseline PEP 508 environment markers for a Bazel configuration.",
    fields = {
        "markers": "Dict of baseline PEP 508 marker values (with extra = '') for this configuration.",
        "prepared_markers": (
            "Baseline markers pre-prepared via `pypackaging.markers.prepare_environment` " +
            "for reuse with `pypackaging.markers.evaluate_prepared`."
        ),
        "flag_platform_python_implementation": (
            "Raw value of //pycross/settings:pep508_platform_python_implementation, " +
            "used to preserve derivation precedence when implementation_name is overridden."
        ),
    },
)

def flag_value(target):
    """Read a flag value from either FeatureFlagInfo or BuildSettingInfo.

    Args:
        target: A target providing FeatureFlagInfo or BuildSettingInfo.

    Returns:
        The string value of the flag, or empty string if neither provider is found.
    """
    if config_common.FeatureFlagInfo in target:
        return target[config_common.FeatureFlagInfo].value
    if BuildSettingInfo in target:
        return target[BuildSettingInfo].value
    return ""

def marker_value_attrs():
    """Returns rule attrs for consuming the resolved PEP 508 marker environment.

    Consumers depend on the single `//pycross/private/markers:env` target and do
    not need to declare `toolchains = [PYTHON_TOOLCHAIN_TYPE]`. Optional string
    attributes allow callers and unit tests to override individual marker
    dimensions.

    Usage in a rule definition:
        _my_rule = rule(
            attrs = {
                "expr": attr.string(),
            } | marker_value_attrs(),
        )
    """
    return {
        "os_name": attr.string(default = ""),
        "sys_platform": attr.string(default = ""),
        "platform_machine": attr.string(default = ""),
        "platform_system": attr.string(default = ""),
        "platform_release": attr.string(default = ""),
        "platform_version": attr.string(default = ""),
        "python_version": attr.string(default = ""),
        "python_full_version": attr.string(default = ""),
        "implementation_name": attr.string(default = ""),
        "implementation_version": attr.string(default = ""),
        "platform_python_implementation": attr.string(default = ""),
        "extra": attr.string(default = ""),
        "variants": attr.label_list(
            default = [],
            providers = [VariantStateInfo],
        ),
        "_pep508_env": attr.label(
            default = Label("//pycross/private/markers:env"),
            providers = [Pep508EnvInfo],
        ),
    }

def _toolchain_py3_runtime(ctx):
    if PYTHON_TOOLCHAIN_TYPE not in ctx.toolchains:
        return None
    tc = ctx.toolchains[PYTHON_TOOLCHAIN_TYPE]
    if not hasattr(tc, "py3_runtime"):
        return None
    return tc.py3_runtime

def derive_platform_python_implementation(implementation_name, flag_ppi = ""):
    """Return the PEP 508 `platform_python_implementation` value for `implementation_name`.

    Args:
        implementation_name: PEP 508 `implementation_name` (e.g., `"cpython"`, `"pypy"`).
        flag_ppi: Optional explicit `platform_python_implementation` flag override.

    Returns:
        The resolved `platform_python_implementation` string (e.g., `"CPython"`, `"PyPy"`).
    """
    if flag_ppi and (flag_ppi != DEFAULT_PEP508_PLATFORM_PYTHON_IMPLEMENTATION or implementation_name == DEFAULT_PEP508_IMPLEMENTATION_NAME):
        return flag_ppi
    if implementation_name == DEFAULT_PEP508_IMPLEMENTATION_NAME:
        return DEFAULT_PEP508_PLATFORM_PYTHON_IMPLEMENTATION
    if implementation_name == "pypy":
        return "PyPy"
    return implementation_name

def build_marker_environment(
        os,
        cpu,
        python_version,
        implementation_name = DEFAULT_PEP508_IMPLEMENTATION_NAME,
        python_full_version = "",
        implementation_version = ""):
    """Build a baseline 12-field PEP 508 marker dict from concrete platform and Python values.

    Args:
        os: A `@platforms//os` constraint name (e.g., `"linux"`, `"osx"`, `"windows"`).
        cpu: A `@platforms//cpu` constraint name (e.g., `"x86_64"`, `"aarch64"`).
        python_version: Python `X.Y` (or `X.Y.Z`) version string.
        implementation_name: Python implementation name (default `"cpython"`).
        python_full_version: Optional explicit `python_full_version` (defaults to `python_version`
            when it has 3+ components, else `python_version + ".0"`).
        implementation_version: Optional explicit `implementation_version` (defaults to
            `python_full_version`).

    Returns:
        Dict mapping each PEP 508 marker variable (with `extra = ""`) to its string value.
    """
    plat = resolve_platform_markers(os, cpu)
    py_ver = python_version
    py_full = python_full_version
    if py_full and not py_ver:
        py_ver = ".".join(py_full.split(".")[:2])
    elif py_ver and not py_full:
        if py_ver.count(".") >= 2:
            py_full = py_ver
            py_ver = ".".join(py_ver.split(".")[:2])
        else:
            py_full = py_ver + ".0"
    elif py_ver and py_ver.count(".") >= 2:
        py_ver = ".".join(py_ver.split(".")[:2])
    impl_ver = implementation_version or py_full
    return {
        "os_name": plat.os_name,
        "sys_platform": plat.sys_platform,
        "platform_machine": plat.platform_machine,
        "platform_system": plat.platform_system,
        "platform_release": DEFAULT_PEP508_PLATFORM_RELEASE,
        "platform_version": DEFAULT_PEP508_PLATFORM_VERSION,
        "python_version": py_ver,
        "python_full_version": py_full,
        "implementation_name": implementation_name,
        "implementation_version": impl_ver,
        "platform_python_implementation": derive_platform_python_implementation(implementation_name),
        "extra": "",
    }

def with_extra(markers_env, extra):
    """Returns a markers dict with its base extra replaced, preserving active variants.

    Active conflict variants are stored alongside the base extra as
    `[base_extra, "__variant_...", ...]`. Replacing the base extra preserves the
    trailing variant entries and returns `markers_env` unchanged when the extra
    already matches.

    Args:
        markers_env: A PEP 508 markers dict.
        extra: The new base extra string (for example, `""` or `"dev"`).

    Returns:
        `markers_env` if already matching, or a shallow copy with updated `"extra"`.
    """
    base_extra = markers_env.get("extra", "")
    if type(base_extra) == "list":
        if base_extra and base_extra[0] == extra:
            return markers_env
        env = dict(markers_env)
        env["extra"] = ([extra] + base_extra[1:]) if base_extra else extra
        return env
    if base_extra == extra:
        return markers_env
    env = dict(markers_env)
    env["extra"] = extra
    return env

def _resolve_extra(ctx):
    active = {}
    for v in getattr(ctx.attr, "variants", []):
        for item in v[VariantStateInfo].active_items.keys():
            if item:
                active[item] = True
    if not active:
        return ctx.attr.extra
    return [ctx.attr.extra] + ["__variant_" + item for item in sorted(active.keys())]

def _has_marker_overrides(ctx):
    return bool(
        ctx.attr.os_name or
        ctx.attr.sys_platform or
        ctx.attr.platform_machine or
        ctx.attr.platform_system or
        ctx.attr.platform_release or
        ctx.attr.platform_version or
        ctx.attr.python_version or
        ctx.attr.python_full_version or
        ctx.attr.implementation_name or
        ctx.attr.implementation_version or
        ctx.attr.platform_python_implementation,
    )

def prepare_markers(markers_env):
    """Return a prepared marker environment for `pypackaging.markers.evaluate_prepared`.

    Args:
        markers_env: A raw PEP 508 marker dict or an already-prepared struct.

    Returns:
        An opaque prepared marker environment struct.
    """
    if type(markers_env) == "dict":
        return pypackaging.markers.prepare_environment(markers_env)
    return markers_env

def collect_prepared_markers(ctx):
    """Collects a prepared PEP 508 marker environment for `evaluate_prepared`.

    Reuses the pre-prepared baseline from `//pycross/private/markers:env` when
    no explicit marker overrides, extra, or active variants are set.

    Args:
        ctx: The rule context whose attrs include those from `marker_value_attrs()`.

    Returns:
        An opaque prepared marker environment struct from `pypackaging.markers.prepare_environment`.
    """
    env_info = ctx.attr._pep508_env[Pep508EnvInfo]
    if not _has_marker_overrides(ctx) and _resolve_extra(ctx) == "":
        return env_info.prepared_markers
    return pypackaging.markers.prepare_environment(collect_markers(ctx))

def collect_markers(ctx):
    """Collects PEP 508 marker values from `Pep508EnvInfo` and any rule overrides.

    When no explicit marker override attributes are set, this returns the
    pre-resolved baseline dict from `//pycross/private/markers:env` directly (or
    a shallow copy when `extra` or `variants` are active). When explicit
    override attributes are set, it applies the same precedence rules as the
    baseline environment.

    Args:
        ctx: The rule context whose attrs include those from `marker_value_attrs()`.

    Returns:
        A dict mapping each PEP 508 marker name to its value.
    """
    env_info = ctx.attr._pep508_env[Pep508EnvInfo]
    base = env_info.markers
    extra = _resolve_extra(ctx)

    if not _has_marker_overrides(ctx):
        if extra == "":
            return base
        markers = dict(base)
        markers["extra"] = extra
        return markers

    # 1. Platform markers (explicit attr or pre-resolved baseline)
    os_name = ctx.attr.os_name or base["os_name"]
    sys_platform = ctx.attr.sys_platform or base["sys_platform"]
    platform_machine = ctx.attr.platform_machine or base["platform_machine"]
    platform_system = ctx.attr.platform_system or base["platform_system"]
    platform_release = ctx.attr.platform_release or base["platform_release"]
    platform_version = ctx.attr.platform_version or base["platform_version"]

    # 2. Python version markers (explicit attr or pre-resolved baseline)
    python_version = ctx.attr.python_version
    python_full_version = ctx.attr.python_full_version
    implementation_version = ctx.attr.implementation_version

    # Keep explicit python_version / python_full_version consistent with each
    # other instead of mixing an explicit attr with the baseline toolchain version.
    if python_version or python_full_version:
        if python_full_version and not python_version:
            python_version = ".".join(python_full_version.split(".")[:2])
        elif python_version and not python_full_version:
            if python_version.count(".") >= 2:
                python_full_version = python_version
                python_version = ".".join(python_version.split(".")[:2])
            else:
                python_full_version = python_version + ".0"
        if not implementation_version and python_full_version:
            implementation_version = python_full_version
    else:
        python_version = base["python_version"]
        python_full_version = base["python_full_version"]
        if not implementation_version:
            implementation_version = base["implementation_version"]

    implementation_name = ctx.attr.implementation_name or base["implementation_name"]
    platform_python_implementation = ctx.attr.platform_python_implementation
    if not platform_python_implementation:
        if ctx.attr.implementation_name:
            platform_python_implementation = derive_platform_python_implementation(
                implementation_name,
                env_info.flag_platform_python_implementation,
            )
        else:
            platform_python_implementation = base["platform_python_implementation"]

    return {
        "os_name": os_name,
        "sys_platform": sys_platform,
        "platform_machine": platform_machine,
        "platform_system": platform_system,
        "platform_release": platform_release,
        "platform_version": platform_version,
        "python_version": python_version,
        "python_full_version": python_full_version,
        "implementation_name": implementation_name,
        "implementation_version": implementation_version,
        "platform_python_implementation": platform_python_implementation,
        "extra": extra,
    }

def _pep508_env_impl(ctx):
    python_version = ""
    python_full_version = ""
    implementation_name = ""

    # Try PyRuntimeInfo from the Python toolchain first (most accurate).
    runtime = _toolchain_py3_runtime(ctx)
    if runtime:
        if hasattr(runtime, "implementation_name") and runtime.implementation_name:
            implementation_name = runtime.implementation_name

        vi = runtime.interpreter_version_info if hasattr(runtime, "interpreter_version_info") else None
        if vi:
            python_version = "{}.{}".format(vi.major, vi.minor)
            python_full_version = pypackaging.markers.format_full_version(vi)

    # Fall back to rules_python and pycross config flags.
    if not python_version:
        python_version = flag_value(ctx.attr._python_version)
    if not python_full_version:
        python_full_version = flag_value(ctx.attr._python_full_version)
    if not implementation_name:
        implementation_name = flag_value(ctx.attr._implementation_name)

    if not implementation_name:
        implementation_name = DEFAULT_PEP508_IMPLEMENTATION_NAME

    flag_ppi = flag_value(ctx.attr._platform_python_implementation)
    platform_python_implementation = derive_platform_python_implementation(
        implementation_name,
        flag_ppi,
    )

    pm = resolve_platform_markers(ctx.attr.os, ctx.attr.cpu)

    markers = {
        "os_name": pm.os_name,
        "sys_platform": pm.sys_platform,
        "platform_machine": pm.platform_machine,
        "platform_system": pm.platform_system,
        "platform_release": flag_value(ctx.attr._platform_release),
        "platform_version": flag_value(ctx.attr._platform_version),
        "python_version": python_version,
        "python_full_version": python_full_version,
        "implementation_name": implementation_name,
        "implementation_version": python_full_version,
        "platform_python_implementation": platform_python_implementation,
        "extra": "",
    }

    return [
        Pep508EnvInfo(
            markers = markers,
            prepared_markers = pypackaging.markers.prepare_environment(markers),
            flag_platform_python_implementation = flag_ppi,
        ),
    ]

pep508_env = rule(
    implementation = _pep508_env_impl,
    attrs = {
        "os": attr.string(default = ""),
        "cpu": attr.string(default = ""),
        "_platform_release": attr.label(default = Label("//pycross/settings:pep508_platform_release")),
        "_platform_version": attr.label(default = Label("//pycross/settings:pep508_platform_version")),
        "_python_version": attr.label(default = Label("@rules_python//python/config_settings:python_version_major_minor")),
        "_python_full_version": attr.label(default = Label("@rules_python//python/config_settings:python_version")),
        "_implementation_name": attr.label(default = Label("//pycross/settings:pep508_implementation_name")),
        "_platform_python_implementation": attr.label(default = Label("//pycross/settings:pep508_platform_python_implementation")),
    },
    provides = [Pep508EnvInfo],
    toolchains = [PYTHON_TOOLCHAIN_TYPE],
    doc = "Resolves the baseline PEP 508 marker environment once per Bazel configuration.",
)
