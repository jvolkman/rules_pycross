"""Supported tags rule and provider."""

load("@pypackaging.bzl", "pypackaging")
load("@rules_pycross_internal_config//:provider_adapters.bzl", "EXTRA_LIBC_FLAGS")
load(":lock_attrs.bzl", "DEFAULT_GLIBC_VERSION", "DEFAULT_MACOS_VERSION", "DEFAULT_MUSL_VERSION")
load(":pep508_marker_values.bzl", "Pep508EnvInfo", "collect_markers", "flag_value", "marker_value_attrs")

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

def _pycross_target_platform_impl(ctx):
    markers = collect_markers(ctx)
    python_version = markers["python_version"]
    if not python_version:
        fail("python_version is required")

    version_nodot = python_version.replace(".", "")

    impl_name = markers["implementation_name"]
    impl_prefix_map = {
        "cpython": "cp",
        "pypy": "pp",
    }
    impl_prefix = impl_prefix_map.get(impl_name, "cp")

    env_info = ctx.attr._pep508_env[Pep508EnvInfo]
    freethreaded = (
        ctx.attr.freethreaded == "yes" or
        (ctx.attr.freethreaded == "" and env_info.freethreaded)
    )

    # Derive ABI
    if impl_prefix == "cp":
        abi = impl_prefix + version_nodot
        if freethreaded:
            abi += "t"
        abis = [abi]
    else:
        abis = ["none"]

    # Synthesize platform
    sys_platform = markers["sys_platform"]
    platform_machine = markers["platform_machine"]

    # Map architecture if needed
    arch = platform_machine.lower()
    if sys_platform == "darwin" and arch == "aarch64":
        arch = "arm64"
    elif sys_platform == "linux":
        if arch == "arm64":
            arch = "aarch64"
        elif arch in ("x86_32", "i386"):
            arch = "i686"

    platforms = ctx.attr.platforms
    if not platforms:
        platforms = []

        if sys_platform == "linux":
            libc = ctx.attr.libc
            if libc != "musl":
                for extra_libc_flag in ctx.attr._extra_libc_flags:
                    val = flag_value(extra_libc_flag)
                    if val == "musl":
                        libc = "musl"
                        break
                    if not libc and val == "glibc":
                        libc = "glibc"
            if libc == "glibc":
                # Defensive fallback; should not be needed since the string_flag
                # default is populated from configure_toolchains().
                max_glibc = flag_value(ctx.attr._glibc_version) or DEFAULT_GLIBC_VERSION
                version = max_glibc.split(".")
                minor = version[1] if len(version) > 1 else "17"
                platforms.append("manylinux_{}_{}_{}".format(version[0], minor, arch))
            elif libc == "musl":
                # Defensive fallback; see comment above.
                max_musl = flag_value(ctx.attr._musl_version) or DEFAULT_MUSL_VERSION
                version = max_musl.split(".")
                minor = version[1] if len(version) > 1 else "2"
                platforms.append("musllinux_{}_{}_{}".format(version[0], minor, arch))
            else:
                platforms.append("linux_" + arch)
        elif sys_platform == "darwin":
            # Defensive fallback chain; flag default comes from configure_toolchains().
            macos_ver = flag_value(ctx.attr._macos_version) or markers["platform_version"] or DEFAULT_MACOS_VERSION
            version = macos_ver.split(".")
            major = version[0]
            minor = version[1] if len(version) > 1 else "0"
            platforms.append("macosx_{}_{}_{}".format(major, minor, arch))
        elif sys_platform == "win32":
            if arch in ("x86_64", "amd64"):
                platforms.append("win_amd64")
            elif arch in ("x86", "x86_32", "i386", "i686"):
                platforms.append("win32")
            elif arch in ("arm64", "aarch64"):
                platforms.append("win_arm64")
            else:
                platforms.append(arch)
        else:
            platforms.append("any")

    tags = pypackaging.tags.get_supported(
        version = version_nodot,
        platforms = platforms,
        impl = impl_prefix,
        abis = abis,
    )
    tag_priority = pypackaging.tags.priority_map(tags)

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
            default = "",
            doc = "'yes' for free-threaded Python, 'no' for GIL Python, or '' to inherit from the resolved Python toolchain's PyRuntimeInfo.abi_flags.",
        ),
        "_glibc_version": attr.label(default = "@rules_pycross//pycross/settings:glibc_version"),
        "_macos_version": attr.label(default = "@rules_pycross//pycross/settings:macos_version"),
        "_musl_version": attr.label(default = "@rules_pycross//pycross/settings:musl_version"),
        "_extra_libc_flags": attr.label_list(default = EXTRA_LIBC_FLAGS),
    } | marker_value_attrs(),
    provides = [PycrossTargetPlatformInfo],
)
