"""Analysis tests for `pycross_lazy_wheel_alias` and lazy wheel rule resets."""

load("@bazel_skylib//rules:common_settings.bzl", "string_flag")
load("@rules_python//python:py_info.bzl", "PyInfo")
load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:util.bzl", "util")

# buildifier: disable=bzl-visibility
load(
    "//pycross/private:lazy_alias.bzl",
    "pycross_lazy_wheel_alias",
    "pycross_lazy_wheel_library",
    "pycross_lazy_wheel_metadata",
)

# buildifier: disable=bzl-visibility
load(
    "//pycross/private:providers.bzl",
    "PycrossExtractedWheelInfo",
    "PycrossPackageInfo",
    "PycrossUnsupportedWheelInfo",
)

_PairInfo = provider(
    doc = "Direct and lazy target references plus the un-transitioned caller bin_dir.",
    fields = ["caller_bin_dir", "direct_lib", "lazy_lib", "direct_meta", "lazy_meta"],
)

def _pair_impl(ctx):
    return [
        DefaultInfo(),
        _PairInfo(
            caller_bin_dir = ctx.bin_dir.path,
            direct_lib = ctx.attr.direct_lib,
            lazy_lib = ctx.attr.lazy_lib,
            direct_meta = ctx.attr.direct_meta,
            lazy_meta = ctx.attr.lazy_meta,
        ),
    ]

_pair = rule(
    implementation = _pair_impl,
    attrs = {
        "direct_lib": attr.label(mandatory = True),
        "lazy_lib": attr.label(mandatory = True),
        "direct_meta": attr.label(mandatory = True),
        "lazy_meta": attr.label(mandatory = True),
    },
)

def _make_stub_wheel(name, pkg_name):
    whl = name + "_whl"
    meta = name + "_meta"
    lib = name + "_lib"
    util.helper_target(
        native.genrule,
        name = whl,
        outs = [name + "/" + pkg_name + "-1.0.0-py3-none-any.whl"],
        cmd = "touch $@",
    )
    util.helper_target(
        pycross_lazy_wheel_metadata,
        name = meta,
        wheel = ":" + whl,
        site_paths = [pkg_name],
    )
    util.helper_target(
        pycross_lazy_wheel_library,
        name = lib,
        wheel = ":" + meta,
        package_name = pkg_name,
        package_version = "1.0.0",
        site_paths = [pkg_name],
    )
    return ":" + meta, ":" + lib

def _test_forwards_providers_and_resets_config_impl(env, target):
    pair = target[_PairInfo]
    direct_lib = pair.direct_lib
    lazy_lib = pair.lazy_lib
    direct_meta = pair.direct_meta
    lazy_meta = pair.lazy_meta

    for provider in (PyInfo, PycrossExtractedWheelInfo, PycrossPackageInfo, OutputGroupInfo):
        env.expect.that_bool(provider in lazy_lib).equals(True)
    env.expect.that_str(lazy_lib[PycrossPackageInfo].package_name).equals("fake")
    env.expect.that_bool(hasattr(lazy_lib[OutputGroupInfo], "dist_info")).equals(True)

    # Resetting `//pycross/private:lazy_wheel` on entry restores the exact un-transitioned
    # caller configuration (no ST-<hash> split) and shares the exact output File and runfiles.
    lazy_out = lazy_lib[DefaultInfo].files.to_list()[0]
    direct_out = direct_lib[DefaultInfo].files.to_list()[0]
    env.expect.that_str(lazy_out.root.path).equals(pair.caller_bin_dir)
    env.expect.that_str(lazy_out.path).equals(direct_out.path)
    env.expect.that_bool(
        lazy_lib[PycrossExtractedWheelInfo].site_packages == direct_lib[PycrossExtractedWheelInfo].site_packages,
    ).equals(True)
    env.expect.that_collection([f.path for f in lazy_lib[DefaultInfo].default_runfiles.files.to_list()]).contains_exactly(
        [f.path for f in direct_lib[DefaultInfo].default_runfiles.files.to_list()],
    )

    # Metadata target forwards DefaultInfo + PycrossPackageInfo without PyInfo and resets config.
    env.expect.that_bool(PycrossPackageInfo in lazy_meta).equals(True)
    env.expect.that_bool(PyInfo in lazy_meta).equals(False)
    env.expect.that_collection(lazy_meta[PycrossPackageInfo].site_paths).contains_exactly(["fake"])
    lazy_meta_out = lazy_meta[DefaultInfo].files.to_list()[0]
    env.expect.that_str(lazy_meta_out.root.path).equals(pair.caller_bin_dir)
    env.expect.that_str(lazy_meta_out.path).equals(
        direct_meta[DefaultInfo].files.to_list()[0].path,
    )

def _test_forwards_providers_and_resets_config(name):
    meta, lib = _make_stub_wheel(name, "fake")
    patch = name + "_patch"
    util.helper_target(native.genrule, name = patch, outs = [name + ".patch"], cmd = "touch $@")
    util.helper_target(
        pycross_lazy_wheel_alias,
        name = name + "_lazy_lib",
        wheels = {"//conditions:default": lib},
        patches = [":" + patch],
    )
    util.helper_target(
        pycross_lazy_wheel_alias,
        name = name + "_lazy_meta",
        wheels = {"//conditions:default": meta},
    )
    util.helper_target(
        _pair,
        name = name + "_subject",
        direct_lib = lib,
        lazy_lib = ":" + name + "_lazy_lib",
        direct_meta = meta,
        lazy_meta = ":" + name + "_lazy_meta",
    )
    analysis_test(
        name = name,
        target = ":" + name + "_subject",
        impl = _test_forwards_providers_and_resets_config_impl,
    )

def _setup_branched_alias(prefix):
    flag = prefix + "_mode"
    util.helper_target(string_flag, name = flag, build_setting_default = "default")
    util.helper_target(native.config_setting, name = prefix + "_is_remote", flag_values = {":" + flag: "remote"})
    util.helper_target(native.config_setting, name = prefix + "_is_local", flag_values = {":" + flag: "local"})
    _, remote_lib = _make_stub_wheel(prefix + "_r", "remote")
    _, local_lib = _make_stub_wheel(prefix + "_l", "local")
    _, sdist_lib = _make_stub_wheel(prefix + "_s", "sdist")
    subject = prefix + "_subject"
    util.helper_target(
        pycross_lazy_wheel_alias,
        name = subject,
        wheels = {":" + prefix + "_is_remote": remote_lib},
        eager = {":" + prefix + "_is_local": local_lib},
        fallback = sdist_lib,
    )
    return str(native.package_relative_label(":" + flag)), ":" + subject

def _make_branch_test(expected_pkg):
    def _impl(env, target):
        env.expect.that_str(target[PycrossPackageInfo].package_name).equals(expected_pkg)

    return _impl

_test_branch_remote_impl = _make_branch_test("remote")
_test_branch_local_impl = _make_branch_test("local")
_test_branch_fallback_impl = _make_branch_test("sdist")

def _test_branch_remote(name):
    flag, subject = _setup_branched_alias(name)
    analysis_test(name = name, target = subject, config_settings = {flag: "remote"}, impl = _test_branch_remote_impl)

def _test_branch_local(name):
    flag, subject = _setup_branched_alias(name)
    analysis_test(name = name, target = subject, config_settings = {flag: "local"}, impl = _test_branch_local_impl)

def _test_branch_fallback(name):
    flag, subject = _setup_branched_alias(name)
    analysis_test(name = name, target = subject, config_settings = {flag: "default"}, impl = _test_branch_fallback_impl)

def _test_no_match_error_deferred_impl(env, target):
    env.expect.that_bool(PyInfo in target).equals(True)
    env.expect.that_bool(PycrossUnsupportedWheelInfo in target).equals(True)
    env.expect.that_str(target[PycrossUnsupportedWheelInfo].package).equals("")
    env.expect.that_collection(target[DefaultInfo].files.to_list()).has_size(1)

def _test_no_match_error_deferred(name):
    flag = name + "_mode"
    util.helper_target(string_flag, name = flag, build_setting_default = "miss")
    util.helper_target(native.config_setting, name = name + "_hit", flag_values = {":" + flag: "hit"})
    _, remote_lib = _make_stub_wheel(name + "_r", "nomatch")
    util.helper_target(
        pycross_lazy_wheel_alias,
        name = name + "_subject",
        wheels = {":" + name + "_hit": remote_lib},
        fallback = "//pycross/private:no_match_error",
    )
    analysis_test(
        name = name,
        target = ":" + name + "_subject",
        config_settings = {
            str(Label("//pycross/settings:unavailable_package_mode")): "fail_at_execution",
        },
        impl = _test_no_match_error_deferred_impl,
    )

def _test_incompatible_fallback_ignored_on_hit_impl(env, target):
    env.expect.that_str(target[PycrossPackageInfo].package_name).equals("hit")
    env.expect.that_bool(PycrossUnsupportedWheelInfo in target).equals(False)

def _test_incompatible_fallback_ignored_on_hit(name):
    flag = name + "_mode"
    util.helper_target(string_flag, name = flag, build_setting_default = "hit")
    util.helper_target(native.config_setting, name = name + "_hit", flag_values = {":" + flag: "hit"})
    _, remote_lib = _make_stub_wheel(name + "_r", "hit")
    util.helper_target(
        pycross_lazy_wheel_alias,
        name = name + "_subject",
        wheels = {":" + name + "_hit": remote_lib},
        fallback = "//pycross/private:no_match_error",
    )
    analysis_test(
        name = name,
        target = ":" + name + "_subject",
        impl = _test_incompatible_fallback_ignored_on_hit_impl,
    )

_IncompatProbeInfo = provider(
    doc = "Records whether an aspect saw the lazy alias analyzed as compatible.",
    fields = ["analyzed"],
)

def _incompat_probe_impl(_target, ctx):
    return [_IncompatProbeInfo(analyzed = PycrossUnsupportedWheelInfo in ctx.attr._alias or PyInfo in ctx.attr._alias)]

_incompat_probe_aspect = aspect(
    implementation = _incompat_probe_impl,
    attrs = {
        "_alias": attr.label(default = Label("//tests/analysis:_lazy_alias_incompat_subject")),
    },
)

def _test_lazy_alias_no_match_error_incompatible_impl(env, target):
    env.expect.that_bool(target[_IncompatProbeInfo].analyzed).equals(False)

def _test_lazy_alias_no_match_error_incompatible(name):
    flag = name + "_mode"
    util.helper_target(string_flag, name = flag, build_setting_default = "miss")
    util.helper_target(native.config_setting, name = name + "_hit", flag_values = {":" + flag: "hit"})
    _, remote_lib = _make_stub_wheel(name + "_r", "incompat")
    util.helper_target(
        pycross_lazy_wheel_alias,
        name = "_lazy_alias_incompat_subject",
        wheels = {":" + name + "_hit": remote_lib},
        fallback = "//pycross/private:no_match_error",
    )
    util.helper_target(native.filegroup, name = name + "_holder", srcs = [])
    analysis_test(
        name = name,
        target = ":" + name + "_holder",
        extra_target_under_test_aspects = [_incompat_probe_aspect],
        impl = _test_lazy_alias_no_match_error_incompatible_impl,
    )

def lazy_alias_test_suite(name):
    """Registers the `pycross_lazy_wheel_alias` analysis test suite.

    Args:
        name: Name of the test suite target.
    """
    test_suite(
        name = name,
        tests = [
            _test_forwards_providers_and_resets_config,
            _test_branch_remote,
            _test_branch_local,
            _test_branch_fallback,
            _test_no_match_error_deferred,
            _test_incompatible_fallback_ignored_on_hit,
            _test_lazy_alias_no_match_error_incompatible,
        ],
    )
