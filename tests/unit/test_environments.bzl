"""Unit tests for `pycross.environment()` collection, resolution, and artifact planning."""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:truth.bzl", "matching")
load("@rules_testing//lib:util.bzl", "util")

# buildifier: disable=bzl-visibility
load(
    "//pycross/private:environments.bzl",
    "collect_environments",
    "format_environments",
    "resolve_workspace_environments",
)

# buildifier: disable=bzl-visibility
load("//pycross/private:lock_contract.bzl", "PRUNED_SDIST_SENTINEL", "PRUNED_WHEEL_SENTINEL")

# buildifier: disable=bzl-visibility
load(
    "//pycross/private:lock_repo_creation.bzl",
    "plan_environment_artifacts_for_testing",
    "resolve_sdist_build_tools_repo_for_testing",
)

# buildifier: disable=bzl-visibility
load("//pycross/private:repo_slots.bzl", "assign_fork_slots")

# buildifier: disable=bzl-visibility
load("//pycross/private:spoke_repo.bzl", "build_spoke_payloads", "render_spoke_build")

def _subject(name):
    util.helper_target(native.filegroup, name = name + "_subject")

def _env_tag(**kwargs):
    fields = dict(
        name = "",
        os = "linux",
        cpu = "x86_64",
        python_versions = ["3.12"],
        libc = "",
        glibc_version = "",
        musl_version = "",
        macos_version = "",
        freethreaded = "no",
        implementation = "cpython",
    )
    fields.update(kwargs)
    return struct(**fields)

def _mod(name = "root", is_root = True, envs = ()):
    return struct(
        name = name,
        is_root = is_root,
        tags = struct(environment = list(envs)),
    )

def _whl(filename):
    return {"name": filename, "sha256": "deadbeef", "urls": ["https://example.invalid/" + filename]}

def _sdist(filename):
    return {"name": filename, "sha256": "cafebabe", "urls": ["https://example.invalid/" + filename]}

def _cand(filename, key = None, label = None):
    ref = {"label": label} if label != None else ({"key": key} if key != None else {})
    return {"filename": filename, "file_reference": ref}

def _fail_probe_impl(ctx):
    case = ctx.attr.case
    if case == "star_name":
        collect_environments([_mod(envs = [_env_tag(name = "*")])])
    elif case == "ws_name":
        collect_environments([_mod(envs = [_env_tag(name = " linux ")])])
    elif case == "dup_name":
        collect_environments([_mod(envs = [_env_tag(name = "linux"), _env_tag(name = "linux")])])
    elif case == "os_alias":
        collect_environments([_mod(envs = [_env_tag(os = "darwin")])])
    elif case == "cpu_alias":
        collect_environments([_mod(envs = [_env_tag(cpu = "arm64")])])
    elif case == "empty_py":
        collect_environments([_mod(envs = [_env_tag(python_versions = [])])])
    elif case == "bad_py_zero":
        collect_environments([_mod(envs = [_env_tag(python_versions = ["03.12"])])])
    elif case == "bad_py_patch_zero":
        collect_environments([_mod(envs = [_env_tag(python_versions = ["3.12.01"])])])
    elif case == "bad_py_pre_zero":
        collect_environments([_mod(envs = [_env_tag(python_versions = ["3.12.01a1"])])])
    elif case == "bad_py_four_parts":
        collect_environments([_mod(envs = [_env_tag(python_versions = ["3.12.1.4"])])])
    elif case == "bad_py_dev":
        collect_environments([_mod(envs = [_env_tag(python_versions = ["3.12.0dev1"])])])
    elif case == "bad_py_post":
        collect_environments([_mod(envs = [_env_tag(python_versions = ["3.12.post1"])])])
    elif case == "bad_py_local":
        collect_environments([_mod(envs = [_env_tag(python_versions = ["3.12.0+local"])])])
    elif case == "ft_pypy":
        collect_environments([_mod(envs = [_env_tag(implementation = "pypy", freethreaded = "yes")])])
    elif case == "libc_on_osx":
        collect_environments([_mod(envs = [_env_tag(os = "osx", libc = "glibc")])])
    elif case == "macos_on_linux":
        collect_environments([_mod(envs = [_env_tag(os = "linux", macos_version = "15.0")])])
    elif case == "glibc_on_musl":
        collect_environments([_mod(envs = [_env_tag(libc = "musl", glibc_version = "2.28")])])
    elif case == "musl_on_glibc":
        collect_environments([_mod(envs = [_env_tag(libc = "glibc", musl_version = "1.2")])])
    elif case == "bad_glibc_major":
        collect_environments([_mod(envs = [_env_tag(glibc_version = "3.0")])])
    elif case == "glibc_leading_zero":
        collect_environments([_mod(envs = [_env_tag(glibc_version = "2.028")])])
    elif case == "macos_leading_zero":
        collect_environments([_mod(envs = [_env_tag(os = "osx", macos_version = "15.00")])])
    elif case == "default_glibc_bad":
        collect_environments([_mod(envs = [_env_tag()])], default_glibc = "bad")
    elif case == "unknown_env":
        root = collect_environments([_mod(envs = [_env_tag(name = "linux")])])
        resolve_workspace_environments("ws", ["mac"], root)
    elif case == "empty_env_entry":
        root = collect_environments([_mod(envs = [_env_tag(name = "linux")])])
        resolve_workspace_environments("ws", [""], root)
    elif case == "unknown_build_tools_repo":
        resolve_sdist_build_tools_repo_for_testing(
            "pkg@1.0",
            {"build_tools_repo": "missing_tools"},
            "ws",
            {"ws": [], "tools": []},
        )
    else:
        fail("unexpected test case: " + case)
    return []

_fail_probe = rule(
    implementation = _fail_probe_impl,
    attrs = {"case": attr.string(mandatory = True)},
)

def _expect_fail_test(name, case, substr):
    util.helper_target(_fail_probe, name = name + "_subject", case = case)
    analysis_test(
        name = name,
        target = name + "_subject",
        expect_failure = True,
        impl = lambda env, target: env.expect.that_target(target).failures().contains_predicate(
            matching.str_matches("*" + substr + "*"),
        ),
    )

def _test_collect_and_format_impl(env, _target):
    empty = collect_environments([_mod(is_root = False, envs = [_env_tag(name = "ignored")])])
    env.expect.that_dict(empty).contains_exactly({})
    env.expect.that_str(format_environments([])).equals("none")

    root = collect_environments(
        [
            _mod(is_root = False, envs = [_env_tag(name = "dep_only", os = "windows")]),
            _mod(envs = [
                _env_tag(name = "linux", python_versions = ["3.12", "3.14", "3.12", "3.15.0a3"]),
                _env_tag(os = "linux", cpu = "x86_64", python_versions = ["3.12"]),
                _env_tag(name = "musl", libc = "musl", freethreaded = "yes", python_versions = ["3.14"]),
                _env_tag(name = "mac", os = "osx", cpu = "aarch64", implementation = "pypy", python_versions = ["3.10"]),
                _env_tag(name = "win", os = "windows", cpu = "x86_64", python_versions = ["3.12"]),
            ]),
        ],
        default_glibc = "2.28",
        default_musl = "1.2",
        default_macos = "15.0",
    )
    env.expect.that_collection(root["by_name"].keys()).contains_exactly(["linux", "mac", "musl", "win"]).in_order()
    env.expect.that_int(len(root["all"])).equals(6)
    env.expect.that_int(len(root["by_name"]["linux"])).equals(3)
    env.expect.that_str(root["by_name"]["linux"][0]["libc"]).equals("glibc")
    env.expect.that_str(root["by_name"]["linux"][0]["glibc_version"]).equals("2.28")
    env.expect.that_str(root["by_name"]["win"][0]["libc"]).equals("")
    env.expect.that_str(root["by_name"]["mac"][0]["macos_version"]).equals("15.0")
    formatted = format_environments(root["all"])
    env.expect.that_str(formatted).contains("linux/x86_64 py3.12 glibc<=2.28")
    env.expect.that_str(formatted).contains("linux/x86_64 py3.15.0a3 glibc<=2.28")
    env.expect.that_str(formatted).contains("linux/x86_64 py3.14 musl<=1.2 freethreaded")
    env.expect.that_str(formatted).contains("osx/aarch64 py3.10 macos<=15.0 pypy")
    env.expect.that_str(formatted).contains("windows/x86_64 py3.12")

def _test_collect_and_format(name):
    _subject(name)
    analysis_test(name = name, target = name + "_subject", impl = _test_collect_and_format_impl)

def _test_resolve_workspace_impl(env, _target):
    env.expect.that_bool(resolve_workspace_environments("ws", ["*"], {}) == None).equals(True)

    root = collect_environments([
        _mod(envs = [
            _env_tag(name = "linux"),
            _env_tag(os = "osx", cpu = "aarch64"),
        ]),
    ])
    env.expect.that_int(len(resolve_workspace_environments("ws", ["*"], root))).equals(2)
    env.expect.that_int(len(resolve_workspace_environments("ws", ["linux"], root))).equals(1)
    env.expect.that_bool(resolve_workspace_environments("ws", [], root) == None).equals(True)

    # Non-root workspaces ignore their own list (including [] and unknown names) and inherit root's ["*"].
    env.expect.that_int(len(resolve_workspace_environments("dep", [], root, is_root = False, module_name = "dep_mod"))).equals(2)
    env.expect.that_int(len(resolve_workspace_environments("dep", ["unknown"], root, is_root = False, module_name = "dep_mod"))).equals(2)

    # rules_pycross's own pycross_internal_deps stays unfiltered only when non-root.
    env.expect.that_bool(
        resolve_workspace_environments("pycross_internal_deps", ["*"], root, is_root = False, module_name = "rules_pycross") == None,
    ).equals(True)
    env.expect.that_int(
        len(resolve_workspace_environments("pycross_internal_deps", ["*"], root, is_root = True, module_name = "rules_pycross")),
    ).equals(2)

def _test_resolve_workspace(name):
    _subject(name)
    analysis_test(name = name, target = name + "_subject", impl = _test_resolve_workspace_impl)

def _test_plan_artifacts_impl(env, _target):
    linux_228 = collect_environments([_mod(envs = [_env_tag(glibc_version = "2.28")])])["all"]
    linux_217 = collect_environments([_mod(envs = [_env_tag(glibc_version = "2.17")])])["all"]
    dual = collect_environments([_mod(envs = [_env_tag(glibc_version = "2.28"), _env_tag(os = "osx", cpu = "aarch64")])])["all"]

    env.expect.that_bool(plan_environment_artifacts_for_testing({}, {}, None) == None).equals(True)
    env.expect.that_bool(plan_environment_artifacts_for_testing({}, {}, []) == None).equals(True)

    remote_files = {
        "w217": _whl("pkg-1.0-cp312-cp312-manylinux_2_17_x86_64.whl"),
        "w228": _whl("pkg-1.0-cp312-cp312-manylinux_2_28_x86_64.whl"),
        "wmac": _whl("pkg-1.0-cp312-cp312-macosx_14_0_arm64.whl"),
        "wany": _whl("pkg-1.0-py3-none-any.whl"),
        "s_pkg": _sdist("pkg-1.0.tar.gz"),
        "s_shared": _sdist("shared-1.0.tar.gz"),
        "s_only": _sdist("only-1.0.tar.gz"),
        "s_bt": _sdist("bt-1.0.tar.gz"),
        "w_shared": _whl("shared-1.0-cp312-cp312-manylinux_2_28_x86_64.whl"),
        "w_loc_rem": _whl("loc-1.0-cp312-cp312-manylinux_2_17_x86_64.whl"),
        "s_loc": _sdist("loc-1.0.tar.gz"),
    }
    packages = {
        "pkg@1.0": {
            "wheel_candidates": [
                _cand("pkg-1.0-cp312-cp312-manylinux_2_17_x86_64.whl", key = "w217"),
                _cand("pkg-1.0-cp312-cp312-manylinux_2_28_x86_64.whl", key = "w228"),
                _cand("pkg-1.0-cp312-cp312-macosx_14_0_arm64.whl", key = "wmac"),
                _cand("pkg-1.0-py3-none-any.whl", key = "wany"),
            ],
            "sdist_file": {"key": "s_pkg"},
            "build_mode": "auto",
        },
        # Covered on linux_228, shares s_shared with shared@1.0~always.
        "shared@1.0": {
            "wheel_candidates": [_cand("shared-1.0-cp312-cp312-manylinux_2_28_x86_64.whl", key = "w_shared")],
            "sdist_file": {"key": "s_shared"},
            "build_mode": "auto",
        },
        "shared@1.0~always": {
            "wheel_candidates": [],
            "sdist_file": {"key": "s_shared"},
            "build_mode": "always",
        },
        # Unresolvable winner does not cover the sdist.
        "only@1.0": {
            "wheel_candidates": [_cand("only-1.0-cp312-cp312-manylinux_2_28_x86_64.whl", key = "missing")],
            "sdist_file": {"key": "s_only"},
            "build_mode": "auto",
        },
        # build_target keeps its raw sdist.
        "bt@1.0": {
            "wheel_candidates": [],
            "sdist_file": {"key": "s_bt"},
            "build_target": "//:custom_bt",
            "build_mode": "auto",
        },
        # Local higher-priority wheel wins over remote wheel and covers the sdist.
        "loc@1.0": {
            "wheel_candidates": [
                _cand("loc-1.0-cp312-cp312-manylinux_2_17_x86_64.whl", key = "w_loc_rem"),
                _cand("loc-1.0-cp312-cp312-manylinux_2_28_x86_64.whl", label = "//:loc.whl"),
            ],
            "sdist_file": {"key": "s_loc"},
            "build_mode": "auto",
        },
        # Extras proxies are ignored.
        "pkg[dev]@1.0": {"extras_proxy": True, "wheel_candidates": []},
    }

    cache = {}
    plan = plan_environment_artifacts_for_testing(packages, remote_files, linux_228, cache)
    env.expect.that_int(len(cache)).equals(1)
    env.expect.that_bool(("pkg@1.0", "pkg-1.0-cp312-cp312-manylinux_2_28_x86_64.whl") in plan.kept_wheels).equals(True)
    env.expect.that_bool(("pkg@1.0", "pkg-1.0-cp312-cp312-manylinux_2_17_x86_64.whl") in plan.kept_wheels).equals(False)
    env.expect.that_bool(("pkg@1.0", "pkg-1.0-py3-none-any.whl") in plan.kept_wheels).equals(False)
    env.expect.that_bool(("loc@1.0", "loc-1.0-cp312-cp312-manylinux_2_28_x86_64.whl") in plan.kept_wheels).equals(True)
    env.expect.that_bool(("loc@1.0", "loc-1.0-cp312-cp312-manylinux_2_17_x86_64.whl") in plan.kept_wheels).equals(False)
    env.expect.that_collection(plan.pruned_sdist_pkgs.keys()).contains_exactly(["pkg@1.0", "shared@1.0", "loc@1.0"])

    # Patch versions sharing X.Y reuse the same PEP 425 tag cache entry.
    linux_312_8 = collect_environments([_mod(envs = [_env_tag(python_versions = ["3.12.8"], glibc_version = "2.28")])])["all"]
    plan_environment_artifacts_for_testing({"pkg@1.0": packages["pkg@1.0"]}, remote_files, linux_312_8, cache)
    env.expect.that_int(len(cache)).equals(1)

    # Lower glibc_version selects manylinux_2_17 instead of manylinux_2_28.
    plan_217 = plan_environment_artifacts_for_testing({"pkg@1.0": packages["pkg@1.0"]}, remote_files, linux_217)
    env.expect.that_bool(("pkg@1.0", "pkg-1.0-cp312-cp312-manylinux_2_17_x86_64.whl") in plan_217.kept_wheels).equals(True)
    env.expect.that_bool(("pkg@1.0", "pkg-1.0-cp312-cp312-manylinux_2_28_x86_64.whl") in plan_217.kept_wheels).equals(False)

    # Partial multi-env coverage (shared has no mac wheel) retains the sdist.
    plan_dual = plan_environment_artifacts_for_testing(
        {"pkg@1.0": packages["pkg@1.0"], "shared@1.0": packages["shared@1.0"]},
        remote_files,
        dual,
        cache,
    )
    env.expect.that_int(len(cache)).equals(2)
    env.expect.that_collection(plan_dual.pruned_sdist_pkgs.keys()).contains_exactly(["pkg@1.0"])

def _test_plan_artifacts(name):
    _subject(name)
    analysis_test(name = name, target = name + "_subject", impl = _test_plan_artifacts_impl)

def _test_resolve_sdist_build_tools_repo_impl(env, _target):
    known = {"ws": [], "tools": []}
    env.expect.that_str(resolve_sdist_build_tools_repo_for_testing("pkg@1.0", {}, "ws", known)).equals("ws__build")
    env.expect.that_str(
        resolve_sdist_build_tools_repo_for_testing("pkg@1.0", {"build_tools_repo": "tools"}, "ws", known),
    ).equals("tools")

def _test_resolve_sdist_build_tools_repo(name):
    _subject(name)
    analysis_test(name = name, target = name + "_subject", impl = _test_resolve_sdist_build_tools_repo_impl)

def _test_spoke_per_entry_pruned_sentinels_impl(env, _target):
    w_lin = "pkg-1.0-cp312-cp312-manylinux_2_28_x86_64.whl"
    w_mac = "pkg-1.0-cp312-cp312-macosx_14_0_arm64.whl"
    w_only = "only-1.0-py3-none-any.whl"
    merged_packages = {
        "pkg@1.0": {
            "name": "pkg",
            "version": "1.0",
            "wheel_candidates": [_cand(w_lin, key = "k_lin"), _cand(w_mac, key = "k_mac")],
            "sdist_file": {"key": "k_sdist"},
            "build_mode": "auto",
            "marker_dependencies": [],
        },
        "only@1.0": {
            "name": "only",
            "version": "1.0",
            "wheel_candidates": [_cand(w_only, key = "k_only")],
            "sdist_file": {"key": "k_only_sdist"},
            "build_mode": "auto",
            "marker_dependencies": [],
        },
    }
    merged_repo_map = {
        "k_lin": "@w_pkg_lin//:wheel",
        "k_mac": PRUNED_WHEEL_SENTINEL,
        "k_sdist": "@s_pkg_1_0//file:pkg-1.0.tar.gz",
        "k_only": "@w_only_any//:wheel",
        "k_only_sdist": "@s_only_1_0//file:only-1.0.tar.gz",
    }
    wheel_target_map = {
        ("pkg@1.0", w_lin): "@w_pkg_lin//:wheel",
        ("pkg@1.0", w_mac): PRUNED_WHEEL_SENTINEL,
        ("only@1.0", w_only): "@w_only_any//:wheel",
    }
    sdist_repo_map = {"pkg@1.0": PRUNED_SDIST_SENTINEL, "only@1.0": PRUNED_SDIST_SENTINEL}
    root_info = {"workspace": "ws", "declared": "[linux/x86_64 py3.12 glibc<=2.28]", "is_root": True}
    spokes = build_spoke_payloads(
        "ws",
        "ws__state",
        merged_packages,
        merged_repo_map,
        sdist_repo_map,
        assign_fork_slots(merged_packages),
        wheel_target_map = wheel_target_map,
        pruned_env_info = root_info,
    )
    rendered = render_spoke_build(spokes["pkg"].payload)
    env.expect.that_str(rendered).contains('load("@rules_pycross//pycross/private:pruned.bzl", "pycross_pruned_artifact")')
    env.expect.that_str(rendered).contains('name = "_pruned_wheel"')
    env.expect.that_str(rendered).contains('name = "_pruned_sdist"')
    env.expect.that_str(rendered).contains('package = "pkg@1.0"')
    env.expect.that_str(rendered).contains('workspace = "ws"')
    env.expect.that_str(rendered).contains('declared = "[linux/x86_64 py3.12 glibc<=2.28]"')
    env.expect.that_str(rendered).contains('tags = ["manual"]')
    env.expect.that_bool("is_root" in rendered).equals(False)
    env.expect.that_str(rendered).contains("@w_pkg_lin//:install")
    env.expect.that_str(rendered).contains("@s_pkg_1_0//file:pkg-1.0.tar.gz")
    env.expect.that_str(rendered).contains(":_pruned_wheel")
    env.expect.that_str(rendered).contains(":_pruned_sdist")
    env.expect.that_bool(PRUNED_WHEEL_SENTINEL in rendered).equals(False)
    env.expect.that_bool(PRUNED_SDIST_SENTINEL in rendered).equals(False)
    env.expect.that_str(rendered).contains(w_mac)

    # Single universal py3 wheels never use an sdist fallback, so their spokes
    # omit pruned_env and never load pruned.bzl while keeping the raw :sdist alias.
    env.expect.that_bool("pruned_env" in spokes["only"].payload).equals(False)
    only_rendered = render_spoke_build(spokes["only"].payload)
    env.expect.that_str(only_rendered).contains("@s_only_1_0//file:only-1.0.tar.gz")
    env.expect.that_bool("pruned.bzl" in only_rendered).equals(False)
    env.expect.that_bool("pycross_pruned_artifact" in only_rendered).equals(False)
    env.expect.that_bool(PRUNED_SDIST_SENTINEL in only_rendered).equals(False)

    # Dependency-module spokes record is_root = False on emitted sentinels.
    dep_spokes = build_spoke_payloads(
        "dep_ws",
        "dep_ws__state",
        {"pkg@1.0": merged_packages["pkg@1.0"]},
        merged_repo_map,
        sdist_repo_map,
        assign_fork_slots({"pkg@1.0": merged_packages["pkg@1.0"]}),
        wheel_target_map = wheel_target_map,
        pruned_env_info = {"workspace": "dep_ws", "declared": "[linux/x86_64 py3.12 glibc<=2.28]", "is_root": False},
    )
    env.expect.that_str(render_spoke_build(dep_spokes["pkg"].payload)).contains("is_root = False")

def _test_spoke_per_entry_pruned_sentinels(name):
    _subject(name)
    analysis_test(name = name, target = name + "_subject", impl = _test_spoke_per_entry_pruned_sentinels_impl)

def environments_test_suite(name):
    """Register unit tests for `pycross.environment()` helpers and planning.

    Args:
        name: Name of the generated `test_suite` target.
    """
    fail_cases = [
        ("star_name", "cannot be '*'"),
        ("ws_name", "whitespace"),
        ("dup_name", "duplicate environment name"),
        ("os_alias", '"osx"'),
        ("cpu_alias", '"aarch64"'),
        ("empty_py", "non-empty"),
        ("bad_py_zero", "invalid python_versions"),
        ("bad_py_patch_zero", "invalid python_versions"),
        ("bad_py_pre_zero", "invalid python_versions"),
        ("bad_py_four_parts", "invalid python_versions"),
        ("bad_py_dev", "invalid python_versions"),
        ("bad_py_post", "invalid python_versions"),
        ("bad_py_local", "invalid python_versions"),
        ("ft_pypy", "freethreaded = 'yes'"),
        ("libc_on_osx", "only valid when os = 'linux'"),
        ("macos_on_linux", "only valid when os = 'osx'"),
        ("glibc_on_musl", "only valid when libc = 'glibc'"),
        ("musl_on_glibc", "only valid when libc = 'musl'"),
        ("bad_glibc_major", "invalid glibc_version"),
        ("glibc_leading_zero", "invalid glibc_version"),
        ("macos_leading_zero", "invalid macos_version"),
        ("default_glibc_bad", "pycross.configure_toolchains()"),
        ("unknown_env", "unknown environment 'mac'"),
        ("empty_env_entry", "cannot be empty"),
        ("unknown_build_tools_repo", "build_tools_repo = 'missing_tools'"),
    ]
    test_suite(
        name = name + "_core",
        tests = [
            _test_collect_and_format,
            _test_resolve_workspace,
            _test_plan_artifacts,
            _test_resolve_sdist_build_tools_repo,
            _test_spoke_per_entry_pruned_sentinels,
        ],
    )
    fail_targets = []
    for case, substr in fail_cases:
        tname = name + "_fail_" + case
        _expect_fail_test(tname, case, substr)
        fail_targets.append(tname)
    native.test_suite(
        name = name,
        tests = [name + "_core"] + fail_targets,
    )
