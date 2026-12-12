"""Tests for package(build_mode = ...) merging and sdist-build gating."""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:truth.bzl", "matching")
load("@rules_testing//lib:util.bzl", "util")

# buildifier: disable=bzl-visibility
load(
    "//pycross/private:format_extension.bzl",
    "collect_package_and_wheel_tags_for_testing",
    "package_tag_to_dict_for_testing",
    "validate_wildcard_wheel_rules_for_testing",
)

# buildifier: disable=bzl-visibility
load("//pycross/private:lock_repo_creation.bzl", "sdist_builds_disallowed_for_testing")

# buildifier: disable=bzl-visibility
load("//pycross/private:lock_resolver.bzl", "resolve")

def _pkg_tag(**kwargs):
    """A raw package() tag struct with every field at its Bazel attr default unless overridden."""
    fields = dict(
        build_mode = "",
        extra_build_tools = [],
        build_tools_repo = "",
        build_target = None,
        ignore_dependencies = [],
        extra_dependencies = [],
        install_exclude_globs = [],
        post_install_patches = [],
        pre_build_patches = [],
        site_hooks = [],
        build_backend = "",
        site_paths = [],
        bin_paths = [],
        data_paths = [],
        include_paths = [],
        wheel_library_tags = [],
        precompile = "",
    )
    fields.update(kwargs)
    return struct(**fields)

def _resolve_with_tags(pkg_tag, wildcard_tag = None, lock_build_mode = None):
    foo_pkg = {
        "name": "foo",
        "version": "1.0",
        "dependencies": [],
        "files": [
            {"name": "foo-1.0-py3-none-any.whl", "sha256": "aaaa"},
            {"name": "foo-1.0.tar.gz", "sha256": "bbbb"},
        ],
    }
    if lock_build_mode:
        foo_pkg["build_mode"] = lock_build_mode
    lock_model_data = {
        "packages": {"foo@1.0": foo_pkg},
        "pins": {"foo": "foo@1.0"},
    }
    annotations = {}
    if pkg_tag != None:
        annotations["foo"] = package_tag_to_dict_for_testing(pkg_tag)
    if wildcard_tag != None:
        annotations["*"] = package_tag_to_dict_for_testing(wildcard_tag)
    return resolve(lock_model_data, annotations_data = annotations or None).packages["foo@1.0"]

def _subject(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])

# buildifier: disable=unused-variable
def _test_default_is_auto_impl(env, target):
    pkg = _resolve_with_tags(_pkg_tag())
    env.expect.that_str(pkg["build_mode"]).equals("auto")
    env.expect.that_str(pkg["precompile"]).equals("")
    env.expect.that_bool(pkg["build_backend"] == None).equals(True)

    # Raw tag conversion stringifies Label / label_list attrs and omits unset defaults.
    # post_install_patches is desugared into wheel rules rather than kept in package_tag_to_dict.
    raw = package_tag_to_dict_for_testing(_pkg_tag(
        build_target = Label("//pkg:custom"),
        post_install_patches = [Label("//pkg:post.patch")],
        pre_build_patches = [Label("//pkg:pre.patch")],
        install_exclude_globs = ["*.pyc", "*.pyc"],
    ))
    env.expect.that_str(raw["build_target"]).equals(str(Label("//pkg:custom")))
    env.expect.that_bool("post_install_patches" not in raw).equals(True)
    env.expect.that_collection(raw["pre_build_patches"]).contains_exactly([str(Label("//pkg:pre.patch"))])
    env.expect.that_bool("build_mode" not in raw).equals(True)
    env.expect.that_bool("build_backend" not in raw).equals(True)

    resolved_dedup = _resolve_with_tags(_pkg_tag(install_exclude_globs = ["*.pyc", "tests/**", "*.pyc"]))
    env.expect.that_collection(resolved_dedup["install_exclude_globs"]).contains_exactly(["*.pyc", "tests/**"]).in_order()

def _test_default_is_auto(name):
    _subject(name)
    analysis_test(name = name, target = name + "_subject", impl = _test_default_is_auto_impl)

# buildifier: disable=unused-variable
def _test_specific_inherits_wildcard_impl(env, target):
    # A specific entry that only sets another field inherits build_mode and precompile from "*".
    pkg = _resolve_with_tags(
        _pkg_tag(site_hooks = ["import foo"]),
        _pkg_tag(build_mode = "always", precompile = "enabled"),
    )
    env.expect.that_str(pkg["build_mode"]).equals("always")
    env.expect.that_str(pkg["precompile"]).equals("enabled")
    env.expect.that_collection(pkg["site_hooks"]).contains_exactly(["import foo"])

def _test_specific_inherits_wildcard(name):
    _subject(name)
    analysis_test(name = name, target = name + "_subject", impl = _test_specific_inherits_wildcard_impl)

# buildifier: disable=unused-variable
def _test_specific_auto_opts_out_impl(env, target):
    pkg = _resolve_with_tags(
        _pkg_tag(build_mode = "auto", precompile = "disabled"),
        _pkg_tag(build_mode = "never", precompile = "enabled"),
    )
    env.expect.that_str(pkg["build_mode"]).equals("auto")
    env.expect.that_str(pkg["precompile"]).equals("disabled")

    pkg_auto = _resolve_with_tags(
        _pkg_tag(precompile = "auto"),
        _pkg_tag(precompile = "enabled"),
    )
    env.expect.that_str(pkg_auto["precompile"]).equals("auto")

def _test_specific_auto_opts_out(name):
    _subject(name)
    analysis_test(name = name, target = name + "_subject", impl = _test_specific_auto_opts_out_impl)

# buildifier: disable=unused-variable
def _test_never_disallows_sdist_impl(env, target):
    env.expect.that_bool(sdist_builds_disallowed_for_testing({"build_mode": "never"})).equals(True)
    env.expect.that_bool(sdist_builds_disallowed_for_testing({"build_mode": "auto"})).equals(False)
    env.expect.that_bool(sdist_builds_disallowed_for_testing({"build_mode": "always"})).equals(False)

def _test_never_disallows_sdist(name):
    _subject(name)
    analysis_test(name = name, target = name + "_subject", impl = _test_never_disallows_sdist_impl)

# buildifier: disable=unused-variable
def _test_never_build_target_exempt_impl(env, target):
    pkg = {"build_mode": "never", "build_target": "@@//pkg:wheel"}
    env.expect.that_bool(sdist_builds_disallowed_for_testing(pkg)).equals(False)

def _test_never_build_target_exempt(name):
    _subject(name)
    analysis_test(name = name, target = name + "_subject", impl = _test_never_build_target_exempt_impl)

def _wheel_tag(**kwargs):
    fields = dict(
        package = "foo",
        match = "*",
        source = "",
        workspace = "",
        patches = [],
        exclude_globs = [],
        site_paths = [],
        bin_paths = [],
        data_paths = [],
        include_paths = [],
    )
    fields.update(kwargs)
    return struct(**fields)

# buildifier: disable=unused-variable
def _test_wheel_tag_collection_and_desugaring_impl(env, target):
    """Desugars post_install_patches and scopes workspace='*' strictly to the declaring module."""
    mod_a = struct(
        name = "mod_a",
        tags = struct(
            package = [
                _pkg_tag(
                    name = "Foo_Bar",
                    workspace = "ws_a1",
                    source = "",
                    post_install_patches = [Label("//pkg:post.patch")],
                ),
            ],
            wheel = [
                _wheel_tag(
                    package = "Foo_Bar",
                    workspace = "*",
                    match = "*manylinux*",
                    patches = [Label("//pkg:linux.patch")],
                    exclude_globs = ["*.pdb"],
                ),
            ],
        ),
    )
    mod_b = struct(
        name = "mod_b",
        tags = struct(
            package = [],
            wheel = [
                _wheel_tag(
                    package = "baz",
                    workspace = "",  # inferred because mod_b declares one workspace
                    patches = [Label("//pkg:baz.patch")],
                ),
            ],
        ),
    )
    collected = collect_package_and_wheel_tags_for_testing(
        [mod_a, mod_b],
        {"mod_a": ["ws_a1", "ws_a2"], "mod_b": ["ws_b"]},
        {"ws_a1": True, "ws_a2": True, "ws_b": True},
    )

    # ws_a1 receives desugared post_install_patches (first) + wildcard wheel rule (second).
    a1_rules = collected.workspace_wheel_rules["ws_a1"]
    env.expect.that_int(len(a1_rules)).equals(2)
    env.expect.that_str(a1_rules[0]["package"]).equals("foo-bar")
    env.expect.that_str(a1_rules[0]["match"]).equals("*")
    env.expect.that_collection(a1_rules[0]["patches"]).contains_exactly([str(Label("//pkg:post.patch"))])
    env.expect.that_bool(a1_rules[0]["allow_missing_package"]).equals(False)
    env.expect.that_str(a1_rules[1]["match"]).equals("*manylinux*")
    env.expect.that_bool(a1_rules[1]["allow_missing_package"]).equals(True)
    env.expect.that_bool("post_install_patches" not in collected.workspace_packages["ws_a1"]["foo-bar"]).equals(True)

    # ws_a2 receives mod_a's workspace="*" rule, while mod_b's ws_b does NOT.
    env.expect.that_int(len(collected.workspace_wheel_rules["ws_a2"])).equals(1)
    env.expect.that_str(collected.workspace_wheel_rules["ws_a2"][0]["package"]).equals("foo-bar")
    env.expect.that_int(len(collected.workspace_wheel_rules["ws_b"])).equals(1)
    env.expect.that_str(collected.workspace_wheel_rules["ws_b"][0]["package"]).equals("baz")

    # Wildcard validation passes when at least one workspace matched.
    wc = collected.wildcard_rules[0]
    validate_wildcard_wheel_rules_for_testing(
        collected.wildcard_rules,
        {wc.id: {"matched_packages": True, "matched_wheels": True, "matched_sdist": False, "available_wheels": ["foo_bar-1.0-manylinux.whl"]}},
    )

def _test_wheel_tag_collection_and_desugaring(name):
    _subject(name)
    analysis_test(name = name, target = name + "_subject", impl = _test_wheel_tag_collection_and_desugaring_impl)

def _make_collect_fail_rule(case):
    def _impl(_ctx):
        if case == "wildcard_pkg":
            mod = struct(name = "m", tags = struct(package = [], wheel = [_wheel_tag(package = "*", patches = [Label("//pkg:a.patch")])]))
            collect_package_and_wheel_tags_for_testing([mod], {"m": ["ws"]}, {"ws": True})
        elif case == "extra_pkg":
            mod = struct(name = "m", tags = struct(package = [], wheel = [_wheel_tag(package = "foo[dev]", patches = [Label("//pkg:a.patch")])]))
            collect_package_and_wheel_tags_for_testing([mod], {"m": ["ws"]}, {"ws": True})
        elif case == "empty_mods":
            mod = struct(name = "m", tags = struct(package = [], wheel = [_wheel_tag(package = "foo")]))
            collect_package_and_wheel_tags_for_testing([mod], {"m": ["ws"]}, {"ws": True})
        elif case == "wildcard_post_install":
            mod = struct(name = "m", tags = struct(package = [_pkg_tag(name = "*", workspace = "ws", source = "", post_install_patches = [Label("//pkg:a.patch")])], wheel = []))
            collect_package_and_wheel_tags_for_testing([mod], {"m": ["ws"]}, {"ws": True})
        elif case == "wildcard_ws_zero_match":
            validate_wildcard_wheel_rules_for_testing(
                [struct(id = "w0", package = "foo", source = "", match = "*win*", module = "m", workspaces = ["ws1", "ws2"], path_override_attrs = [])],
                {"w0": {"matched_packages": True, "matched_wheels": False, "matched_sdist": False, "available_wheels": ["foo-1.0-py3-none-any.whl"]}},
            )
        return []

    return rule(implementation = _impl)

_fail_wildcard_pkg = _make_collect_fail_rule("wildcard_pkg")
_fail_extra_pkg = _make_collect_fail_rule("extra_pkg")
_fail_empty_mods = _make_collect_fail_rule("empty_mods")
_fail_wildcard_post_install = _make_collect_fail_rule("wildcard_post_install")
_fail_wildcard_ws_zero_match = _make_collect_fail_rule("wildcard_ws_zero_match")

def _test_wheel_tag_rejects_wildcard_pkg(name):
    util.helper_target(_fail_wildcard_pkg, name = name + "_subject")
    analysis_test(
        name = name,
        target = name + "_subject",
        expect_failure = True,
        impl = lambda env, target: env.expect.that_target(target).failures().contains_predicate(
            matching.contains("does not support package = '*'"),
        ),
    )

def _test_wheel_tag_rejects_extra(name):
    util.helper_target(_fail_extra_pkg, name = name + "_subject")
    analysis_test(
        name = name,
        target = name + "_subject",
        expect_failure = True,
        impl = lambda env, target: env.expect.that_target(target).failures().contains_predicate(
            matching.contains("cannot specify an extra"),
        ),
    )

def _test_wheel_tag_rejects_empty_mods(name):
    util.helper_target(_fail_empty_mods, name = name + "_subject")
    analysis_test(
        name = name,
        target = name + "_subject",
        expect_failure = True,
        impl = lambda env, target: env.expect.that_target(target).failures().contains_predicate(
            matching.contains("must set at least one of"),
        ),
    )

def _test_wildcard_package_rejects_post_install_patches(name):
    util.helper_target(_fail_wildcard_post_install, name = name + "_subject")
    analysis_test(
        name = name,
        target = name + "_subject",
        expect_failure = True,
        impl = lambda env, target: env.expect.that_target(target).failures().contains_predicate(
            matching.contains("cannot specify 'post_install_patches' in workspace 'ws'"),
        ),
    )

def _test_wildcard_ws_wheel_zero_match_fails(name):
    util.helper_target(_fail_wildcard_ws_zero_match, name = name + "_subject")
    analysis_test(
        name = name,
        target = name + "_subject",
        expect_failure = True,
        impl = lambda env, target: env.expect.that_target(target).failures().contains_predicate(
            matching.contains("matched no wheels in any workspace of module 'm'"),
        ),
    )

# buildifier: disable=unused-variable
def _test_lock_default_build_mode_precedence_impl(env, target):
    # Lock/project default build_mode ("always") clears wheel_candidates when no annotation overrides it.
    pkg_default = _resolve_with_tags(None, lock_build_mode = "always")
    env.expect.that_str(pkg_default["build_mode"]).equals("always")
    env.expect.that_int(len(pkg_default["wheel_candidates"])).equals(0)

    # An annotation setting another attr (leaving build_mode unset) preserves the lock default.
    pkg_other_attr = _resolve_with_tags(
        _pkg_tag(build_tools_repo = "build_tools"),
        wildcard_tag = _pkg_tag(site_hooks = ["import foo"]),
        lock_build_mode = "always",
    )
    env.expect.that_str(pkg_other_attr["build_mode"]).equals("always")
    env.expect.that_int(len(pkg_other_attr["wheel_candidates"])).equals(0)

    # Explicit package(build_mode = "auto") overrides the lock default and keeps wheels.
    pkg_override = _resolve_with_tags(_pkg_tag(build_mode = "auto"), lock_build_mode = "always")
    env.expect.that_str(pkg_override["build_mode"]).equals("auto")
    env.expect.that_int(len(pkg_override["wheel_candidates"])).equals(1)

    # Explicit wildcard package(name = "*", build_mode = "never") also overrides the lock default.
    pkg_wc_override = _resolve_with_tags(None, wildcard_tag = _pkg_tag(build_mode = "never"), lock_build_mode = "always")
    env.expect.that_str(pkg_wc_override["build_mode"]).equals("never")
    env.expect.that_int(len(pkg_wc_override["wheel_candidates"])).equals(1)

def _test_lock_default_build_mode_precedence(name):
    _subject(name)
    analysis_test(name = name, target = name + "_subject", impl = _test_lock_default_build_mode_precedence_impl)

def build_mode_test_suite(name):
    test_suite(
        name = name,
        tests = [
            _test_default_is_auto,
            _test_specific_inherits_wildcard,
            _test_specific_auto_opts_out,
            _test_lock_default_build_mode_precedence,
            _test_never_disallows_sdist,
            _test_never_build_target_exempt,
            _test_wheel_tag_collection_and_desugaring,
            _test_wheel_tag_rejects_wildcard_pkg,
            _test_wheel_tag_rejects_extra,
            _test_wheel_tag_rejects_empty_mods,
            _test_wildcard_package_rejects_post_install_patches,
            _test_wildcard_ws_wheel_zero_match_fails,
        ],
    )
