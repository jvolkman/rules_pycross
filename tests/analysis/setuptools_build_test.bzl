"""Tests for setuptools_build"""

load("@rules_cc//cc:defs.bzl", "cc_library")
load("@rules_python//python:defs.bzl", "PyInfo")
load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:util.bzl", "util")

# buildifier: disable=bzl-visibility
load("//pycross/private:providers.bzl", "PycrossPackageInfo")

# buildifier: disable=bzl-visibility
load("//pycross/private/build/rules:setuptools_build.bzl", "setuptools_build")

def _mock_pkg_impl(ctx):
    return [
        PycrossPackageInfo(
            package_name = ctx.attr.package_name,
            package_version = ctx.attr.package_version,
        ),
        DefaultInfo(),
        PyInfo(has_py2_only_sources = False, has_py3_only_sources = True, transitive_sources = depset([])),
    ]

_mock_pkg = rule(
    implementation = _mock_pkg_impl,
    attrs = {
        "package_name": attr.string(),
        "package_version": attr.string(default = "1.0.0"),
    },
)

def _mock_sdist_impl(ctx):
    out = ctx.actions.declare_file(ctx.label.name + ".tar.gz")
    ctx.actions.write(out, "dummy")
    return [DefaultInfo(files = depset([out]))]

_mock_sdist = rule(implementation = _mock_sdist_impl)

def _test_setuptools_build_without_native_deps(name):
    util.helper_target(_mock_sdist, name = name + "_sdist")
    util.helper_target(
        setuptools_build,
        name = name + "_subject",
        sdist = name + "_sdist",
        native_deps = [],
    )
    analysis_test(name = name, target = name + "_subject", impl = _test_setuptools_build_without_native_deps_impl)

def _test_setuptools_build_without_native_deps_impl(env, target):
    # setuptools_build always runs wheel repair (for tag validation and
    # canonicalization) even without native_deps; raw_wheel holds the
    # unrepaired PycrossPep517Build output.
    wheel_dir = target[DefaultInfo].files.to_list()[0]
    action = env.expect.that_target(target).action_generating(wheel_dir.short_path)
    action.mnemonic().equals("PycrossRepairWheel")
    raw_wheel = target[OutputGroupInfo].raw_wheel.to_list()[0]
    env.expect.that_target(target).action_generating(raw_wheel.short_path).mnemonic().equals("PycrossPep517Build")

def _test_setuptools_build_with_repair(name):
    util.helper_target(_mock_sdist, name = name + "_sdist")
    util.helper_target(cc_library, name = name + "_cc_lib")
    util.helper_target(
        setuptools_build,
        name = name + "_subject",
        sdist = name + "_sdist",
        native_deps = [name + "_cc_lib"],
    )
    analysis_test(name = name, target = name + "_subject", impl = _test_setuptools_build_with_repair_impl)

# buildifier: disable=unused-variable
def _test_setuptools_build_with_repair_impl(env, target):
    wheel_dir = target[DefaultInfo].files.to_list()[0]
    action = env.expect.that_target(target).action_generating(wheel_dir.short_path)
    action.mnemonic().equals("PycrossRepairWheel")

def _test_setuptools_build_resources(name):
    util.helper_target(_mock_sdist, name = name + "_sdist")
    util.helper_target(
        setuptools_build,
        name = name + "_subject",
        sdist = name + "_sdist",
        resource_size = "medium",
    )
    analysis_test(name = name, target = name + "_subject", impl = _test_setuptools_build_resources_impl)

# buildifier: disable=unused-variable
def _test_setuptools_build_resources_impl(env, target):
    action = env.expect.that_target(target).action_named("PycrossPep517Build")
    action.env().contains_at_least({
        "MAKEFLAGS": "-j6",
    })

def _test_setuptools_build_with_repair_exclude_globs(name):
    util.helper_target(_mock_sdist, name = name + "_sdist")
    util.helper_target(
        setuptools_build,
        name = name + "_subject",
        sdist = name + "_sdist",
        repair_exclude_globs = ["libtorch*.so"],
    )
    analysis_test(name = name, target = name + "_subject", impl = _test_setuptools_build_with_repair_exclude_globs_impl)

# buildifier: disable=unused-variable
def _test_setuptools_build_with_repair_exclude_globs_impl(env, target):
    wheel_dir = target[DefaultInfo].files.to_list()[0]
    action = env.expect.that_target(target).action_generating(wheel_dir.short_path)
    action.mnemonic().equals("PycrossRepairWheel")
    action.argv().contains_at_least([
        "--exclude",
        "libtorch*.so",
    ]).in_order()

def _test_setuptools_build_missing_required_packages(name):
    util.helper_target(_mock_sdist, name = name + "_sdist")
    util.helper_target(
        setuptools_build,
        name = name + "_subject",
        sdist = name + "_sdist",
        required_build_packages = ["setuptools"],
        whldir_name = "setuptools-pkg-1.0.whldir",
        tags = ["manual"],
    )
    analysis_test(
        name = name,
        target = name + "_subject",
        impl = _test_setuptools_build_missing_required_packages_impl,
    )

def _test_setuptools_build_missing_required_packages_impl(env, target):
    wheel_dir = target[DefaultInfo].files.to_list()[0]
    action = env.expect.that_target(target).action_generating(wheel_dir.short_path)
    action.mnemonic().equals("PycrossSdistBuildConfigError")
    action.env().contains_exactly({
        "PYCROSS_ERROR": "Cannot build {}_sdist.tar.gz from source:\n".format(target.label.name.removesuffix("_subject")) +
                         "Missing required build-system packages: setuptools. " +
                         "These are listed in build-system.requires but are not present in build_deps or tool_deps. " +
                         "Make sure they are included in your lockfile or configured via build_tools_repo.",
    })
    env.expect.that_bool(
        any([a.mnemonic == "PycrossPep517Build" for a in target.actions]),
    ).equals(False)

def _test_setuptools_build_modern_setuptools_satisfies_wheel(name):
    util.helper_target(_mock_sdist, name = name + "_sdist")
    util.helper_target(_mock_pkg, name = name + "_setuptools", package_name = "setuptools", package_version = "75.1.0")
    util.helper_target(
        setuptools_build,
        name = name + "_subject",
        sdist = name + "_sdist",
        tool_deps = [name + "_setuptools"],
        required_build_packages = ["setuptools", "wheel"],
    )
    analysis_test(
        name = name,
        target = name + "_subject",
        impl = _test_setuptools_build_modern_setuptools_satisfies_wheel_impl,
    )

def _test_setuptools_build_modern_setuptools_satisfies_wheel_impl(env, target):
    raw_wheel = target[OutputGroupInfo].raw_wheel.to_list()[0]
    env.expect.that_target(target).action_generating(raw_wheel.short_path).mnemonic().equals("PycrossPep517Build")

def _test_setuptools_build_old_setuptools_requires_wheel(name):
    util.helper_target(_mock_sdist, name = name + "_sdist")
    util.helper_target(_mock_pkg, name = name + "_setuptools", package_name = "setuptools", package_version = "69.5.1")
    util.helper_target(
        setuptools_build,
        name = name + "_subject",
        sdist = name + "_sdist",
        tool_deps = [name + "_setuptools"],
        required_build_packages = ["setuptools", "wheel"],
        tags = ["manual"],
    )
    analysis_test(
        name = name,
        target = name + "_subject",
        impl = _test_setuptools_build_old_setuptools_requires_wheel_impl,
    )

def _test_setuptools_build_old_setuptools_requires_wheel_impl(env, target):
    wheel_dir = target[DefaultInfo].files.to_list()[0]
    action = env.expect.that_target(target).action_generating(wheel_dir.short_path)
    action.mnemonic().equals("PycrossSdistBuildConfigError")
    action.env().contains_exactly({
        "PYCROSS_ERROR": "Cannot build {}_sdist.tar.gz from source:\n".format(target.label.name.removesuffix("_subject")) +
                         "Missing required build-system packages: wheel. " +
                         "These are listed in build-system.requires but are not present in build_deps or tool_deps. " +
                         "Make sure they are included in your lockfile or configured via build_tools_repo.",
    })

def setuptools_build_test_suite(name):
    test_suite(
        name = name,
        tests = [
            _test_setuptools_build_without_native_deps,
            _test_setuptools_build_with_repair,
            _test_setuptools_build_resources,
            _test_setuptools_build_with_repair_exclude_globs,
            _test_setuptools_build_missing_required_packages,
            _test_setuptools_build_modern_setuptools_satisfies_wheel,
            _test_setuptools_build_old_setuptools_requires_wheel,
        ],
    )
