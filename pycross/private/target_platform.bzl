"""Supported tags rule and provider."""

load("@pypackaging.bzl", "pypackaging")
load(":lock_attrs.bzl", "DEFAULT_GLIBC_VERSION", "DEFAULT_MACOS_VERSION", "DEFAULT_MUSL_VERSION")
load(":pep508_marker_values.bzl", "collect_markers", "flag_value", "marker_value_attrs")

PycrossTargetPlatformInfo = provider(
    doc = "Provides information about the target platform.",
    fields = {
        "name": "The name of the target platform.",
        "implementation": "The Python implementation prefix (e.g., 'cp', 'pp').",
        "version": "The Python version string.",
        "abis": "List of compatible ABIs.",
        "platforms": "List of compatible platforms.",
        "compatibility_tags": "List of compatible PEP 425 tags, ordered by preference.",
        "tag_priority": "Dict mapping lowercase PEP 425 tag string to preference rank (0 is most preferred).",
        "markers": "Dict of PEP 508 markers.",
    },
)

_IMPL_PREFIX_MAP = {
    "cpython": "cp",
    "pypy": "pp",
}

def compute_supported_tags(
        sys_platform,
        platform_machine,
        python_version,
        implementation_name = "cpython",
        libc = "",
        glibc_version = DEFAULT_GLIBC_VERSION,
        musl_version = DEFAULT_MUSL_VERSION,
        macos_version = DEFAULT_MACOS_VERSION,
        freethreaded = False,
        platforms = None):
    """Compute ordered PEP 425 compatibility tags and priority map for a concrete environment.

    Args:
        sys_platform: PEP 508 `sys_platform` string (e.g., `"linux"`, `"darwin"`, `"win32"`).
        platform_machine: PEP 508 `platform_machine` string (e.g., `"x86_64"`, `"arm64"`, `"AMD64"`).
        python_version: Python `X.Y` (or `X.Y.Z`) version string.
        implementation_name: Python implementation name (default `"cpython"`).
        libc: Linux libc identifier (`"glibc"`, `"musl"`, or `""`).
        glibc_version: Target glibc version (e.g., `"2.28"`).
        musl_version: Target musl version (e.g., `"1.2"`).
        macos_version: Target macOS version (e.g., `"15.0"`).
        freethreaded: Whether the interpreter is free-threaded (appends `t` to CPython ABI).
        platforms: Optional explicit list of PEP 425 platform tags. When non-empty,
            `libc` and OS version platform derivation are skipped (`freethreaded`
            still applies to `abis`).

    Returns:
        Struct with `implementation`, `version`, `abis`, `platforms`, `compatibility_tags`,
        and `tag_priority`.
    """
    if not python_version:
        fail("python_version is required")

    py_minor = ".".join(python_version.split(".")[:2])
    version_nodot = py_minor.replace(".", "")
    impl_prefix = _IMPL_PREFIX_MAP.get(implementation_name, "cp")

    if impl_prefix == "cp":
        abi = impl_prefix + version_nodot + ("t" if freethreaded else "")
        abis = [abi]
    else:
        abis = ["none"]

    arch = platform_machine.lower()
    if sys_platform == "darwin" and arch == "aarch64":
        arch = "arm64"
    elif sys_platform == "linux":
        if arch == "arm64":
            arch = "aarch64"
        elif arch in ("x86_32", "i386"):
            arch = "i686"

    resolved_platforms = list(platforms) if platforms else []
    if not resolved_platforms:
        if sys_platform == "linux":
            if libc == "glibc":
                max_glibc = glibc_version or DEFAULT_GLIBC_VERSION
                version = max_glibc.split(".")
                minor = version[1] if len(version) > 1 else "17"
                resolved_platforms.append("manylinux_{}_{}_{}".format(version[0], minor, arch))
            elif libc == "musl":
                max_musl = musl_version or DEFAULT_MUSL_VERSION
                version = max_musl.split(".")
                minor = version[1] if len(version) > 1 else "2"
                resolved_platforms.append("musllinux_{}_{}_{}".format(version[0], minor, arch))
            else:
                resolved_platforms.append("linux_" + arch)
        elif sys_platform == "darwin":
            macos_ver = macos_version or DEFAULT_MACOS_VERSION
            version = macos_ver.split(".")
            major = version[0]
            minor = version[1] if len(version) > 1 else "0"
            resolved_platforms.append("macosx_{}_{}_{}".format(major, minor, arch))
        elif sys_platform == "win32":
            if arch in ("x86_64", "amd64"):
                resolved_platforms.append("win_amd64")
            elif arch in ("x86", "x86_32", "i386", "i686"):
                resolved_platforms.append("win32")
            elif arch in ("arm64", "aarch64"):
                resolved_platforms.append("win_arm64")
            else:
                resolved_platforms.append(arch)
        else:
            resolved_platforms.append("any")

    tags = pypackaging.tags.get_supported(
        version = version_nodot,
        platforms = resolved_platforms,
        impl = impl_prefix,
        abis = abis,
    )
    return struct(
        implementation = impl_prefix,
        version = py_minor,
        abis = abis,
        platforms = resolved_platforms,
        compatibility_tags = tags,
        tag_priority = pypackaging.tags.priority_map(tags),
    )

def _pycross_target_platform_impl(ctx):
    markers = collect_markers(ctx)
    supported = compute_supported_tags(
        sys_platform = markers["sys_platform"],
        platform_machine = markers["platform_machine"],
        python_version = markers["python_version"],
        implementation_name = markers["implementation_name"],
        libc = ctx.attr.libc,
        glibc_version = flag_value(ctx.attr._glibc_version) or DEFAULT_GLIBC_VERSION,
        musl_version = flag_value(ctx.attr._musl_version) or DEFAULT_MUSL_VERSION,
        macos_version = flag_value(ctx.attr._macos_version) or markers["platform_version"] or DEFAULT_MACOS_VERSION,
        freethreaded = ctx.attr.freethreaded == "yes",
        platforms = ctx.attr.platforms,
    )
    impl_prefix = supported.implementation
    python_version = supported.version
    abis = supported.abis
    platforms = supported.platforms
    tags = supported.compatibility_tags
    tag_priority = supported.tag_priority

    # Generate JSON for TargetEnv compatibility
    target_env_data = {
        "name": ctx.label.name,
        "implementation": impl_prefix,
        "version": python_version,
        "abis": abis,
        "platforms": platforms,
        "compatibility_tags": tags,
        "markers": markers,
    }

    out_json = ctx.actions.declare_file(ctx.label.name + ".json")
    ctx.actions.write(
        output = out_json,
        content = json.encode(target_env_data),
    )

    return [
        PycrossTargetPlatformInfo(
            name = ctx.label.name,
            implementation = impl_prefix,
            version = python_version,
            abis = abis,
            platforms = platforms,
            compatibility_tags = tags,
            tag_priority = tag_priority,
            markers = markers,
        ),
        DefaultInfo(files = depset([out_json])),
    ]

pycross_target_platform = rule(
    implementation = _pycross_target_platform_impl,
    doc = "Compute PEP 425 compatibility tags and PEP 508 markers for the active target platform.",
    attrs = {
        "platforms": attr.string_list(
            doc = "Explicit list of PEP 425 platform tags. If set, libc and freethreaded are ignored for platform derivation.",
        ),
        "libc": attr.string(
            default = "",
            doc = "The host libc variant: 'glibc', 'musl', or '' (unknown/non-Linux).",
        ),
        "freethreaded": attr.string(
            default = "no",
            doc = "'yes' if the host Python is freethreaded, 'no' otherwise.",
        ),
        "_glibc_version": attr.label(default = "@rules_pycross//pycross/settings:glibc_version"),
        "_macos_version": attr.label(default = "@rules_pycross//pycross/settings:macos_version"),
        "_musl_version": attr.label(default = "@rules_pycross//pycross/settings:musl_version"),
    } | marker_value_attrs(),
    provides = [PycrossTargetPlatformInfo],
)
