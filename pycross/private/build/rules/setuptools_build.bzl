"""Implementation of the setuptools_build rule."""

load("@pypackaging.bzl", "pypackaging")
load("//pycross/private:providers.bzl", "PycrossPackageInfo")
load("//pycross/private/build:transitions.bzl", "pycross_exec_platform_transition")
load("//pycross/private/build/actions:cc_layer.bzl", "extract_cc_layer")
load(":common_attrs.bzl", "CC_BUILD_ATTRS", "CC_FRAGMENTS", "CC_TOOLCHAINS", "CC_TOOLCHAIN_ATTRS", "COMMON_BUILD_ATTRS", "COMMON_TOOLCHAINS", "REPAIR_BUILD_ATTRS", "defer_build_error", "group_tool_deps", "resolve_path_tools", "run_wheel_build")

_SETUPTOOLS_BUNDLED_WHEEL_SPEC = pypackaging.specifiers.parse_set(">=70.1")

def _missing_required_build_packages(ctx, tool_executables):
    if not ctx.attr.required_build_packages:
        return []

    available = {pypackaging.utils.canonicalize_name(t.name): True for t in tool_executables}
    setuptools_has_bdist_wheel = False
    for dep in list(ctx.attr.build_deps) + list(ctx.attr.tool_deps):
        if PycrossPackageInfo not in dep:
            continue
        info = dep[PycrossPackageInfo]
        pkg_name = pypackaging.utils.canonicalize_name(info.package_name)
        available[pkg_name] = True
        if (
            pkg_name == "setuptools" and
            info.package_version and
            pypackaging.version.try_parse(info.package_version) != None and
            pypackaging.specifiers.set_contains(_SETUPTOOLS_BUNDLED_WHEEL_SPEC, info.package_version)
        ):
            setuptools_has_bdist_wheel = True

    return [
        pkg
        for pkg in ctx.attr.required_build_packages
        if pkg not in available and not (pkg == "wheel" and setuptools_has_bdist_wheel)
    ]

def _setuptools_build_impl(ctx):
    tool_executables = resolve_path_tools(ctx)
    missing = _missing_required_build_packages(ctx, tool_executables)
    if missing:
        return defer_build_error(ctx, [
            "Missing required build-system packages: {}. ".format(", ".join(missing)) +
            "These are listed in build-system.requires but are not present in build_deps or tool_deps. " +
            "Make sure they are included in your lockfile or configured via build_tools_repo.",
        ])

    cc_layer = extract_cc_layer(
        ctx,
        native_deps = ctx.attr.native_deps,
        copts = ctx.attr.copts,
        linkopts = ctx.attr.linkopts,
    )

    tool_deps = group_tool_deps(ctx.attr.tool_deps)

    # Inject setuptools and wheel from tool_deps when present. Builds run in an
    # isolated venv (--without-pip), so sdist_repo populates required_build_packages
    # to reject missing build requirements with a deferred configuration error.
    additional_build_deps = []
    if "setuptools" in tool_deps:
        additional_build_deps.extend(tool_deps["setuptools"])
    if "wheel" in tool_deps:
        additional_build_deps.extend(tool_deps["wheel"])

    return run_wheel_build(
        ctx,
        builder = ctx.attr._builder,
        additional_build_deps = additional_build_deps,
        tool_executables = tool_executables,
        layers = [cc_layer],
        repair_deps = tool_deps.get("repairwheel", []),
    )

setuptools_build = rule(
    implementation = _setuptools_build_impl,
    attrs = COMMON_BUILD_ATTRS | CC_BUILD_ATTRS | CC_TOOLCHAIN_ATTRS | REPAIR_BUILD_ATTRS | {
        "required_build_packages": attr.string_list(
            doc = "PEP 503 normalized names of packages required by build-system.requires. " +
                  "Used to validate that all needed build tools are present in build_deps or tool_deps.",
        ),
        "tool_deps": attr.label_list(
            doc = "Python build tool packages (`setuptools` and `wheel`). " +
                  "The generated `@<repo>//_backend` macro fills these in from the lock file.",
            cfg = pycross_exec_platform_transition,
        ),
        "_builder": attr.label(
            default = "//pycross/private/build/tools:pep517_builder",
            executable = True,
            cfg = "exec",
        ),
    },
    toolchains = COMMON_TOOLCHAINS + CC_TOOLCHAINS,
    fragments = CC_FRAGMENTS,
)
