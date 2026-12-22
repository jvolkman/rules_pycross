"""Module docstring for tests."""

load("@bazel_skylib//rules:common_settings.bzl", "BuildSettingInfo")
load("@rules_python//python:py_info.bzl", "PyInfo")

# buildifier: disable=bzl-visibility
load("@rules_python//python/private:py_info.bzl", "VenvSymlinkKind")
load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:truth.bzl", "matching")
load("@rules_testing//lib:util.bzl", "util")

# buildifier: disable=bzl-visibility
load("//pycross/private:dist_info.bzl", "pycross_dist_info")

# buildifier: disable=bzl-visibility
load("//pycross/private:modules_mapping.bzl", "pycross_modules_mapping")

# buildifier: disable=bzl-visibility
load("//pycross/private:patch_wheel.bzl", "pycross_patch_wheel")

# buildifier: disable=bzl-visibility
load("//pycross/private:providers.bzl", "PycrossExtractedWheelInfo", "PycrossPackageInfo", "PycrossUnsupportedWheelInfo")

# buildifier: disable=bzl-visibility
load("//pycross/private:proxy.bzl", "format_proxy_label_for_testing", "make_library_proxy_rule", "pycross_file_proxy", "pycross_library_proxy", "pycross_thin_library_proxy")

# buildifier: disable=bzl-visibility
load("//pycross/private:py_providers.bzl", "PY_COMMON_ATTRS")

# buildifier: disable=bzl-visibility
load("//pycross/private:variant_resolver.bzl", "pycross_no_variant_selected")

# buildifier: disable=bzl-visibility
load("//pycross/private:wheel_dir.bzl", "pycross_wheel_dir")

# buildifier: disable=bzl-visibility
load(
    "//pycross/private:wheel_library.bzl",
    "is_excluded_path_for_testing",
    "pycross_wheel_library",
    "pycross_wheel_metadata",
)

# buildifier: disable=bzl-visibility
load("//pycross/private:wheel_zipimport_library.bzl", "pycross_wheel_zipimport_library")

# buildifier: disable=bzl-visibility
load("//pycross/private/build:wheel_cc_import.bzl", "pycross_wheel_cc_import")

def _test_pycross_wheel_library_basic(name):
    # Dummy wheel file
    util.helper_target(
        native.filegroup,
        name = name + "_wheel",
        srcs = ["test-1.0-py3-none-any.whl"],
    )

    util.helper_target(
        pycross_wheel_library,
        name = name + "_subject",
        wheel = name + "_wheel",
        package_name = "Foo-Bar",
        package_version = "1.0",
    )

    analysis_test(
        name = name,
        target = name + "_subject",
        impl = _test_pycross_wheel_library_basic_impl,
    )

# buildifier: disable=unused-variable
def _test_pycross_wheel_library_basic_impl(env, target):
    # Check that it returns PycrossExtractedWheelInfo
    env.expect.that_target(target).has_provider(PycrossExtractedWheelInfo)

    extracted_info = target[PycrossExtractedWheelInfo]

    # Assert site_packages is a TreeArtifact. We can check if it's a directory.
    env.expect.that_bool(extracted_info.site_packages.is_directory).equals(True)

    action = env.expect.that_target(target).action_generating(extracted_info.site_packages.short_path)
    action.argv().contains_at_least(["--dist-info-dir", "foo_bar-1.0.dist-info"])

    # Check that it returns PycrossPackageInfo
    env.expect.that_target(target).has_provider(PycrossPackageInfo)

    # Assert package details
    if PycrossPackageInfo in target:
        env.expect.that_str(target[PycrossPackageInfo].package_name).equals("Foo-Bar")
        env.expect.that_str(target[PycrossPackageInfo].package_version).equals("1.0")

def _test_pycross_wheel_library_no_package_name(name):
    util.helper_target(
        native.filegroup,
        name = name + "_wheel",
        srcs = ["test-1.0-py3-none-any.whl"],
    )
    util.helper_target(
        pycross_wheel_library,
        name = name + "_subject",
        wheel = name + "_wheel",
    )

    analysis_test(
        name = name,
        target = name + "_subject",
        impl = _test_pycross_wheel_library_no_package_name_impl,
    )

# buildifier: disable=unused-variable
def _test_pycross_wheel_library_no_package_name_impl(env, target):
    env.expect.that_target(target).has_provider(PycrossExtractedWheelInfo)

    extracted_info = target[PycrossExtractedWheelInfo]
    action = env.expect.that_target(target).action_generating(extracted_info.site_packages.short_path)
    env.expect.that_bool("--dist-info-dir" in action.actual.argv).equals(False)

    # PycrossPackageInfo should not be present
    env.expect.that_bool(PycrossPackageInfo in target).equals(False)

def _test_pycross_wheel_library_no_match_deferred(name):
    util.helper_target(
        pycross_wheel_library,
        name = name + "_subject",
        wheel = "//pycross/private:no_match_error",
        package_name = "unsupported_pkg",
        package_version = "1.0",
    )
    analysis_test(
        name = name,
        target = name + "_subject",
        config_settings = {
            str(Label("//pycross/settings:unavailable_package_mode")): "fail_at_execution",
        },
        impl = _test_pycross_wheel_library_no_match_deferred_impl,
    )

# buildifier: disable=unused-variable
def _test_pycross_wheel_library_no_match_deferred_impl(env, target):
    env.expect.that_target(target).has_provider(PycrossExtractedWheelInfo)
    env.expect.that_target(target).has_provider(PycrossPackageInfo)
    env.expect.that_target(target).has_provider(PycrossUnsupportedWheelInfo)

    extracted_info = target[PycrossExtractedWheelInfo]
    action = env.expect.that_target(target).action_generating(extracted_info.site_packages.short_path)
    action.mnemonic().equals("PycrossUnsupportedWheel")
    action.env().contains_exactly({
        "PYCROSS_ERROR": "No compatible wheel is available for unsupported_pkg@1.0 in the selected target environment.",
    })

def _test_pycross_wheel_dir_no_match_deferred(name):
    util.helper_target(
        pycross_wheel_dir,
        name = name + "_subject",
        src = "//pycross/private:no_match_error",
        whldir_name = "unsupported_pkg-1.0.whldir",
    )
    analysis_test(
        name = name,
        target = name + "_subject",
        config_settings = {
            str(Label("//pycross/settings:unavailable_package_mode")): "fail_at_execution",
        },
        impl = _test_pycross_wheel_dir_no_match_deferred_impl,
    )

# buildifier: disable=unused-variable
def _test_pycross_wheel_dir_no_match_deferred_impl(env, target):
    wheel_dir = target[DefaultInfo].files.to_list()[0]
    env.expect.that_bool(wheel_dir.is_directory).equals(True)
    action = env.expect.that_target(target).action_generating(wheel_dir.short_path)
    action.mnemonic().equals("PycrossUnsupportedWheel")

    # Generated wheel_dir targets are named by package key, which the message uses.
    action.env().contains_exactly({
        "PYCROSS_ERROR": "No compatible wheel is available for {} in the selected target environment.".format(target.label.name),
    })

    # The marker is forwarded so downstream rules can report the package too.
    env.expect.that_target(target).has_provider(PycrossUnsupportedWheelInfo)

def _test_pycross_wheel_dir_basic(name):
    util.helper_target(
        native.filegroup,
        name = name + "_wheel",
        srcs = ["test-1.0-py3-none-any.whl"],
    )
    util.helper_target(
        pycross_wheel_dir,
        name = name + "_subject",
        src = name + "_wheel",
        whldir_name = "test-1.0.whldir",
    )
    analysis_test(
        name = name,
        target = name + "_subject",
        impl = _test_pycross_wheel_dir_basic_impl,
    )

def _test_pycross_wheel_dir_basic_impl(env, target):
    wheel_dir = target[DefaultInfo].files.to_list()[0]
    env.expect.that_bool(wheel_dir.is_directory).equals(True)
    action = env.expect.that_target(target).action_generating(wheel_dir.short_path)
    action.mnemonic().equals("PycrossWheelDir")
    action.argv().contains("wrap-wheel")
    action.argv().contains(wheel_dir.path)

# ── no_match_error compatibility probe ──────────────────────────────
#
# An incompatible target cannot be the subject of an analysis test (the test
# itself becomes incompatible and is skipped). Instead, mirror the scenario from
# issue #299: an aspect whose implicit attribute points at no_match_error. Bazel
# does not propagate incompatibility through aspect attributes; the aspect just
# sees a stub target without the rule's providers. So the presence of
# PycrossUnsupportedWheelInfo tells us whether no_match_error was analyzed
# (compatible) or not (incompatible).

_NoMatchProbeInfo = provider(
    doc = "Records what an aspect observed about //pycross/private:no_match_error.",
    fields = {"analyzed": "bool: whether no_match_error was analyzed (i.e. compatible)."},
)

def _no_match_probe_aspect_impl(target, ctx):  # buildifier: disable=unused-variable
    return [_NoMatchProbeInfo(
        analyzed = PycrossUnsupportedWheelInfo in ctx.attr._no_match_error,
    )]

_no_match_probe_aspect = aspect(
    implementation = _no_match_probe_aspect_impl,
    attrs = {
        "_no_match_error": attr.label(default = Label("//pycross/private:no_match_error")),
    },
)

def _no_match_probe_subject(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])

def _test_no_match_error_incompatible_by_default(name):
    _no_match_probe_subject(name)
    analysis_test(
        name = name,
        target = name + "_subject",
        extra_target_under_test_aspects = [_no_match_probe_aspect],
        impl = _test_no_match_error_incompatible_by_default_impl,
    )

def _test_no_match_error_incompatible_by_default_impl(env, target):
    env.expect.that_bool(target[_NoMatchProbeInfo].analyzed).equals(False)

def _test_no_match_error_compatible_when_deferred(name):
    _no_match_probe_subject(name)
    analysis_test(
        name = name,
        target = name + "_subject",
        extra_target_under_test_aspects = [_no_match_probe_aspect],
        config_settings = {
            str(Label("//pycross/settings:unavailable_package_mode")): "fail_at_execution",
        },
        impl = _test_no_match_error_compatible_when_deferred_impl,
    )

def _test_no_match_error_compatible_when_deferred_impl(env, target):
    env.expect.that_bool(target[_NoMatchProbeInfo].analyzed).equals(True)

def _test_pycross_library_proxy_no_match_deferred(name):
    util.helper_target(
        pycross_library_proxy,
        name = name + "_proxy",
        actual = "//pycross/private:no_match_error",
    )
    util.helper_target(
        pycross_library_proxy,
        name = name + "_subject",
        actual = ":" + name + "_proxy",
    )
    analysis_test(
        name = name,
        target = name + "_subject",
        config_settings = {
            str(Label("//pycross/settings:unavailable_package_mode")): "fail_at_execution",
        },
        impl = _test_pycross_library_proxy_no_match_deferred_impl,
    )

# buildifier: disable=unused-variable
def _test_pycross_library_proxy_no_match_deferred_impl(env, target):
    env.expect.that_target(target).has_provider(PycrossUnsupportedWheelInfo)

    # The failing output must be present in default_runfiles so a downstream
    # py_binary / py_test depending on a fork-select proxy whose branches all
    # fall through to no_match_error triggers the deferred failure action at
    # build time instead of succeeding with an empty environment.
    runfile_names = [f.basename for f in target[DefaultInfo].default_runfiles.files.to_list()]
    env.expect.that_bool(any([n.startswith("_unsupported_") and n.endswith(".out") for n in runfile_names])).equals(True)

    # The inner _proxy already contextualized the sentinel, so _subject forwards it
    # without registering a duplicate PycrossUnsupportedPackage action.
    env.expect.that_str(target[PycrossUnsupportedWheelInfo].package).contains("_proxy")
    actions = [a for a in target.actions if a.mnemonic == "PycrossUnsupportedPackage"]
    env.expect.that_int(len(actions)).equals(0)

def _test_pycross_file_proxy_preserves_wheel_dir_unsupported(name):
    util.helper_target(
        pycross_wheel_dir,
        name = name + "_whldir",
        src = "//pycross/private:no_match_error",
        whldir_name = name + ".whldir",
    )
    util.helper_target(
        pycross_file_proxy,
        name = name + "_subject",
        actual = ":" + name + "_whldir",
    )
    analysis_test(
        name = name,
        target = name + "_subject",
        config_settings = {
            str(Label("//pycross/settings:unavailable_package_mode")): "fail_at_execution",
        },
        impl = _test_pycross_file_proxy_preserves_wheel_dir_unsupported_impl,
    )

def _test_pycross_file_proxy_preserves_wheel_dir_unsupported_impl(env, target):
    env.expect.that_target(target).has_provider(PycrossUnsupportedWheelInfo)
    env.expect.that_str(target[PycrossUnsupportedWheelInfo].package).contains("_whldir")
    out_files = target[DefaultInfo].files.to_list()
    env.expect.that_int(len(out_files)).equals(1)
    env.expect.that_bool(out_files[0].is_directory).equals(True)
    env.expect.that_int(len([a for a in target.actions if a.mnemonic == "PycrossUnsupportedPackage"])).equals(0)

def _test_pycross_library_proxy_preserves_wheel_library_unsupported(name):
    util.helper_target(
        pycross_wheel_library,
        name = name + "_lib",
        wheel = "//pycross/private:no_match_error",
    )
    util.helper_target(
        pycross_library_proxy,
        name = name + "_subject",
        actual = ":" + name + "_lib",
    )
    analysis_test(
        name = name,
        target = name + "_subject",
        config_settings = {
            str(Label("//pycross/settings:unavailable_package_mode")): "fail_at_execution",
        },
        impl = _test_pycross_library_proxy_preserves_wheel_library_unsupported_impl,
    )

def _test_pycross_library_proxy_preserves_wheel_library_unsupported_impl(env, target):
    env.expect.that_target(target).has_provider(PycrossUnsupportedWheelInfo)
    env.expect.that_target(target).has_provider(PycrossExtractedWheelInfo)
    env.expect.that_target(target).has_provider(OutputGroupInfo)
    env.expect.that_str(target[PycrossUnsupportedWheelInfo].package).contains("_lib")
    env.expect.that_int(len([a for a in target.actions if a.mnemonic == "PycrossUnsupportedPackage"])).equals(0)

_ProxyAttrsProbeInfo = provider(
    doc = "Records attribute presence on a proxy rule target.",
    fields = {
        "has_deps": "bool: whether the rule defines a `deps` attribute.",
        "has_py_common_attrs": "bool: whether the rule defines any PY_COMMON_ATTRS attribute.",
    },
)

def _proxy_attrs_probe_aspect_impl(target, ctx):  # buildifier: disable=unused-variable
    return [_ProxyAttrsProbeInfo(
        has_deps = hasattr(ctx.rule.attr, "deps"),
        has_py_common_attrs = any([hasattr(ctx.rule.attr, attr_name) for attr_name in PY_COMMON_ATTRS]),
    )]

_proxy_attrs_probe_aspect = aspect(
    implementation = _proxy_attrs_probe_aspect_impl,
)

def _test_pycross_thin_library_proxy_forwards_providers(name):
    util.helper_target(
        native.filegroup,
        name = name + "_wheel",
        srcs = ["test-1.0-py3-none-any.whl"],
    )
    util.helper_target(
        pycross_wheel_library,
        name = name + "_lib",
        wheel = name + "_wheel",
        package_name = "Foo-Bar",
        package_version = "1.0",
    )
    util.helper_target(
        pycross_thin_library_proxy,
        name = name + "_subject",
        actual = ":" + name + "_lib",
    )
    analysis_test(
        name = name,
        target = name + "_subject",
        extra_target_under_test_aspects = [_proxy_attrs_probe_aspect],
        impl = _test_pycross_thin_library_proxy_forwards_providers_impl,
    )

def _test_pycross_thin_library_proxy_forwards_providers_impl(env, target):
    env.expect.that_target(target).has_provider(PyInfo)
    env.expect.that_bool(bool(target[PyInfo].transitive_sources.to_list())).equals(True)
    env.expect.that_target(target).has_provider(PycrossExtractedWheelInfo)
    env.expect.that_bool(target[PycrossExtractedWheelInfo].site_packages.is_directory).equals(True)
    env.expect.that_target(target).has_provider(PycrossPackageInfo)
    env.expect.that_str(target[PycrossPackageInfo].package_name).equals("Foo-Bar")
    env.expect.that_str(target[PycrossPackageInfo].package_version).equals("1.0")
    env.expect.that_target(target).has_provider(OutputGroupInfo)
    dist_info_files = [f.basename for f in target[OutputGroupInfo].dist_info.to_list()]
    env.expect.that_collection(dist_info_files).contains("entry_points.txt")

    attrs_info = target[_ProxyAttrsProbeInfo]
    env.expect.that_bool(attrs_info.has_deps).equals(False)
    env.expect.that_bool(attrs_info.has_py_common_attrs).equals(False)

def _test_pycross_thin_library_proxy_no_match_deferred(name):
    util.helper_target(
        pycross_thin_library_proxy,
        name = name + "_subject",
        actual = "//pycross/private:no_match_error",
    )
    analysis_test(
        name = name,
        target = name + "_subject",
        config_settings = {
            str(Label("//pycross/settings:unavailable_package_mode")): "fail_at_execution",
        },
        impl = _test_pycross_thin_library_proxy_no_match_deferred_impl,
    )

def _test_pycross_thin_library_proxy_no_match_deferred_impl(env, target):
    env.expect.that_target(target).has_provider(PycrossUnsupportedWheelInfo)
    env.expect.that_str(target[PycrossUnsupportedWheelInfo].package).equals(str(target.label))
    actions = [a for a in target.actions if a.mnemonic == "PycrossUnsupportedPackage"]
    env.expect.that_int(len(actions)).equals(1)
    env.expect.that_str(actions[0].env.get("PYCROSS_ERROR", "")).contains(str(target.label))
    runfile_names = [f.basename for f in target[DefaultInfo].default_runfiles.files.to_list()]
    env.expect.that_bool(any([n.startswith("_unsupported_") and n.endswith(".out") for n in runfile_names])).equals(True)

def _test_no_variant_selected_fails_by_default(name):
    util.helper_target(
        pycross_no_variant_selected,
        name = name + "_subject",
        message = "No uv conflict variant selected. Set one of the _variants flags on your pycross repo: extra_a, extra_b",
    )
    analysis_test(
        name = name,
        target = name + "_subject",
        expect_failure = True,
        impl = _test_no_variant_selected_fails_by_default_impl,
    )

# buildifier: disable=unused-variable
def _test_no_variant_selected_fails_by_default_impl(env, target):
    env.expect.that_target(target).failures().contains_predicate(
        matching.contains("No uv conflict variant selected. Set one of"),
    )

def _test_no_variant_selected_deferred(name):
    util.helper_target(
        pycross_no_variant_selected,
        name = name + "_subject",
        message = "No uv conflict variant selected. Set one of the _variants flags on your pycross repo: extra_a, extra_b",
    )
    analysis_test(
        name = name,
        target = name + "_subject",
        config_settings = {
            str(Label("//pycross/settings:unavailable_package_mode")): "fail_at_execution",
        },
        impl = _test_no_variant_selected_deferred_impl,
    )

# buildifier: disable=unused-variable
def _test_no_variant_selected_deferred_impl(env, target):
    env.expect.that_target(target).has_provider(PyInfo)
    env.expect.that_bool(PycrossUnsupportedWheelInfo in target).equals(False)

    whl = target[DefaultInfo].files.to_list()[0]
    action = env.expect.that_target(target).action_generating(whl.short_path)
    action.mnemonic().equals("PycrossNoVariantSelected")
    action.env().contains_exactly({
        "PYCROSS_ERROR": "No uv conflict variant selected. Set one of the _variants flags on your pycross repo: extra_a, extra_b",
    })

    runfile_names = [f.basename for f in target[DefaultInfo].default_runfiles.files.to_list()]
    env.expect.that_collection(runfile_names).contains(whl.basename)

def _test_no_variant_selected_long_name_deferred(name):
    long_target = name + "_" + "_".join(["extra_long_package_name_variant_%d" % i for i in range(10)])
    util.helper_target(
        pycross_no_variant_selected,
        name = long_target,
        message = "No uv conflict variant selected",
    )
    analysis_test(
        name = name,
        target = long_target,
        config_settings = {
            str(Label("//pycross/settings:unavailable_package_mode")): "fail_at_execution",
        },
        impl = _test_no_variant_selected_long_name_deferred_impl,
    )

# buildifier: disable=unused-variable
def _test_no_variant_selected_long_name_deferred_impl(env, target):
    whl = target[DefaultInfo].files.to_list()[0]
    env.expect.that_bool(len(whl.basename) < 64).equals(True)
    env.expect.that_str(whl.basename).contains("_no_variant_")
    env.expect.that_bool(whl.basename.endswith(".whl")).equals(True)

def _define_precompile_subject(name, **kwargs):
    util.helper_target(
        native.filegroup,
        name = name + "_wheel",
        srcs = ["test-1.0-py3-none-any.whl"],
    )
    util.helper_target(
        pycross_wheel_library,
        name = name + "_subject",
        wheel = name + "_wheel",
        package_name = "test",
        package_version = "1.0",
        **kwargs
    )

def _assert_precompile_disabled_impl(env, target):
    extracted_info = target[PycrossExtractedWheelInfo]
    action = env.expect.that_target(target).action_generating(extracted_info.site_packages.short_path)
    env.expect.that_bool("--compile-python" in action.actual.argv).equals(False)
    env.expect.that_bool("--compile-invalidation-mode" in action.actual.argv).equals(False)
    env.expect.that_bool("--compile-optimize" in action.actual.argv).equals(False)

def _assert_precompile_enabled_checked_opt0_impl(env, target):
    extracted_info = target[PycrossExtractedWheelInfo]
    action = env.expect.that_target(target).action_generating(extracted_info.site_packages.short_path)
    env.expect.that_bool("--compile-python" in action.actual.argv).equals(True)
    action.argv().contains_at_least([
        "--compile-invalidation-mode",
        "checked_hash",
        "--compile-optimize",
        "0",
    ])
    input_paths = [f.short_path for f in action.actual.inputs.to_list()]
    has_python_bin = any(["/bin/python" in p for p in input_paths])
    has_stdlib_os = any(["/lib/python3." in p and p.endswith("/os.py") for p in input_paths])
    env.expect.that_bool(has_python_bin).equals(True)
    env.expect.that_bool(has_stdlib_os).equals(True)
    excluded_interp_inputs = [
        p
        for p in input_paths
        if "/python_" in p and (
            "/site-packages/" in p or
            "/tcl" in p or
            "/tk" in p or
            "/Tix" in p or
            "/include/" in p or
            "/idlelib/" in p or
            "/lib2to3/" in p or
            "/distutils/" in p or
            "/turtledemo/" in p or
            "/tkinter/" in p
        )
    ]
    env.expect.that_collection(excluded_interp_inputs).contains_exactly([])

def _assert_precompile_enabled_unchecked_opt0_impl(env, target):
    extracted_info = target[PycrossExtractedWheelInfo]
    action = env.expect.that_target(target).action_generating(extracted_info.site_packages.short_path)
    env.expect.that_bool("--compile-python" in action.actual.argv).equals(True)
    action.argv().contains_at_least([
        "--compile-invalidation-mode",
        "unchecked_hash",
        "--compile-optimize",
        "0",
    ])

def _test_pycross_wheel_library_precompile_auto(name):
    _define_precompile_subject(name)
    analysis_test(
        name = name,
        target = name + "_subject",
        config_settings = {
            str(Label("@rules_python//python/config_settings:precompile")): "auto",
        },
        impl = _assert_precompile_disabled_impl,
    )

def _test_pycross_wheel_library_precompile_disabled(name):
    _define_precompile_subject(name)
    analysis_test(
        name = name,
        target = name + "_subject",
        config_settings = {
            str(Label("@rules_python//python/config_settings:precompile")): "disabled",
        },
        impl = _assert_precompile_disabled_impl,
    )

def _test_pycross_wheel_library_precompile_force_disabled(name):
    _define_precompile_subject(name)
    analysis_test(
        name = name,
        target = name + "_subject",
        config_settings = {
            str(Label("@rules_python//python/config_settings:precompile")): "force_disabled",
        },
        impl = _assert_precompile_disabled_impl,
    )

def _test_pycross_wheel_library_precompile_enabled_checked_hash(name):
    _define_precompile_subject(name)
    analysis_test(
        name = name,
        target = name + "_subject",
        config_settings = {
            str(Label("@rules_python//python/config_settings:precompile")): "enabled",
        },
        impl = _assert_precompile_enabled_checked_opt0_impl,
    )

def _test_pycross_wheel_library_precompile_force_enabled_opt(name):
    _define_precompile_subject(name)
    analysis_test(
        name = name,
        target = name + "_subject",
        config_settings = {
            str(Label("@rules_python//python/config_settings:precompile")): "force_enabled",
            "//command_line_option:compilation_mode": "opt",
        },
        impl = _assert_precompile_enabled_unchecked_opt0_impl,
    )

def _test_pycross_wheel_library_precompile_attr_enabled_flag_auto(name):
    _define_precompile_subject(name, precompile = "enabled")
    analysis_test(
        name = name,
        target = name + "_subject",
        config_settings = {
            str(Label("@rules_python//python/config_settings:precompile")): "auto",
        },
        impl = _assert_precompile_enabled_checked_opt0_impl,
    )

def _test_pycross_wheel_library_precompile_attr_enabled_flag_disabled(name):
    _define_precompile_subject(name, precompile = "enabled")
    analysis_test(
        name = name,
        target = name + "_subject",
        config_settings = {
            str(Label("@rules_python//python/config_settings:precompile")): "disabled",
        },
        impl = _assert_precompile_enabled_checked_opt0_impl,
    )

def _test_pycross_wheel_library_precompile_attr_enabled_flag_force_disabled(name):
    _define_precompile_subject(name, precompile = "enabled")
    analysis_test(
        name = name,
        target = name + "_subject",
        config_settings = {
            str(Label("@rules_python//python/config_settings:precompile")): "force_disabled",
        },
        impl = _assert_precompile_disabled_impl,
    )

def _test_pycross_wheel_library_precompile_attr_disabled_flag_enabled(name):
    _define_precompile_subject(name, precompile = "disabled")
    analysis_test(
        name = name,
        target = name + "_subject",
        config_settings = {
            str(Label("@rules_python//python/config_settings:precompile")): "enabled",
        },
        impl = _assert_precompile_disabled_impl,
    )

def _test_pycross_wheel_library_precompile_attr_disabled_flag_force_enabled(name):
    _define_precompile_subject(name, precompile = "disabled")
    analysis_test(
        name = name,
        target = name + "_subject",
        config_settings = {
            str(Label("@rules_python//python/config_settings:precompile")): "force_enabled",
        },
        impl = _assert_precompile_enabled_checked_opt0_impl,
    )

def _test_pycross_wheel_library_precompile_invalidation_mode_explicit(name):
    _define_precompile_subject(
        name,
        precompile = "enabled",
        precompile_invalidation_mode = "checked_hash",
    )
    analysis_test(
        name = name,
        target = name + "_subject",
        config_settings = {
            "//command_line_option:compilation_mode": "opt",
        },
        impl = _assert_precompile_enabled_checked_opt0_impl,
    )

def _test_pycross_wheel_library_precompile_invalidation_mode_unchecked_explicit(name):
    _define_precompile_subject(
        name,
        precompile = "enabled",
        precompile_invalidation_mode = "unchecked_hash",
    )
    analysis_test(
        name = name,
        target = name + "_subject",
        config_settings = {
            "//command_line_option:compilation_mode": "fastbuild",
        },
        impl = _assert_precompile_enabled_unchecked_opt0_impl,
    )

def _test_pycross_wheel_library_precompile_optimize_level(name):
    _define_precompile_subject(
        name,
        precompile = "enabled",
        precompile_optimize_level = 2,
    )
    analysis_test(
        name = name,
        target = name + "_subject",
        impl = _test_pycross_wheel_library_precompile_optimize_level_impl,
    )

def _test_pycross_wheel_library_precompile_optimize_level_impl(env, target):
    extracted_info = target[PycrossExtractedWheelInfo]
    action = env.expect.that_target(target).action_generating(extracted_info.site_packages.short_path)
    action.argv().contains_at_least(["--compile-optimize", "2"])

def _test_pycross_wheel_library_precompile_missing_toolchain_skipped(name):
    _define_precompile_subject(name, precompile = "enabled")
    analysis_test(
        name = name,
        target = name + "_subject",
        config_settings = {
            str(Label("@rules_python//python/config_settings:precompile")): "enabled",
            str(Label("@rules_python//python/config_settings:python_version")): "3.10",
        },
        impl = _assert_precompile_disabled_impl,
    )

def _test_pycross_wheel_library_precompile_invalidation_mode_flag(name):
    _define_precompile_subject(name, precompile = "enabled")
    analysis_test(
        name = name,
        target = name + "_subject",
        config_settings = {
            "//command_line_option:compilation_mode": "fastbuild",
            str(Label("//pycross/settings:precompile_invalidation_mode")): "unchecked_hash",
        },
        impl = _assert_precompile_enabled_unchecked_opt0_impl,
    )

def _test_pycross_wheel_library_precompile_invalidation_mode_attr_overrides_flag(name):
    _define_precompile_subject(
        name,
        precompile = "enabled",
        precompile_invalidation_mode = "checked_hash",
    )
    analysis_test(
        name = name,
        target = name + "_subject",
        config_settings = {
            "//command_line_option:compilation_mode": "fastbuild",
            str(Label("//pycross/settings:precompile_invalidation_mode")): "unchecked_hash",
        },
        impl = _assert_precompile_enabled_checked_opt0_impl,
    )

def _test_pycross_wheel_zipimport_library_file_uses_symlink(name):
    util.helper_target(
        native.filegroup,
        name = name + "_wheel",
        srcs = ["test-1.0-py3-none-any.whl"],
    )
    util.helper_target(
        pycross_wheel_zipimport_library,
        name = name + "_subject",
        wheel = name + "_wheel",
    )
    analysis_test(
        name = name,
        target = name + "_subject",
        impl = _test_pycross_wheel_zipimport_library_file_uses_symlink_impl,
    )

def _test_pycross_wheel_zipimport_library_file_uses_symlink_impl(env, target):
    mnemonics = [a.mnemonic for a in target.actions]
    env.expect.that_collection(mnemonics).not_contains("PycrossLinkWheel")
    env.expect.that_collection(mnemonics).contains("Symlink")

def _test_pycross_wheel_zipimport_library_dir_uses_wheel_file_op(name):
    util.helper_target(
        native.filegroup,
        name = name + "_wheel_src",
        srcs = ["test-1.0-py3-none-any.whl"],
    )
    util.helper_target(
        pycross_wheel_dir,
        name = name + "_wheel_dir",
        src = name + "_wheel_src",
        whldir_name = "test-1.0.whldir",
    )
    util.helper_target(
        pycross_wheel_zipimport_library,
        name = name + "_subject",
        wheel = name + "_wheel_dir",
    )
    analysis_test(
        name = name,
        target = name + "_subject",
        impl = _test_pycross_wheel_zipimport_library_dir_uses_wheel_file_op_impl,
    )

def _test_pycross_wheel_zipimport_library_dir_uses_wheel_file_op_impl(env, target):
    action = env.expect.that_target(target).action_named("PycrossLinkWheel")
    action.argv().contains("unwrap-wheel")
    action.argv().contains_predicate(matching.str_endswith("test-1.0.whldir"))

def _test_pycross_wheel_library_precompile_single_file_pyc_symlinks(name):
    _define_precompile_subject(
        name,
        precompile = "enabled",
        precompile_optimize_level = 1,
        site_paths = ["six.py", "google/cloud/foo.py", "pkg"],
    )
    analysis_test(
        name = name,
        target = name + "_subject",
        config_settings = {
            str(Label("@rules_python//python/config_settings:venvs_site_packages")): "yes",
        },
        impl = _test_pycross_wheel_library_precompile_single_file_pyc_symlinks_impl,
    )

def _test_pycross_wheel_library_precompile_single_file_pyc_symlinks_impl(env, target):
    venv_paths = [e.venv_path for e in target[PyInfo].venv_symlinks.to_list()]
    env.expect.that_collection(venv_paths).contains_at_least([
        "six.py",
        "google/cloud/foo.py",
        "pkg",
    ])
    env.expect.that_collection(venv_paths).contains_predicate(
        matching.str_matches("__pycache__/six.cpython-*.opt-1.pyc"),
    )
    env.expect.that_collection(venv_paths).contains_predicate(
        matching.str_matches("google/cloud/__pycache__/foo.cpython-*.opt-1.pyc"),
    )
    env.expect.that_collection(venv_paths).not_contains_predicate(
        matching.str_matches("*pkg*.pyc"),
    )

def _test_pycross_wheel_library_bin_only_venv_symlinks(name):
    util.helper_target(
        native.filegroup,
        name = name + "_wheel",
        srcs = ["test-1.0-py3-none-any.whl"],
    )
    util.helper_target(
        pycross_wheel_library,
        name = name + "_subject",
        wheel = name + "_wheel",
        package_name = "mytool",
        package_version = "1.0",
        bin_paths = ["mytool"],
    )
    analysis_test(
        name = name,
        target = name + "_subject",
        config_settings = {
            str(Label("@rules_python//python/config_settings:venvs_site_packages")): "yes",
        },
        impl = _test_pycross_wheel_library_bin_only_venv_symlinks_impl,
    )

def _test_pycross_wheel_library_bin_only_venv_symlinks_impl(env, target):
    venv_paths = [e.venv_path for e in target[PyInfo].venv_symlinks.to_list()]
    env.expect.that_collection(venv_paths).contains("mytool")
    env.expect.that_collection(venv_paths).not_contains("mytool-1.0.dist-info")

    # Empty site_paths still keeps site-packages on sys.path for build-time generated modules.
    env.expect.that_collection(target[PyInfo].imports.to_list()).contains_predicate(
        matching.str_endswith("/site-packages"),
    )

def _test_pycross_wheel_library_sdist_advisory_site_paths(name):
    util.helper_target(
        native.filegroup,
        name = name + "_wheel_file",
        srcs = ["test-1.0-py3-none-any.whl"],
    )
    util.helper_target(
        pycross_wheel_metadata,
        name = name + "_wheel",
        wheel = name + "_wheel_file",
        site_paths = ["noxfile.py"],
        site_paths_exact = False,
        bin_paths = ["mytool"],
    )
    util.helper_target(
        pycross_wheel_library,
        name = name + "_subject",
        wheel = name + "_wheel",
        package_name = "my_sdist",
        package_version = "1.0",
    )
    analysis_test(
        name = name,
        target = name + "_subject",
        config_settings = {
            str(Label("@rules_python//python/config_settings:venvs_site_packages")): "yes",
        },
        impl = _test_pycross_wheel_library_sdist_advisory_site_paths_impl,
    )

def _test_pycross_wheel_library_sdist_advisory_site_paths_impl(env, target):
    # Advisory sdist site_paths must NOT become venv LIB symlinks or drop [imp].
    venv_paths = [e.venv_path for e in target[PyInfo].venv_symlinks.to_list()]
    env.expect.that_collection(venv_paths).contains("mytool")
    env.expect.that_collection(venv_paths).not_contains("noxfile.py")
    env.expect.that_collection(venv_paths).not_contains("my_sdist-1.0.dist-info")
    env.expect.that_collection(target[PyInfo].imports.to_list()).contains_predicate(
        matching.str_endswith("/site-packages"),
    )

    # Full guessed site_paths remain on PycrossPackageInfo for modules_mapping.
    env.expect.that_collection(target[PycrossPackageInfo].site_paths).contains_exactly(["noxfile.py"])
    env.expect.that_bool(target[PycrossPackageInfo].site_paths_exact).equals(False)

    # Advisory guesses are not verified by --expected-site-path.
    install_action = env.expect.that_target(target).action_named("PycrossWheelInstall")
    install_action.argv().not_contains("--expected-site-path")

    # The install action records the installed paths instead, for modules_mapping.
    install_action.argv().contains("--site-paths-output")
    env.expect.that_file(target[PycrossPackageInfo].installed_site_paths).basename().equals(
        target.label.name + ".site_paths.json",
    )

def _test_pycross_wheel_library_sdist_annotated_site_paths(name):
    util.helper_target(
        native.filegroup,
        name = name + "_wheel_file",
        srcs = ["test-1.0-py3-none-any.whl"],
    )
    util.helper_target(
        pycross_wheel_metadata,
        name = name + "_wheel",
        wheel = name + "_wheel_file",
        site_paths = ["noxfile.py"],
        site_paths_exact = False,
    )
    util.helper_target(
        pycross_wheel_library,
        name = name + "_subject",
        wheel = name + "_wheel",
        package_name = "my_sdist",
        package_version = "1.0",
        site_paths = ["real_pkg"],
    )
    analysis_test(
        name = name,
        target = name + "_subject",
        config_settings = {
            str(Label("@rules_python//python/config_settings:venvs_site_packages")): "yes",
        },
        impl = _test_pycross_wheel_library_sdist_annotated_site_paths_impl,
    )

def _test_pycross_wheel_library_sdist_annotated_site_paths_impl(env, target):
    venv_paths = [e.venv_path for e in target[PyInfo].venv_symlinks.to_list()]
    env.expect.that_collection(venv_paths).contains_exactly(["real_pkg", "my_sdist-1.0.dist-info"])
    env.expect.that_collection(target[PyInfo].imports.to_list()).contains_exactly([])
    env.expect.that_bool(target[PycrossPackageInfo].site_paths_exact).equals(True)

    install_action = env.expect.that_target(target).action_named("PycrossWheelInstall")
    install_action.argv().contains_at_least(["--expected-site-path", "real_pkg"])

    # Annotated site_paths are exact, so the install action has nothing to record.
    install_action.argv().not_contains("--site-paths-output")
    env.expect.that_bool(target[PycrossPackageInfo].installed_site_paths == None).equals(True)

def _test_pycross_wheel_library_venvs_disabled_skips_expected_site_paths(name):
    util.helper_target(
        native.filegroup,
        name = name + "_wheel_file",
        srcs = ["test-1.0-py3-none-any.whl"],
    )
    util.helper_target(
        pycross_wheel_metadata,
        name = name + "_wheel",
        wheel = name + "_wheel_file",
        site_paths = ["real_pkg"],
    )
    util.helper_target(
        pycross_wheel_library,
        name = name + "_subject",
        wheel = name + "_wheel",
        package_name = "my_pkg",
        package_version = "1.0",
    )
    analysis_test(
        name = name,
        target = name + "_subject",
        config_settings = {
            str(Label("@rules_python//python/config_settings:venvs_site_packages")): "no",
        },
        impl = _test_pycross_wheel_library_venvs_disabled_skips_expected_site_paths_impl,
    )

def _test_pycross_wheel_library_venvs_disabled_skips_expected_site_paths_impl(env, target):
    install_action = env.expect.that_target(target).action_named("PycrossWheelInstall")
    install_action.argv().not_contains("--expected-site-path")

def _modules_mapping_packages(name):
    util.helper_target(
        native.filegroup,
        name = name + "_wheel_file",
        srcs = ["test-1.0-py3-none-any.whl"],
    )
    util.helper_target(
        pycross_wheel_metadata,
        name = name + "_exact_wheel",
        wheel = name + "_wheel_file",
        site_paths = ["exact_pkg"],
    )
    util.helper_target(
        pycross_wheel_library,
        name = name + "_exact",
        wheel = name + "_exact_wheel",
        package_name = "exact-pkg",
        package_version = "1.0",
    )
    util.helper_target(
        pycross_wheel_metadata,
        name = name + "_sdist_wheel",
        wheel = name + "_wheel_file",
        site_paths = ["noxfile.py"],
        site_paths_exact = False,
    )
    util.helper_target(
        pycross_wheel_library,
        name = name + "_sdist",
        wheel = name + "_sdist_wheel",
        package_name = "My.Sdist",
        package_version = "1.0",
    )

def _test_pycross_modules_mapping_exact_site_paths(name):
    _modules_mapping_packages(name)
    util.helper_target(
        pycross_modules_mapping,
        name = name + "_subject",
        deps = [name + "_exact"],
    )
    analysis_test(
        name = name,
        target = name + "_subject",
        impl = _test_pycross_modules_mapping_exact_site_paths_impl,
    )

def _test_pycross_modules_mapping_exact_site_paths_impl(env, target):
    # Exact site_paths are known during analysis: the mapping is written without building a wheel.
    env.expect.that_collection([a.mnemonic for a in target.actions]).contains_exactly(["FileWrite"])
    env.expect.that_str(target.actions[0].content).equals('{"exact_pkg":"exact_pkg"}')

def _test_pycross_modules_mapping_installed_site_paths(name):
    _modules_mapping_packages(name)
    util.helper_target(
        pycross_modules_mapping,
        name = name + "_subject",
        deps = [name + "_exact", name + "_sdist"],
    )
    analysis_test(
        name = name,
        target = name + "_subject",
        impl = _test_pycross_modules_mapping_installed_site_paths_impl,
    )

def _test_pycross_modules_mapping_installed_site_paths_impl(env, target):
    # The guessed site_paths of the sdist build ("noxfile.py") are not used.
    exact_modules = [a for a in target.actions if a.mnemonic == "FileWrite"]
    env.expect.that_collection([a.content for a in exact_modules]).contains_exactly(['{"exact_pkg":"exact_pkg"}'])

    # Its modules come from the paths that its install action records.
    action = env.expect.that_target(target).action_named("PycrossModulesMapping")
    action.argv().contains_at_least(["--installed-site-paths", "my_sdist"])
    action.inputs().contains_predicate(matching.file_basename_equals(
        target.label.name.removesuffix("_subject") + "_sdist.site_paths.json",
    ))

def _test_format_proxy_label_strips_actual_prefix(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(
        name = name,
        target = name + "_subject",
        impl = _test_format_proxy_label_strips_actual_prefix_impl,
    )

# buildifier: disable=unused-variable
def _test_format_proxy_label_strips_actual_prefix_impl(env, target):
    stripped = format_proxy_label_for_testing(Label("//__actual/wrapper:pkg"))
    env.expect.that_str(stripped).equals(str(Label("//wrapper:pkg")))
    env.expect.that_bool("__actual/" in stripped).equals(False)

    # Non-leading __actual segments and regular packages stay untouched.
    plain = format_proxy_label_for_testing(Label("//wrapper:pkg"))
    env.expect.that_str(plain).equals(str(Label("//wrapper:pkg")))
    nested = format_proxy_label_for_testing(Label("//foo/__actual/bar:pkg"))
    env.expect.that_str(nested).equals(str(Label("//foo/__actual/bar:pkg")))

def _test_is_excluded_path(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(
        name = name,
        target = name + "_subject",
        impl = _test_is_excluded_path_impl,
    )

# buildifier: disable=unused-variable
def _test_is_excluded_path_impl(env, target):
    excluded_cases = [
        ("soundfile.py", ["soundfile.py"], True),
        ("soundfile.py", ["other.py"], False),
        ("tests", ["tests/**"], True),
        ("tests/sub", ["tests/**"], True),
        ("tests", ["tests/*"], True),
        ("tests", ["tests/"], False),
        ("a[0]", ["a[0]/**"], False),
        ("pkg", ["*.pyc"], False),
        ("pkg", ["pkg/*.pyc"], False),
        ("pkg", ["pkg/sub/**"], False),
        ("google/cloud", ["google/**"], True),
        ("foo/x/bar.py", ["foo/**/bar.py"], True),
        ("foo/bar.py", ["foo/**/bar.py"], False),
        ("abc", ["*b*"], True),
    ]
    for p, globs, expected in excluded_cases:
        env.expect.that_bool(is_excluded_path_for_testing(p, globs)).equals(expected)

def _test_pycross_wheel_library_install_exclude_globs_partial(name):
    _define_precompile_subject(
        name,
        precompile = "enabled",
        site_paths = ["soundfile.py", "other.py", "tests"],
        install_exclude_globs = ["soundfile.py", "tests/**"],
    )
    analysis_test(
        name = name,
        target = name + "_subject",
        config_settings = {
            str(Label("@rules_python//python/config_settings:venvs_site_packages")): "yes",
        },
        impl = _test_pycross_wheel_library_install_exclude_globs_partial_impl,
    )

def _test_pycross_wheel_library_install_exclude_globs_partial_impl(env, target):
    venv_paths = [e.venv_path for e in target[PyInfo].venv_symlinks.to_list()]
    env.expect.that_collection(venv_paths).contains_at_least(["other.py", "test-1.0.dist-info"])
    env.expect.that_collection(venv_paths).not_contains("soundfile.py")
    env.expect.that_collection(venv_paths).not_contains("tests")
    env.expect.that_collection(venv_paths).not_contains_predicate(
        matching.str_matches("*soundfile*.pyc"),
    )
    env.expect.that_collection(venv_paths).contains_predicate(
        matching.str_matches("__pycache__/other.cpython-*.pyc"),
    )
    env.expect.that_collection(target[PyInfo].imports.to_list()).contains_exactly([])
    env.expect.that_collection(target[PycrossPackageInfo].site_paths).contains_exactly(["other.py"])

    install_action = env.expect.that_target(target).action_named("PycrossWheelInstall")
    argv = install_action.actual.argv
    expected_site_paths = [argv[i + 1] for i in range(len(argv) - 1) if argv[i] == "--expected-site-path"]
    env.expect.that_collection(expected_site_paths).contains_exactly(["other.py"])

def _test_pycross_wheel_library_install_exclude_globs_all_site_paths(name):
    util.helper_target(
        native.filegroup,
        name = name + "_wheel_file",
        srcs = ["test-1.0-py3-none-any.whl"],
    )
    util.helper_target(
        pycross_wheel_metadata,
        name = name + "_wheel",
        wheel = name + "_wheel_file",
        site_paths = ["soundfile.py"],
    )
    util.helper_target(
        pycross_wheel_library,
        name = name + "_subject",
        wheel = name + "_wheel",
        package_name = "PySoundFile",
        package_version = "0.9.0.post1",
        install_exclude_globs = ["soundfile.py"],
    )
    analysis_test(
        name = name,
        target = name + "_subject",
        config_settings = {
            str(Label("@rules_python//python/config_settings:venvs_site_packages")): "yes",
        },
        impl = _test_pycross_wheel_library_install_exclude_globs_all_site_paths_impl,
    )

def _test_pycross_wheel_library_install_exclude_globs_all_site_paths_impl(env, target):
    # All site_paths excluded: no dangling soundfile.py or duplicate dist-info venv symlinks.
    env.expect.that_collection(target[PyInfo].venv_symlinks.to_list()).contains_exactly([])
    env.expect.that_collection(target[PyInfo].imports.to_list()).contains_predicate(
        matching.str_endswith("/site-packages"),
    )
    env.expect.that_collection(target[PycrossPackageInfo].site_paths).contains_exactly([])

    install_action = env.expect.that_target(target).action_named("PycrossWheelInstall")
    install_action.argv().not_contains("--expected-site-path")

def _test_pycross_wheel_library_install_exclude_globs_data_schemes(name):
    util.helper_target(
        native.filegroup,
        name = name + "_wheel",
        srcs = ["test-1.0-py3-none-any.whl"],
    )
    util.helper_target(
        pycross_wheel_library,
        name = name + "_subject",
        wheel = name + "_wheel",
        package_name = "My-Pkg",
        package_version = "1.0",
        site_paths = ["my_pkg"],
        bin_paths = ["console_cli"],
        data_paths = ["keep_data", "drop_data"],
        include_paths = ["keep.h", "drop.h"],
        install_exclude_globs = [
            "*.data/scripts/*",  # must NOT drop entry_points console scripts from bin_paths
            "*.data/data/drop_data/**",
            "My_Pkg-1.0.data/headers/drop.h",
        ],
    )
    analysis_test(
        name = name,
        target = name + "_subject",
        config_settings = {
            str(Label("@rules_python//python/config_settings:venvs_site_packages")): "yes",
        },
        impl = _test_pycross_wheel_library_install_exclude_globs_data_schemes_impl,
    )

def _test_pycross_wheel_library_install_exclude_globs_data_schemes_impl(env, target):
    venv_paths = [e.venv_path for e in target[PyInfo].venv_symlinks.to_list()]
    expected_venv = ["my_pkg", "my_pkg-1.0.dist-info"]
    if hasattr(VenvSymlinkKind, "BIN"):
        expected_venv.append("console_cli")
    if hasattr(VenvSymlinkKind, "DATA"):
        expected_venv.append("keep_data")
        if hasattr(VenvSymlinkKind, "INCLUDE"):
            expected_venv.append("keep.h")
    env.expect.that_collection(venv_paths).contains_exactly(expected_venv)
    env.expect.that_collection(target[PycrossPackageInfo].bin_paths).contains_exactly(["console_cli"])
    env.expect.that_collection(target[PycrossPackageInfo].data_paths).contains_exactly(["keep_data"])
    env.expect.that_collection(target[PycrossPackageInfo].include_paths).contains_exactly(["keep.h"])

def _test_pycross_library_proxy_package_no_match_deferred(name):
    util.helper_target(
        pycross_library_proxy,
        name = name + "_proxy",
        actual = "//pycross/private:no_match_error",
        package = "rerun-sdk@0.33.0",
    )
    analysis_test(
        name = name,
        target = name + "_proxy",
        config_settings = {
            str(Label("//pycross/settings:unavailable_package_mode")): "fail_at_execution",
        },
        impl = _test_pycross_library_proxy_package_no_match_deferred_impl,
    )

def _test_pycross_library_proxy_no_match_dist_info(name):
    util.helper_target(
        pycross_library_proxy,
        name = name + "_proxy",
        actual = "//pycross/private:no_match_error",
        package = "rerun-sdk@0.33.0",
    )
    util.helper_target(
        pycross_dist_info,
        name = name + "_dist_info",
        pkg = ":" + name + "_proxy",
    )
    analysis_test(
        name = name,
        target = name + "_dist_info",
        config_settings = {
            str(Label("//pycross/settings:unavailable_package_mode")): "fail_at_execution",
        },
        impl = _test_pycross_library_proxy_no_match_dist_info_impl,
    )

def _test_pycross_library_proxy_no_match_cc_import(name):
    util.helper_target(
        pycross_library_proxy,
        name = name + "_proxy",
        actual = "//pycross/private:no_match_error",
        package = "rerun-sdk@0.33.0",
    )
    util.helper_target(
        pycross_wheel_cc_import,
        name = name + "_cc_import",
        wheel_library = ":" + name + "_proxy",
        includes = ["include"],
    )
    analysis_test(
        name = name,
        target = name + "_cc_import",
        config_settings = {
            str(Label("//pycross/settings:unavailable_package_mode")): "fail_at_execution",
        },
        impl = _test_pycross_library_proxy_no_match_cc_import_impl,
    )

def _test_pycross_library_proxy_package_no_match_deferred_impl(env, target):
    env.expect.that_target(target).has_provider(PycrossUnsupportedWheelInfo)
    env.expect.that_target(target).has_provider(PycrossExtractedWheelInfo)
    env.expect.that_str(target[PycrossUnsupportedWheelInfo].package).equals("rerun-sdk@0.33.0")
    out_files = target[DefaultInfo].files.to_list()
    env.expect.that_int(len(out_files)).equals(1)
    env.expect.that_bool(out_files[0].is_directory).equals(False)
    env.expect.that_bool(target[PycrossExtractedWheelInfo].site_packages.is_directory).equals(True)
    action = env.expect.that_target(target).action_generating(out_files[0].short_path)
    action.mnemonic().equals("PycrossUnsupportedWheel")
    action.env().contains_exactly({
        "PYCROSS_ERROR": "No compatible wheel is available for rerun-sdk@0.33.0 in the selected target environment.",
    })

def _test_pycross_library_proxy_no_match_dist_info_impl(env, target):
    files = target[DefaultInfo].files.to_list()
    env.expect.that_int(len(files)).equals(1)
    env.expect.that_bool(files[0].is_directory).equals(False)

def _test_pycross_library_proxy_no_match_cc_import_impl(env, target):
    env.expect.that_bool(target != None).equals(True)

_FLAG_A = str(Label("//pycross/settings:precompile_invalidation_mode"))

def _reset_invalidation_impl(_settings, _attr):
    return {_FLAG_A: "checked_hash"}

_reset_invalidation = transition(
    implementation = _reset_invalidation_impl,
    inputs = [],
    outputs = [_FLAG_A],
)

_test_rule_cfg_proxy = make_library_proxy_rule(rule_cfg = _reset_invalidation, include_platform_attr = False)
_test_actual_cfg_proxy = make_library_proxy_rule(cfg = _reset_invalidation, include_platform_attr = False)

def _record_mode_impl(ctx):
    mode = ctx.attr._mode[BuildSettingInfo].value
    return [
        DefaultInfo(),
        PyInfo(transitive_sources = depset(), imports = depset([ctx.label.name + ":" + mode])),
    ]

_record_mode = rule(
    implementation = _record_mode_impl,
    attrs = {
        "_mode": attr.label(default = Label("//pycross/settings:precompile_invalidation_mode")),
    },
    provides = [DefaultInfo, PyInfo],
)

def _test_make_library_proxy_rule_full_reset(name):
    util.helper_target(_record_mode, name = name + "_actual")
    util.helper_target(_record_mode, name = name + "_dep")
    util.helper_target(
        _test_rule_cfg_proxy,
        name = name + "_full_reset",
        actual = ":" + name + "_actual",
        deps = [":" + name + "_dep"],
    )
    analysis_test(
        name = name,
        target = name + "_full_reset",
        config_settings = {_FLAG_A: "unchecked_hash"},
        impl = _test_make_library_proxy_rule_full_reset_impl,
    )

def _test_make_library_proxy_rule_actual_reset(name):
    util.helper_target(_record_mode, name = name + "_actual")
    util.helper_target(_record_mode, name = name + "_dep")
    util.helper_target(
        _test_actual_cfg_proxy,
        name = name + "_actual_reset",
        actual = ":" + name + "_actual",
        deps = [":" + name + "_dep"],
    )
    analysis_test(
        name = name,
        target = name + "_actual_reset",
        config_settings = {_FLAG_A: "unchecked_hash"},
        impl = _test_make_library_proxy_rule_actual_reset_impl,
    )

def _test_make_library_proxy_rule_full_reset_impl(env, target):
    prefix = target.label.name.removesuffix("_full_reset")
    imports = target[PyInfo].imports.to_list()
    env.expect.that_collection(imports).contains_exactly([
        prefix + "_actual:checked_hash",
        prefix + "_dep:checked_hash",
    ])

def _test_make_library_proxy_rule_actual_reset_impl(env, target):
    prefix = target.label.name.removesuffix("_actual_reset")
    imports = target[PyInfo].imports.to_list()
    env.expect.that_collection(imports).contains_exactly([
        prefix + "_actual:checked_hash",
        prefix + "_dep:unchecked_hash",
    ])

def _test_pycross_patch_wheel_basic(name):
    util.helper_target(
        native.filegroup,
        name = name + "_wheel_src",
        srcs = ["test-1.0-py3-none-any.whl"],
    )
    util.helper_target(
        pycross_wheel_metadata,
        name = name + "_wheel_meta",
        wheel = name + "_wheel_src",
        site_paths = ["orig_pkg"],
        bin_paths = ["orig-cli"],
    )
    util.helper_target(
        native.filegroup,
        name = name + "_p1",
        srcs = ["BUILD.bazel"],
    )
    util.helper_target(
        pycross_patch_wheel,
        name = name + "_subject",
        wheel = name + "_wheel_meta",
        whldir_name = "_patched_test-1.0.whldir",
        match_patterns = ["*manylinux*", "*musllinux*"],
        patches = [name + "_p1"],
        patch_indices = [0, 0],
        site_paths = ["overridden_pkg"],
    )
    analysis_test(
        name = name,
        target = name + "_subject",
        impl = _test_pycross_patch_wheel_basic_impl,
    )

def _test_pycross_patch_wheel_basic_impl(env, target):
    out_dir = target[DefaultInfo].files.to_list()[0]
    env.expect.that_bool(out_dir.is_directory).equals(True)
    env.expect.that_str(out_dir.basename).equals("_patched_test-1.0.whldir")
    action = env.expect.that_target(target).action_generating(out_dir.short_path)
    action.mnemonic().equals("PycrossPatchWheel")
    action.argv().contains_at_least(["--match-patch", "*manylinux*"])
    action.argv().contains_at_least(["--match-patch", "*musllinux*"])
    env.expect.that_target(target).has_provider(PycrossPackageInfo)
    env.expect.that_collection(target[PycrossPackageInfo].site_paths).contains_exactly(["overridden_pkg"])
    env.expect.that_bool(target[PycrossPackageInfo].site_paths_exact).equals(True)
    env.expect.that_collection(target[PycrossPackageInfo].bin_paths).contains_exactly(["orig-cli"])

def _test_pycross_patch_wheel_unsupported_passthrough(name):
    util.helper_target(
        native.filegroup,
        name = name + "_p1",
        srcs = ["BUILD.bazel"],
    )
    util.helper_target(
        pycross_patch_wheel,
        name = name + "_subject",
        wheel = "//pycross/private:no_match_error",
        whldir_name = "_patched_unsupported.whldir",
        match_patterns = ["*"],
        patches = [name + "_p1"],
    )
    analysis_test(
        name = name,
        target = name + "_subject",
        config_settings = {
            str(Label("//pycross/settings:unavailable_package_mode")): "fail_at_execution",
        },
        impl = _test_pycross_patch_wheel_unsupported_passthrough_impl,
    )

def _test_pycross_patch_wheel_unsupported_passthrough_impl(env, target):
    env.expect.that_target(target).has_provider(PycrossUnsupportedWheelInfo)
    env.expect.that_int(len([a for a in target.actions if a.mnemonic == "PycrossPatchWheel"])).equals(0)

def _test_pycross_wheel_library_match_install_exclude_globs(name):
    util.helper_target(
        native.filegroup,
        name = name + "_wheel",
        srcs = ["test-1.0-py3-none-any.whl"],
    )
    util.helper_target(
        pycross_wheel_library,
        name = name + "_subject",
        wheel = name + "_wheel",
        package_name = "test",
        package_version = "1.0",
        match_install_exclude_globs = {
            "*manylinux*": ["*.so.debug"],
            "*win*": ["*.pdb"],
        },
    )
    analysis_test(
        name = name,
        target = name + "_subject",
        impl = _test_pycross_wheel_library_match_install_exclude_globs_impl,
    )

def _test_pycross_wheel_library_match_install_exclude_globs_impl(env, target):
    out = target[PycrossExtractedWheelInfo].site_packages
    action = env.expect.that_target(target).action_generating(out.short_path)
    action.argv().contains_at_least(["--match-install-exclude-glob", "*manylinux*", "*.so.debug"])
    action.argv().contains_at_least(["--match-install-exclude-glob", "*win*", "*.pdb"])

def _test_pycross_wheel_library_out_dir(name):
    util.helper_target(
        pycross_wheel_library,
        name = name + "_subject",
        out_dir = "custom_out_dir_i",
        wheel = "test-1.0-py3-none-any.whl",
        package_name = "test",
        package_version = "1.0",
    )
    util.helper_target(
        pycross_wheel_library,
        name = name + "_invalid",
        out_dir = "bad/dir",
        wheel = "test-1.0-py3-none-any.whl",
    )
    analysis_test(
        name = name + "_ok",
        target = ":" + name + "_subject",
        impl = _test_pycross_wheel_library_out_dir_impl,
    )
    analysis_test(
        name = name + "_invalid_fails",
        target = ":" + name + "_invalid",
        expect_failure = True,
        impl = lambda env, target: env.expect.that_target(target).failures().contains_predicate(
            matching.contains("out_dir must be a single path segment"),
        ),
    )
    native.test_suite(
        name = name,
        tests = [":" + name + "_ok", ":" + name + "_invalid_fails"],
    )

def _test_pycross_wheel_library_out_dir_impl(env, target):
    out = target[PycrossExtractedWheelInfo].site_packages
    env.expect.that_str(out.basename).equals("custom_out_dir_i")
    imports = target[PyInfo].imports.to_list()
    env.expect.that_bool(any([imp.endswith("/custom_out_dir_i/site-packages") for imp in imports])).equals(True)
    dist_info = target[OutputGroupInfo].dist_info.to_list()
    env.expect.that_str(dist_info[0].short_path).contains("custom_out_dir_i.dist_info/entry_points.txt")

def pycross_wheel_library_test_suite(name):
    test_suite(
        name = name,
        tests = [
            _test_pycross_patch_wheel_basic,
            _test_pycross_patch_wheel_unsupported_passthrough,
            _test_pycross_wheel_library_match_install_exclude_globs,
            _test_pycross_wheel_library_out_dir,
            _test_pycross_wheel_library_basic,
            _test_pycross_wheel_library_no_package_name,
            _test_pycross_wheel_library_no_match_deferred,
            _test_pycross_wheel_dir_basic,
            _test_pycross_wheel_dir_no_match_deferred,
            _test_no_match_error_incompatible_by_default,
            _test_no_match_error_compatible_when_deferred,
            _test_pycross_library_proxy_no_match_deferred,
            _test_pycross_library_proxy_package_no_match_deferred,
            _test_pycross_library_proxy_no_match_dist_info,
            _test_pycross_library_proxy_no_match_cc_import,
            _test_make_library_proxy_rule_full_reset,
            _test_make_library_proxy_rule_actual_reset,
            _test_pycross_file_proxy_preserves_wheel_dir_unsupported,
            _test_pycross_library_proxy_preserves_wheel_library_unsupported,
            _test_pycross_thin_library_proxy_forwards_providers,
            _test_pycross_thin_library_proxy_no_match_deferred,
            _test_format_proxy_label_strips_actual_prefix,
            _test_is_excluded_path,
            _test_pycross_wheel_library_install_exclude_globs_partial,
            _test_pycross_wheel_library_install_exclude_globs_all_site_paths,
            _test_pycross_wheel_library_install_exclude_globs_data_schemes,
            _test_no_variant_selected_fails_by_default,
            _test_no_variant_selected_deferred,
            _test_no_variant_selected_long_name_deferred,
            _test_pycross_wheel_library_precompile_auto,
            _test_pycross_wheel_library_precompile_disabled,
            _test_pycross_wheel_library_precompile_force_disabled,
            _test_pycross_wheel_library_precompile_enabled_checked_hash,
            _test_pycross_wheel_library_precompile_force_enabled_opt,
            _test_pycross_wheel_library_precompile_attr_enabled_flag_auto,
            _test_pycross_wheel_library_precompile_attr_enabled_flag_disabled,
            _test_pycross_wheel_library_precompile_attr_enabled_flag_force_disabled,
            _test_pycross_wheel_library_precompile_attr_disabled_flag_enabled,
            _test_pycross_wheel_library_precompile_attr_disabled_flag_force_enabled,
            _test_pycross_wheel_library_precompile_invalidation_mode_explicit,
            _test_pycross_wheel_library_precompile_invalidation_mode_unchecked_explicit,
            _test_pycross_wheel_library_precompile_optimize_level,
            _test_pycross_wheel_library_precompile_missing_toolchain_skipped,
            _test_pycross_wheel_library_precompile_invalidation_mode_flag,
            _test_pycross_wheel_library_precompile_invalidation_mode_attr_overrides_flag,
            _test_pycross_wheel_zipimport_library_file_uses_symlink,
            _test_pycross_wheel_zipimport_library_dir_uses_wheel_file_op,
            _test_pycross_wheel_library_precompile_single_file_pyc_symlinks,
            _test_pycross_wheel_library_bin_only_venv_symlinks,
            _test_pycross_wheel_library_sdist_advisory_site_paths,
            _test_pycross_wheel_library_sdist_annotated_site_paths,
            _test_pycross_wheel_library_venvs_disabled_skips_expected_site_paths,
            _test_pycross_modules_mapping_exact_site_paths,
            _test_pycross_modules_mapping_installed_site_paths,
        ],
    )
