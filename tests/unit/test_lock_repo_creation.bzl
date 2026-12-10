"""Tests for lock_repo_creation helpers."""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:truth.bzl", "matching")
load("@rules_testing//lib:util.bzl", "util")

# buildifier: disable=bzl-visibility
load(
    "//pycross/private:lock_contract.bzl",
    "build_repo_name",
    "is_extras_proxy",
    "is_reserved_internal_repo_name",
    "member_constraint_label",
    "sdist_repo_name",
    "spoke_repo_name",
    "spoke_slot_label",
    "spoke_versioned_lib_target",
    "state_constraint_label",
    "state_repo_name",
    "whldir_name",
)

# buildifier: disable=bzl-visibility
load(
    "//pycross/private:lock_repo_creation.bzl",
    "effective_wheel_mods_for_testing",
    "extra_build_tool_names_for_testing",
    "fallback_hook_packages_info_for_testing",
    "filter_package_repo_overrides_for_testing",
    "filter_spoke_overrides_for_testing",
    "known_packages_from_lock_for_testing",
    "local_wheel_dedup_key_and_repo_name_for_testing",
    "remote_file_dedup_key_and_repo_name_for_testing",
)

# buildifier: disable=bzl-visibility
load("//pycross/private:lock_resolver.bzl", "PASSTHROUGH_PACKAGE_ATTRS")

# buildifier: disable=bzl-visibility
load("//pycross/private:repo_slots.bzl", "assign_fork_slots")

# buildifier: disable=bzl-visibility
load("//pycross/private:spoke_hooks.bzl", "spoke_hook_backend_subdirs")

# buildifier: disable=bzl-visibility
load("//pycross/private:spoke_repo.bzl", "build_spoke_payloads")

# buildifier: disable=bzl-visibility
load("//pycross/private:state_repo.bzl", "merge_workspace_locks", "slim_member_lock")

# buildifier: disable=bzl-visibility
load("//pycross/private:util.bzl", "canonicalize_package_key", "parse_flag_arg", "record_resolution_marker")

# buildifier: disable=bzl-visibility
load("//pycross/private:variant_util.bzl", "split_variant_tokens", "variant_set_suffix")

# buildifier: disable=bzl-visibility
load("//pycross/private/thin_repo:metadata.bzl", "hook_subdir_build")

# buildifier: disable=unused-variable
def _test_remote_file_dedup_key_and_repo_name_impl(env, target):
    """Filename-only remote files factor workspace pypi_indexes into cross-workspace dedup and repo names."""
    fn = remote_file_dedup_key_and_repo_name_for_testing
    key = "pkg-1.0-py3-none-any.whl/deadbeef"

    # Filename-only with no workspace indexes keeps the plain repo name.
    k_default, r_default = fn(key, {"name": "pkg-1.0-py3-none-any.whl"}, [])
    env.expect.that_str(r_default).equals("pypi_pkg_1_0_py3_none_any_whl_deadbeef")

    # Different workspace pypi_indexes get distinct dedup keys and distinct repo names.
    k_idx_a, r_idx_a = fn(key, {"name": "pkg-1.0-py3-none-any.whl"}, ["https://a.example.com/simple/"])
    k_idx_b, r_idx_b = fn(key, {"name": "pkg-1.0-py3-none-any.whl"}, ["https://b.example.com/simple/"])
    env.expect.that_bool(k_idx_a != k_default).equals(True)
    env.expect.that_bool(k_idx_a != k_idx_b).equals(True)
    env.expect.that_bool(r_idx_a != r_default).equals(True)
    env.expect.that_bool(r_idx_a != r_idx_b).equals(True)

    # Identical workspace pypi_indexes deduplicate together; different order does not.
    k_idx_ab, r_idx_ab = fn(key, {"name": "pkg-1.0-py3-none-any.whl"}, ["https://a.example.com/simple/", "https://b.example.com/simple/"])
    k_idx_ab2, r_idx_ab2 = fn(key, {"name": "pkg-1.0-py3-none-any.whl"}, ["https://a.example.com/simple/", "https://b.example.com/simple/"])
    k_idx_ba, r_idx_ba = fn(key, {"name": "pkg-1.0-py3-none-any.whl"}, ["https://b.example.com/simple/", "https://a.example.com/simple/"])
    env.expect.that_bool(k_idx_ab == k_idx_ab2).equals(True)
    env.expect.that_str(r_idx_ab).equals(r_idx_ab2)
    env.expect.that_bool(k_idx_ab != k_idx_ba).equals(True)
    env.expect.that_bool(r_idx_ab != r_idx_ba).equals(True)

    # Files with explicit urls or per-package index ignore workspace pypi_indexes.
    k_url, r_url = fn(key, {"name": "pkg-1.0-py3-none-any.whl", "urls": ["https://files.example.com/pkg.whl"]}, ["https://a.example.com/simple/"])
    env.expect.that_bool(k_url == k_default).equals(True)
    env.expect.that_str(r_url).equals(r_default)

    k_pkg_idx, r_pkg_idx = fn(key, {"name": "pkg-1.0-py3-none-any.whl", "index": "https://pkg.example.com/simple/"}, ["https://a.example.com/simple/"])
    env.expect.that_bool(k_pkg_idx == k_default).equals(True)
    env.expect.that_str(r_pkg_idx).equals(r_default)

    # Punctuation-heavy keys (epochs, local versions, URL query chars) sanitize cleanly.
    _k_punct, r_punct = fn("foo-1!2.0+cu121-cp312-cp312-linux_x86_64.whl/abcd", {"name": "foo-1!2.0+cu121-cp312-cp312-linux_x86_64.whl"}, [])
    env.expect.that_str(r_punct).equals("pypi_foo_1_2_0_cu121_cp312_cp312_linux_x86_64_whl_abcd")

    # Wheel customizations fold into dedup keys and repo names, sharing identical mods (order-independent).
    k_mod_a, r_mod_a = fn(key, {"name": "pkg-1.0-py3-none-any.whl"}, [], wheel_mods = {"install_exclude_globs": ["b/**", "a/**"]})
    k_mod_a2, r_mod_a2 = fn(key, {"name": "pkg-1.0-py3-none-any.whl"}, [], wheel_mods = {"install_exclude_globs": ["a/**", "b/**", "a/**"]})
    k_mod_empty, r_mod_empty = fn(key, {"name": "pkg-1.0-py3-none-any.whl"}, [], wheel_mods = {"install_exclude_globs": []})
    k_mod_b, r_mod_b = fn(key, {"name": "pkg-1.0-py3-none-any.whl"}, [], wheel_mods = {"install_exclude_globs": ["docs/**"]})
    k_idx_mod, r_idx_mod = fn(
        key,
        {"name": "pkg-1.0-py3-none-any.whl"},
        ["https://a.example.com/simple/"],
        wheel_mods = {"install_exclude_globs": ["a/**", "b/**"]},
    )
    env.expect.that_bool(k_mod_a != k_default).equals(True)
    env.expect.that_bool(k_mod_a == k_mod_a2).equals(True)
    env.expect.that_str(r_mod_a).equals(r_mod_a2)
    env.expect.that_bool(k_mod_empty == k_default).equals(True)
    env.expect.that_str(r_mod_empty).equals(r_default)
    env.expect.that_bool(k_mod_a != k_mod_b).equals(True)
    env.expect.that_bool(r_mod_a != r_mod_b).equals(True)
    env.expect.that_str(r_mod_a).contains("_w_")
    env.expect.that_str(r_idx_mod).contains("_idx_")
    env.expect.that_str(r_idx_mod).contains("_w_")
    env.expect.that_bool(k_idx_mod != k_mod_a).equals(True)

    # Local wheels deduplicate by (label, wheel_mods) and isolate distinct labels with the same filename.
    local_fn = local_wheel_dedup_key_and_repo_name_for_testing
    lk_a, lr_a = local_fn("@@//a:pkg-1.0-py3-none-any.whl", "pkg-1.0-py3-none-any.whl")
    lk_a2, lr_a2 = local_fn("@@//a:pkg-1.0-py3-none-any.whl", "pkg-1.0-py3-none-any.whl")
    lk_b, lr_b = local_fn("@@//b:pkg-1.0-py3-none-any.whl", "pkg-1.0-py3-none-any.whl")
    lk_mod, lr_mod = local_fn("@@//a:pkg-1.0-py3-none-any.whl", "pkg-1.0-py3-none-any.whl", wheel_mods = {"site_paths": ["pkg"]})
    env.expect.that_bool(lk_a == lk_a2).equals(True)
    env.expect.that_str(lr_a).equals(lr_a2)
    env.expect.that_bool(lr_a.startswith("pypi__local_")).equals(True)
    env.expect.that_bool(lk_a != lk_b).equals(True)
    env.expect.that_bool(lr_a != lr_b).equals(True)
    env.expect.that_bool(lk_a != lk_mod).equals(True)
    env.expect.that_bool(lr_a != lr_mod).equals(True)

    # Patch ordering is significant in dedup keys and repo names (unlike set-like globs/paths).
    kp_ab, rp_ab = fn(key, {"name": "pkg-1.0-py3-none-any.whl"}, [], wheel_mods = {"patches": ["@@//p:a.patch", "@@//p:b.patch"]})
    kp_ab_dup, rp_ab_dup = fn(key, {"name": "pkg-1.0-py3-none-any.whl"}, [], wheel_mods = {"patches": ["@@//p:a.patch", "@@//p:b.patch", "@@//p:a.patch"]})
    kp_ba, rp_ba = fn(key, {"name": "pkg-1.0-py3-none-any.whl"}, [], wheel_mods = {"patches": ["@@//p:b.patch", "@@//p:a.patch"]})
    env.expect.that_bool(kp_ab == kp_ab_dup).equals(True)
    env.expect.that_str(rp_ab).equals(rp_ab_dup)
    env.expect.that_bool(kp_ab != kp_ba).equals(True)
    env.expect.that_bool(rp_ab != rp_ba).equals(True)
    env.expect.that_str(rp_ab).contains("_w_")

    # _effective_wheel_mods unions package + candidate excludes, preserves patch order, and lets candidate paths override package defaults.
    eff = effective_wheel_mods_for_testing(
        {
            "install_exclude_globs": ["tests/**"],
            "site_paths": ["pkg"],
            "bin_paths": ["cli"],
        },
        {
            "wheel_mods": {
                "patches": ["@@//p:z.patch", "@@//p:a.patch"],
                "install_exclude_globs": ["*.pdb"],
                "site_paths": ["pkg", "_extra.so"],
            },
        },
    )
    env.expect.that_collection(eff["patches"]).contains_exactly(["@@//p:z.patch", "@@//p:a.patch"]).in_order()
    env.expect.that_collection(eff["install_exclude_globs"]).contains_exactly(["*.pdb", "tests/**"]).in_order()
    env.expect.that_collection(eff["site_paths"]).contains_exactly(["_extra.so", "pkg"]).in_order()
    env.expect.that_collection(eff["bin_paths"]).contains_exactly(["cli"])

def _test_remote_file_dedup_key_and_repo_name(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_remote_file_dedup_key_and_repo_name_impl)

# buildifier: disable=unused-variable
def _test_assign_fork_slots_and_sdist_repo_name_impl(env, target):
    """assign_fork_slots stays stable across version bumps and sdist_repo_name is collision-free."""
    pkgs_v1 = {
        "requests@2.32.3": {},
        "numpy@1.26.4": {},
        "numpy@2.2.0": {},
        "numpy[extra]@2.2.0": {},
        "torch@2.9.1~aaaa1111": {},
        "torch@2.9.1~bbbb2222": {},
    }
    slots_v1 = assign_fork_slots(pkgs_v1)
    env.expect.that_str(slots_v1["requests@2.32.3"]).equals("")
    env.expect.that_str(slots_v1["numpy@1.26.4"]).equals("s0")
    env.expect.that_str(slots_v1["numpy@2.2.0"]).equals("s1")
    env.expect.that_str(slots_v1["numpy[extra]@2.2.0"]).equals("s1")
    env.expect.that_str(slots_v1["torch@2.9.1~aaaa1111"]).equals("s0")
    env.expect.that_str(slots_v1["torch@2.9.1~bbbb2222"]).equals("s1")

    # Routine version bumps preserve slot assignments (numeric ordering: 9.0.0 < 10.0.0).
    slots_v2 = assign_fork_slots({
        "requests@2.32.4": {},
        "numpy@1.26.5": {},
        "numpy@10.0.0": {},
    })
    env.expect.that_str(slots_v2["requests@2.32.4"]).equals("")
    env.expect.that_str(slots_v2["numpy@1.26.5"]).equals("s0")
    env.expect.that_str(slots_v2["numpy@10.0.0"]).equals("s1")

    # Versioned sdist_repo_name avoids cross-package collisions (foo@1.0 vs foo-1@0) and epochs/tags.
    env.expect.that_str(sdist_repo_name("uv", "iniconfig@2.0.0")).equals("uv__sdist_iniconfig__2_0_0")
    env.expect.that_str(sdist_repo_name("uv", "foo@1!2.0")).equals("uv__sdist_foo__1_2_0")
    env.expect.that_str(sdist_repo_name("uv", "torch@2.9.1~aaaa1111")).equals("uv__sdist_torch__2_9_1__aaaa1111")
    env.expect.that_str(sdist_repo_name("uv", "foo@1.0")).equals("uv__sdist_foo__1_0")
    env.expect.that_str(sdist_repo_name("uv", "foo-1@0")).equals("uv__sdist_foo_1__0")
    env.expect.that_bool(sdist_repo_name("uv", "foo@1.0") != sdist_repo_name("uv", "foo-1@0")).equals(True)

    # Reserved internal repo prefixes match state/spoke/sdist repos only.
    env.expect.that_bool(is_reserved_internal_repo_name("uv", "uv__state")).equals(True)
    env.expect.that_bool(is_reserved_internal_repo_name("uv", "uv__pkg_six")).equals(True)
    env.expect.that_bool(is_reserved_internal_repo_name("uv", "uv__sdist_six__1_16_0")).equals(True)
    env.expect.that_bool(is_reserved_internal_repo_name("uv", "uv__sdist")).equals(False)
    env.expect.that_bool(is_reserved_internal_repo_name("uv", "uv__whl_foo")).equals(False)
    env.expect.that_bool(is_reserved_internal_repo_name("uv", "uv__build")).equals(False)

def _test_assign_fork_slots_and_sdist_repo_name(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_assign_fork_slots_and_sdist_repo_name_impl)

# buildifier: disable=unused-variable
def _test_merge_workspace_locks_marker_deps_impl(env, target):
    """Multi-member merge retains marker_dependencies if any member lists them."""
    ws_merged = merge_workspace_locks([
        ("ws__build", {
            "packages": {
                "pkg@1.0": {"marker_dependencies": []},
                "empty@1.0": {},
            },
        }),
        ("ws_app", {
            "packages": {
                "pkg@1.0": {"marker_dependencies": [{"key": "dep@1.0"}]},
            },
        }),
    ])
    other_merged = merge_workspace_locks([
        ("other_ws", {
            "packages": {
                "pkg@1.0": {"marker_dependencies": []},
            },
        }),
    ])
    env.expect.that_bool(bool(ws_merged["packages"]["pkg@1.0"].get("marker_dependencies"))).equals(True)
    env.expect.that_bool(bool(ws_merged["packages"]["empty@1.0"].get("marker_dependencies"))).equals(False)
    env.expect.that_bool(bool(other_merged["packages"]["pkg@1.0"].get("marker_dependencies"))).equals(False)

def _test_merge_workspace_locks_marker_deps(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_merge_workspace_locks_marker_deps_impl)

# buildifier: disable=unused-variable
def _test_known_packages_from_lock_impl(env, target):
    """known_packages uses sorted, deduplicated canonical pin names independent of versions."""
    lock_v1 = {
        "pins": {
            "Setuptools": "setuptools@68.0.0",
            "setuptools[extra]": "setuptools[extra]@68.0.0",
            "My_Pkg": {"cpu": "my-pkg@1.0.0", "gpu": "my-pkg@2.0.0"},
        },
        "packages": {
            "setuptools@68.0.0": {},
            "unpinned-transitive@0.1.0": {},
        },
    }
    lock_v2 = {
        "pins": {
            "my-pkg": "my-pkg@3.0.0",
            "setuptools": "setuptools@75.0.0",
        },
        "packages": {
            "setuptools@75.0.0": {},
        },
    }
    expected = ["my-pkg", "setuptools"]
    env.expect.that_collection(known_packages_from_lock_for_testing(lock_v1)).contains_exactly(expected).in_order()
    env.expect.that_collection(known_packages_from_lock_for_testing(lock_v2)).contains_exactly(expected).in_order()

    # extra_build_tools strips versions and deduplicates/sorts canonical names.
    tools_v1 = extra_build_tool_names_for_testing(["Setuptools@68.0.0", "my_tool@1.0.0", "setuptools@68.0.0"])
    tools_v2 = extra_build_tool_names_for_testing(["my-tool@2.0.0", "setuptools@75.0.0"])
    env.expect.that_collection(tools_v1).contains_exactly(["my-tool", "setuptools"]).in_order()
    env.expect.that_collection(tools_v2).contains_exactly(["my-tool", "setuptools"]).in_order()

def _test_known_packages_from_lock(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_known_packages_from_lock_impl)

# buildifier: disable=unused-variable
def _test_lock_contract_and_helpers_impl(env, target):
    """Verify shared lock_contract, canonicalize_package_key, parse_flag_arg, and variant_util helpers."""
    env.expect.that_str(state_repo_name("uv")).equals("uv__state")
    env.expect.that_str(spoke_repo_name("uv", "my-pkg")).equals("uv__pkg_my_pkg")
    env.expect.that_str(build_repo_name("uv")).equals("uv__build")
    env.expect.that_str(state_constraint_label("uv__state", "extra_cpu")).equals("@uv__state//:is_extra_cpu")
    env.expect.that_str(member_constraint_label("uv__state", "res_deadbeef", {"res_deadbeef": "sys_platform == 'linux'"})).equals("//_markers:is_res_deadbeef")
    env.expect.that_str(member_constraint_label("uv__state", "extra_cpu", {"res_deadbeef": "sys_platform == 'linux'"})).equals("@uv__state//:is_extra_cpu")
    env.expect.that_str(spoke_slot_label("uv", "my-pkg", "pkg")).equals("@uv__pkg_my_pkg//:pkg")
    env.expect.that_str(spoke_slot_label("uv", "my-pkg@s1", "wheel")).equals("@uv__pkg_my_pkg//:wheel_s1")
    env.expect.that_str(spoke_slot_label("uv", "my-pkg[opt]@s0", "raw")).equals("@uv__pkg_my_pkg//:_raw_[opt]_s0")
    env.expect.that_str(spoke_slot_label("uv", "my-pkg@s0", "hook", subdir = "_cargo")).equals("@uv__pkg_my_pkg//_cargo:pkg_s0")
    env.expect.that_str(spoke_versioned_lib_target("six@1.17.0")).equals("1.17.0")
    env.expect.that_str(spoke_versioned_lib_target("torch@2.7.0+cu124")).equals("2.7.0+cu124")
    env.expect.that_str(spoke_versioned_lib_target("torch@2.9.1~aaaa1111")).equals("2.9.1~aaaa1111")
    env.expect.that_str(spoke_versioned_lib_target("foo@1!2.0")).equals("1!2.0")
    env.expect.that_str(spoke_versioned_lib_target("bar[gpu]@1.0.0")).equals("1.0.0[gpu]")
    env.expect.that_str(spoke_versioned_lib_target("foo@dev")).equals("pkg@dev")
    env.expect.that_str(spoke_versioned_lib_target("foo")).equals("pkg@")
    env.expect.that_str(whldir_name("Typing_Extensions@4.12.2")).equals("typing_extensions-4.12.2.whldir")
    env.expect.that_str(whldir_name("torch@2.5.0~abcd1234")).equals("torch-2.5.0~abcd1234.whldir")
    env.expect.that_bool(is_extras_proxy("foo[bar]@1.0", {})).equals(True)
    env.expect.that_bool(is_extras_proxy("foo[bar]@1.0", {"wheel_candidates": [{"filename": "foo.whl"}]})).equals(False)
    env.expect.that_bool(is_extras_proxy("foo@1.0", {})).equals(False)

    canon = canonicalize_package_key("Foo_Bar[My_Extra]@1.0~abcd1234")
    env.expect.that_str(canon.canonical).equals("foo-bar[my-extra]@1.0~abcd1234")
    env.expect.that_bool(canon.has_version).equals(True)
    env.expect.that_bool(canon.has_tag).equals(True)
    env.expect.that_str(canonicalize_package_key("*", allow_wildcard = True).canonical).equals("*")

    parsed_flag = parse_flag_arg("--@repo//_variants:extra_a")
    env.expect.that_str(parsed_flag.label).equals("@repo//_variants:extra_a")
    env.expect.that_str(parsed_flag.value).equals("True")
    env.expect.that_bool(parsed_flag.has_value).equals(False)

    env.expect.that_str(variant_set_suffix(["b", "a"])).equals("a_b")
    env.expect.that_collection(split_variant_tokens(" a , , b ")).contains_exactly(["a", "b"]).in_order()
    env.expect.that_collection(split_variant_tokens("")).contains_exactly([])

def _test_lock_contract_and_helpers(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_lock_contract_and_helpers_impl)

def _empty_workspace_repo_subject_impl(_ctx):
    state_constraint_label("", "extra_cpu")
    return []

_empty_workspace_repo_subject = rule(implementation = _empty_workspace_repo_subject_impl)

def _test_lock_contract_rejects_empty_workspace_repo_impl(env, target):
    env.expect.that_target(target).failures().contains_predicate(
        matching.contains("state_target_label requires a non-empty repository name"),
    )

def _test_lock_contract_rejects_empty_workspace_repo(name):
    util.helper_target(_empty_workspace_repo_subject, name = name + "_subject")
    analysis_test(
        name = name,
        target = name + "_subject",
        impl = _test_lock_contract_rejects_empty_workspace_repo_impl,
        expect_failure = True,
    )

_SDIST_ONLY_PASSTHROUGH_ATTRS = {
    "build_backend": True,
    "build_tools_repo": True,
    "pre_build_patches": True,
    "site_hooks": True,
}

# buildifier: disable=unused-variable
def _test_spoke_payload_passthrough_and_isolation_impl(env, target):
    """build_spoke_payloads forwards all non-sdist PASSTHROUGH_PACKAGE_ATTRS and ignores sdist-only fields."""
    pkgs_v1 = {
        "default-pkg@1.0": {
            "name": "default-pkg",
            "version": "1.0",
            "wheel_candidates": [{"filename": "default_pkg-1.0-py3-none-any.whl", "file_reference": {"key": "k1"}}],
            "extra_build_tools": ["cython@3.0.0"],
            "build_backend": "setuptools_build",
            "build_mode": "auto",
            "build_tools_repo": "uv__build",
            "pre_build_patches": ["@@//patches:a.patch"],
            "site_hooks": ["import foo"],
            "source_dir": "sub/dir",
        },
        "full-pkg@2.0": {
            "name": "full-pkg",
            "version": "2.0",
            "marker_dependencies": [{"key": "default-pkg@1.0", "marker": "sys_platform == 'linux'"}],
            "wheel_candidates": [{"filename": "full_pkg-2.0-cp312-cp312-manylinux.whl", "file_reference": {"key": "k2"}}],
            "sdist_file": {"key": "s2"},
            "build_target": "@@//custom:full",
            "build_mode": "never",
            "install_exclude_globs": ["tests/**"],
            "sdist_wheel_mods": {"patches": [{"match": "*", "patch": "@@//patches:post.patch"}]},
            "site_paths": ["full_pkg"],
            "bin_paths": ["full-cli"],
            "data_paths": ["share"],
            "include_paths": ["full.h"],
            "wheel_library_tags": ["manual"],
            "precompile": "enabled",
        },
    }
    rmap = {"k1": "@pypi_default_pkg_1_0_py3_none_any_whl//:wheel", "k2": "@pypi_full_pkg_2_0_cp312_whl//:wheel", "s2": "@pypi_full_pkg_2_0_tar_gz//file:f.tar.gz"}
    slots = assign_fork_slots(pkgs_v1)
    spokes_v1 = build_spoke_payloads("ws", "ws__state", pkgs_v1, rmap, {}, slots)

    # Editing sdist-only fields leaves spoke payloads byte-identical.
    pkgs_v2 = {k: dict(v) for k, v in pkgs_v1.items()}
    pkgs_v2["default-pkg@1.0"]["extra_build_tools"] = ["cython@3.1.0"]
    pkgs_v2["default-pkg@1.0"]["pre_build_patches"] = ["@@//patches:b.patch"]
    pkgs_v2["default-pkg@1.0"]["site_hooks"] = ["import baz"]
    pkgs_v2["default-pkg@1.0"]["build_backend"] = "meson_build"
    pkgs_v2["default-pkg@1.0"]["build_tools_repo"] = "other__build"
    pkgs_v2["default-pkg@1.0"]["source_dir"] = "other/dir"
    spokes_v2 = build_spoke_payloads("ws", "ws__state", pkgs_v2, rmap, {}, slots)
    env.expect.that_str(json.encode(spokes_v2["default-pkg"].payload)).equals(json.encode(spokes_v1["default-pkg"].payload))

    full_entry = spokes_v1["full-pkg"].payload["entries"][0]
    env.expect.that_str(full_entry["sdist_build_target"]).equals("@@//custom:full")
    env.expect.that_str(full_entry["precompile"]).equals("enabled")
    env.expect.that_collection(full_entry["sdist_wheel_mods"]["patches"]).contains_exactly([
        {"match": "*", "patch": "@@//patches:post.patch"},
    ])

    # Drift guard: every PASSTHROUGH_PACKAGE_ATTRS key is either sdist-only, consumed by build_spoke_payloads
    # (`build_target`/`build_mode`), or forwarded directly into the spoke entry.
    all_passthrough_pkg = {
        field: (["val"] if type(default) == "list" else "never" if field == "build_mode" else "val")
        for field, (default, _mode) in PASSTHROUGH_PACKAGE_ATTRS.items()
    }
    drift_entry = build_spoke_payloads(
        "ws",
        "ws__state",
        {"drift@1.0": all_passthrough_pkg},
        {},
        {},
        {"drift@1.0": ""},
    )["drift"].payload["entries"][0]
    for field in PASSTHROUGH_PACKAGE_ATTRS:
        if field in _SDIST_ONLY_PASSTHROUGH_ATTRS or field in ("build_mode", "build_target"):
            continue
        env.expect.where(field = field).that_bool(field in drift_entry).equals(True)

def _test_spoke_payload_passthrough_and_isolation(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_spoke_payload_passthrough_and_isolation_impl)

# buildifier: disable=unused-variable
def _test_filter_and_slim_repo_overrides_impl(env, target):
    """Spoke override filtering isolates overrides per canonical package and slim_member_lock precomputes hook_subdirs."""
    hooks = {
        "maturin_build": True,
        "setuptools_rust_build": True,
        "custom_subdir_build": True,
        "no_subdir_hook_build": True,
    }
    hook_subdirs = {
        "maturin_build": "_cargo",
        "setuptools_rust_build": "_cargo",
        "custom_subdir_build": "_custom",
        "no_subdir_hook_build": "",
    }
    spoke_hooks = {
        "maturin_build": True,
        "setuptools_rust_build": True,
        "custom_subdir_build": True,
    }

    # 1. C/C++ overrides without package_repo hooks are completely stripped.
    cc_only = {
        "*": {"setuptools_build": {"copts": '["-O2"]'}},
        "numpy": {"meson_build": {"build_env": '{"FOO": "1"}'}},
        "scipy@1.14.0": {"cmake_build": {"cmake_args": '["-DFOO=ON"]'}},
    }
    env.expect.that_dict(filter_package_repo_overrides_for_testing(cc_only, hooks)).contains_exactly({})
    env.expect.that_dict(filter_spoke_overrides_for_testing(cc_only, spoke_hooks, "numpy")).contains_exactly({})

    # 2. Spoke override filtering scopes each spoke to only "*", "<name>", and "<name>@*".
    mixed_v1 = {
        "*": {
            "setuptools_build": {"copts": '["-O2"]'},
            "maturin_build": {"build_env": '{"RUSTFLAGS": "-C target-cpu=native"}'},
        },
        "jiter": {
            "maturin_build": {"cargo_lock": '"@@//cargo:jiter.lock"', "copts": '["-O2"]'},
            "setuptools_build": {"copts": '["-Wall"]'},
        },
        "cryptography@43.0.0": {
            "setuptools_rust_build": {"cargo_lock": '"@@//cargo:crypto.lock"'},
        },
        "custom-pkg": {
            "custom_subdir_build": {"flag": '"v1"'},
        },
        "nosubdir-pkg": {
            "no_subdir_hook_build": {"opt": '"x"'},
        },
    }
    jiter_overrides = filter_spoke_overrides_for_testing(mixed_v1, spoke_hooks, "jiter")
    env.expect.that_dict(jiter_overrides).contains_exactly({
        "*": {"maturin_build": {"build_env": '{"RUSTFLAGS": "-C target-cpu=native"}'}},
        "jiter": {"maturin_build": {"cargo_lock": '"@@//cargo:jiter.lock"', "copts": '["-O2"]'}},
    })
    crypto_overrides = filter_spoke_overrides_for_testing(mixed_v1, spoke_hooks, "cryptography")
    env.expect.that_dict(crypto_overrides).contains_exactly({
        "*": {"maturin_build": {"build_env": '{"RUSTFLAGS": "-C target-cpu=native"}'}},
        "cryptography@43.0.0": {"setuptools_rust_build": {"cargo_lock": '"@@//cargo:crypto.lock"'}},
    })

    # 3. spoke_hook_backend_subdirs supports both explicit subdirs and legacy cargo backends.
    backend_subdirs = spoke_hook_backend_subdirs(hooks, hook_subdirs)
    env.expect.that_dict(backend_subdirs).contains_exactly({
        "maturin_build": "_cargo",
        "setuptools_rust_build": "_cargo",
        "custom_subdir_build": "_custom",
    })
    env.expect.that_dict(spoke_hook_backend_subdirs({"maturin_build": True}, {})).contains_exactly({
        "maturin_build": "_cargo",
    })

    # 4. slim_member_lock precomputes version-free hook_subdirs invariant across override flag edits,
    #    excludes version mismatches, extras, no-sdist, and unresolved sdist entries, and
    #    hook_subdir_build points at @ws__pkg_<name>//<subdir>:pkg.
    specific_overrides_v1 = {
        "jiter": {"maturin_build": {"cargo_lock": '"@@//cargo:jiter.lock"', "copts": '["-O2"]'}},
        "cryptography@43.0.0": {"setuptools_rust_build": {"cargo_lock": '"@@//cargo:crypto.lock"'}},
        "other@2.0.0": {"maturin_build": {"cargo_lock": '"@@//cargo:other.lock"'}},
        "nosdist": {"maturin_build": {"cargo_lock": '"@@//cargo:nosdist.lock"'}},
        "unresolved-sdist": {"maturin_build": {"cargo_lock": '"@@//cargo:unresolved.lock"'}},
    }
    specific_overrides_v2 = dict(specific_overrides_v1)
    specific_overrides_v2["jiter"] = {"maturin_build": {"cargo_lock": '"@@//cargo:jiter_new.lock"', "copts": '["-O3"]'}}

    member_lock = {
        "pins": {
            "jiter": "jiter@0.5.0",
            "jiter[extra]": "jiter[extra]@0.5.0",
            "cryptography": "cryptography@43.0.0",
            "other": "other@1.0.0",
            "nosdist": "nosdist@1.0.0",
            "unresolved-sdist": "unresolved-sdist@1.0.0",
        },
        "packages": {
            "jiter@0.5.0": {"sdist_file": {"key": "s1"}},
            "jiter[extra]@0.5.0": {"sdist_file": {"key": "s1"}},
            "cryptography@43.0.0": {"sdist_file": {"key": "s2"}},
            "other@1.0.0": {"sdist_file": {"key": "s3"}},
            "nosdist@1.0.0": {},
            "unresolved-sdist@1.0.0": {"sdist_file": {"key": "missing_key"}},
        },
    }
    rmap = {
        "s1": "@pypi_jiter_0_5_0_tar_gz//file:jiter-0.5.0.tar.gz",
        "s2": "@pypi_cryptography_43_0_0_tar_gz//file:cryptography-43.0.0.tar.gz",
        "s3": "@pypi_other_1_0_0_tar_gz//file:other-1.0.0.tar.gz",
    }
    slim_v1 = slim_member_lock(
        member_lock,
        member_lock["packages"],
        ws_overrides = specific_overrides_v1,
        spoke_hook_subdirs = backend_subdirs,
        merged_repo_map = rmap,
    )
    slim_v2 = slim_member_lock(
        member_lock,
        member_lock["packages"],
        ws_overrides = specific_overrides_v2,
        spoke_hook_subdirs = backend_subdirs,
        merged_repo_map = rmap,
    )
    env.expect.that_str(json.encode(slim_v2)).equals(json.encode(slim_v1))
    env.expect.that_collection(slim_v1["packages"]["jiter"].get("hook_subdirs", [])).contains_exactly(["_cargo"])
    env.expect.that_collection(slim_v1["packages"]["cryptography"].get("hook_subdirs", [])).contains_exactly(["_cargo"])
    env.expect.that_bool("hook_subdirs" in slim_v1["packages"]["jiter[extra]"]).equals(False)
    env.expect.that_bool("hook_subdirs" in slim_v1["packages"]["other"]).equals(False)
    env.expect.that_bool("hook_subdirs" in slim_v1["packages"]["nosdist"]).equals(False)
    env.expect.that_bool("hook_subdirs" in slim_v1["packages"]["unresolved-sdist"]).equals(False)
    env.expect.that_bool("sdist_file" in slim_v1["packages"]["unresolved-sdist"]).equals(False)

    grouped_pins = {
        "jiter": {"base_target": {"": "jiter"}, "extras": {}},
        "cryptography": {"base_target": {"": "cryptography"}, "extras": {}},
        "other": {"base_target": {"": "other"}, "extras": {}},
    }
    cargo = hook_subdir_build(grouped_pins, slim_v1["packages"], "ws", subdir = "_cargo")
    env.expect.that_bool(cargo != None).equals(True)
    env.expect.that_str(cargo.build).contains('actual = "@ws__pkg_jiter//_cargo:pkg"')
    env.expect.that_str(cargo.build).contains('actual = "@ws__pkg_cryptography//_cargo:pkg"')
    env.expect.that_bool("ws__pkg_other" in cargo.build).equals(False)

    # 5. Fallback hook packages_info filters strictly to packages matched by fallback_overrides
    #    so bumping an unrelated package leaves @<ws>__state inputs byte-identical.
    fb_overrides = {"nosubdir-pkg": {"no_subdir_hook_build": {"opt": '"x"'}}}
    fb_pkgs_v1 = {
        "nosubdir-pkg@1.0.0": {"sdist_file": {"key": "s1"}},
        "unrelated@1.0.0": {"sdist_file": {"key": "s2"}},
    }
    fb_pkgs_v2 = {
        "nosubdir-pkg@1.0.0": {"sdist_file": {"key": "s1"}},
        "unrelated@2.0.0": {"sdist_file": {"key": "s2"}},
    }
    fb_info_v1 = fallback_hook_packages_info_for_testing("ws", fb_pkgs_v1, assign_fork_slots(fb_pkgs_v1), fb_overrides, merged_repo_map = rmap)
    fb_info_v2 = fallback_hook_packages_info_for_testing("ws", fb_pkgs_v2, assign_fork_slots(fb_pkgs_v2), fb_overrides, merged_repo_map = rmap)
    env.expect.that_collection(fb_info_v1.keys()).contains_exactly(["nosubdir-pkg"])
    env.expect.that_str(json.encode(fb_info_v2)).equals(json.encode(fb_info_v1))

def _test_filter_and_slim_repo_overrides(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_filter_and_slim_repo_overrides_impl)

def _resolution_marker_collision_subject_impl(_ctx):
    exprs = {}
    record_resolution_marker(exprs, "res_deadbeef", "sys_platform == 'linux'")
    record_resolution_marker(exprs, "res_deadbeef", "sys_platform == 'linux'")
    record_resolution_marker(exprs, "res_deadbeef", "sys_platform == 'darwin'")
    return []

_resolution_marker_collision_subject = rule(implementation = _resolution_marker_collision_subject_impl)

def _test_resolution_marker_collision_fails_impl(env, target):
    env.expect.that_target(target).failures().contains_predicate(
        matching.contains("Resolution marker constraint name collision for 'res_deadbeef'"),
    )

def _test_resolution_marker_collision_fails(name):
    util.helper_target(_resolution_marker_collision_subject, name = name + "_subject")
    analysis_test(
        name = name,
        target = name + "_subject",
        impl = _test_resolution_marker_collision_fails_impl,
        expect_failure = True,
    )

def lock_repo_creation_test_suite(name):
    test_suite(
        name = name,
        tests = [
            _test_remote_file_dedup_key_and_repo_name,
            _test_assign_fork_slots_and_sdist_repo_name,
            _test_merge_workspace_locks_marker_deps,
            _test_known_packages_from_lock,
            _test_lock_contract_and_helpers,
            _test_lock_contract_rejects_empty_workspace_repo,
            _test_spoke_payload_passthrough_and_isolation,
            _test_filter_and_slim_repo_overrides,
            _test_resolution_marker_collision_fails,
        ],
    )
