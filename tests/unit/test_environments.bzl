"""Tests for workspace environment pruning (<fmt>.environment)."""

load("@pypackaging.bzl", "pypackaging")
load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:truth.bzl", "matching")
load("@rules_testing//lib:util.bzl", "util")

# buildifier: disable=bzl-visibility
load("//pycross/private:format_extension.bzl", "collect_environment_tags_for_testing")

# buildifier: disable=bzl-visibility
load("//pycross/private:lock_resolver.bzl", "resolve", "resolve_workspace")

# buildifier: disable=bzl-visibility
load("//pycross/private:pep508_marker_values.bzl", "build_marker_environment", "prepare_markers")

# buildifier: disable=bzl-visibility
load("//pycross/private:pin_resolver.bzl", "resolve_pin_rules")

# buildifier: disable=bzl-visibility
load("//pycross/private:state_repo.bzl", "slim_member_lock")

# buildifier: disable=bzl-visibility
load("//pycross/private:util.bzl", "pin_target_keys")

# buildifier: disable=bzl-visibility
load("//pycross/private:variant_util.bzl", "fold_variant_marker")

# buildifier: disable=bzl-visibility
load("//pycross/private/thin_repo:availability.bzl", "emit_maybe_alias")

# buildifier: disable=bzl-visibility
load("//pycross/private/thin_repo:common.bzl", "EMPTY_LIBRARY_TARGET", "NO_MATCH_ERROR_TARGET", "effective_base_pin")

# buildifier: disable=bzl-visibility
load("//pycross/private/thin_repo:metadata.bzl", "requirements_bzl")

# buildifier: disable=bzl-visibility
load("//pycross/private/thin_repo:modules_mapping_deps.bzl", "modules_mapping_deps")

# buildifier: disable=bzl-visibility
load("//pycross/private/thin_repo:selects.bzl", "compile_pin_plan", "target_select")

def _subject(name):
    util.helper_target(native.filegroup, name = name + "_subject")

def _env_tag(**kwargs):
    fields = dict(
        workspace = "",
        os = "linux",
        cpu = "x86_64",
        python_versions = ["3.12"],
        libc = "",
        glibc_version = "",
        musl_version = "",
        macos_version = "",
        freethreaded = False,
        implementation = "cpython",
    )
    fields.update(kwargs)
    return struct(**fields)

def _whl(filename, sha = "deadbeef"):
    return {
        "name": filename,
        "sha256": sha,
        "urls": ["https://example.invalid/" + filename],
    }

def _sdist(filename, sha = "cafebabe"):
    return {
        "name": filename,
        "sha256": sha,
        "urls": ["https://example.invalid/" + filename],
    }

_LINUX_312 = {
    "os": "linux",
    "cpu": "x86_64",
    "python_version": "3.12",
    "libc": "glibc",
    "glibc_version": "2.28",
}

_LINUX_314 = {
    "os": "linux",
    "cpu": "x86_64",
    "python_version": "3.14",
    "libc": "glibc",
    "glibc_version": "2.28",
}

_OSX_312 = {
    "os": "osx",
    "cpu": "aarch64",
    "python_version": "3.12",
    "macos_version": "15.0",
}

def _test_wheel_and_sdist_pruning_impl(env, _target):
    lock = {
        "pins": {
            "multi": "multi@1.0",
            "oldonly": "oldonly@1.0",
            "univ": "univ@1.0",
            "sdistonly": "sdistonly@1.0",
            "forced": "forced@1.0",
        },
        "packages": {
            "multi@1.0": {
                "name": "multi",
                "version": "1.0",
                "dependencies": [],
                "files": [
                    _whl("multi-1.0-cp312-cp312-manylinux_2_17_x86_64.whl", "a1"),
                    _whl("multi-1.0-cp312-cp312-manylinux_2_28_x86_64.whl", "a2"),
                    _whl("multi-1.0-cp312-cp312-manylinux_2_34_x86_64.whl", "a3"),
                    _whl("multi-1.0-cp312-cp312t-manylinux_2_28_x86_64.whl", "a4"),
                    _whl("multi-1.0-cp312-cp312-musllinux_1_2_x86_64.whl", "a5"),
                    _whl("multi-1.0-cp312-cp312-macosx_15_0_arm64.whl", "a6"),
                    _whl("multi-1.0-cp312-cp312-win_amd64.whl", "a7"),
                    _sdist("multi-1.0.tar.gz", "s1"),
                ],
            },
            "oldonly@1.0": {
                "name": "oldonly",
                "version": "1.0",
                "dependencies": [],
                "files": [
                    _whl("oldonly-1.0-cp312-cp312-manylinux_2_17_x86_64.whl", "b1"),
                    _sdist("oldonly-1.0.tar.gz", "s2"),
                ],
            },
            "univ@1.0": {
                "name": "univ",
                "version": "1.0",
                "dependencies": [],
                "files": [
                    _whl("univ-1.0-py3-none-any.whl", "c1"),
                    _sdist("univ-1.0.tar.gz", "s3"),
                ],
            },
            "sdistonly@1.0": {
                "name": "sdistonly",
                "version": "1.0",
                "dependencies": [],
                "files": [_sdist("sdistonly-1.0.tar.gz", "s4")],
            },
            "forced@1.0": {
                "name": "forced",
                "version": "1.0",
                "dependencies": [],
                "files": [
                    _whl("forced-1.0-cp312-cp312-manylinux_2_28_x86_64.whl", "d1"),
                    _sdist("forced-1.0.tar.gz", "s5"),
                ],
            },
        },
    }
    annotations = {"forced": {"build_mode": "always"}}

    # Unset environments keeps everything untouched.
    unfiltered = resolve(lock, annotations_data = annotations)
    env.expect.that_int(len(unfiltered.packages["multi@1.0"]["wheel_candidates"])).equals(7)
    env.expect.that_str(unfiltered.packages["multi@1.0"]["build_mode"]).equals("auto")

    # Single Linux glibc 2.28 env picks manylinux_2_28, retains manylinux_2_17 when sole match,
    # flips covered packages to build_mode = "never", and keeps sdistonly / build_mode = "always".
    # Also verify wheel_rules targeting a pruned wheel still validate cleanly before pruning.
    win_rule = {
        "id": "r0",
        "package": "multi",
        "match": "*win_amd64*",
        "exclude_globs": ["*.pdb"],
    }
    linux = resolve(
        lock,
        annotations_data = annotations,
        wheel_rules = [win_rule],
        environments = [_LINUX_312],
    )
    env.expect.that_collection([
        c["filename"]
        for c in linux.packages["multi@1.0"]["wheel_candidates"]
    ]).contains_exactly(["multi-1.0-cp312-cp312-manylinux_2_28_x86_64.whl"])
    env.expect.that_str(linux.packages["multi@1.0"]["build_mode"]).equals("never")
    env.expect.that_collection([
        c["filename"]
        for c in linux.packages["oldonly@1.0"]["wheel_candidates"]
    ]).contains_exactly(["oldonly-1.0-cp312-cp312-manylinux_2_17_x86_64.whl"])
    env.expect.that_str(linux.packages["oldonly@1.0"]["build_mode"]).equals("never")
    env.expect.that_str(linux.packages["univ@1.0"]["build_mode"]).equals("never")
    env.expect.that_str(linux.packages["sdistonly@1.0"]["build_mode"]).equals("auto")
    env.expect.that_str(linux.packages["forced@1.0"]["build_mode"]).equals("always")
    env.expect.that_int(len(linux.packages["forced@1.0"]["wheel_candidates"])).equals(0)

    # Pruned wheel files are omitted from remote_files.
    remote_wheel_names = sorted([f["name"] for f in linux.remote_files.values() if f["name"].endswith(".whl")])
    env.expect.that_collection(remote_wheel_names).contains_exactly([
        "multi-1.0-cp312-cp312-manylinux_2_28_x86_64.whl",
        "oldonly-1.0-cp312-cp312-manylinux_2_17_x86_64.whl",
        "univ-1.0-py3-none-any.whl",
    ])

    # Dual env (Linux + macOS): oldonly lacks macOS wheel so it keeps build_mode = "auto";
    # multi has both wheels so it flips to "never".
    dual = resolve(lock, annotations_data = annotations, environments = [_LINUX_312, _OSX_312])
    env.expect.that_collection([
        c["filename"]
        for c in dual.packages["multi@1.0"]["wheel_candidates"]
    ]).contains_exactly([
        "multi-1.0-cp312-cp312-manylinux_2_28_x86_64.whl",
        "multi-1.0-cp312-cp312-macosx_15_0_arm64.whl",
    ])
    env.expect.that_str(dual.packages["multi@1.0"]["build_mode"]).equals("never")
    env.expect.that_str(dual.packages["oldonly@1.0"]["build_mode"]).equals("auto")

    # Local wheel participates in pruning and wins when preferred.
    local_res = resolve(
        lock,
        annotations_data = annotations,
        local_wheels = {"oldonly-1.0-cp312-cp312-manylinux_2_28_x86_64.whl": "@//third_party:oldonly.whl"},
        environments = [_LINUX_312],
    )
    env.expect.that_collection([
        c["filename"]
        for c in local_res.packages["oldonly@1.0"]["wheel_candidates"]
    ]).contains_exactly(["oldonly-1.0-cp312-cp312-manylinux_2_28_x86_64.whl"])

    # musl and freethreaded select their dedicated wheels.
    musl_ft = resolve(
        lock,
        annotations_data = annotations,
        environments = [
            {"os": "linux", "cpu": "x86_64", "python_version": "3.12", "libc": "musl", "musl_version": "1.2"},
            dict(_LINUX_312, freethreaded = True),
        ],
    )
    env.expect.that_collection([
        c["filename"]
        for c in musl_ft.packages["multi@1.0"]["wheel_candidates"]
    ]).contains_exactly([
        "multi-1.0-cp312-cp312-musllinux_1_2_x86_64.whl",
        "multi-1.0-cp312-cp312t-manylinux_2_28_x86_64.whl",
    ])

    # Unmarked wheel-only package with all wheels pruned sets wheel_unavailable,
    # keeping :maybe -> //:_empty_library, all_requirements -> :maybe, and
    # skipping the unavailable spoke from modules_mapping_deps.
    unavail_lock = {
        "pins": {"winonly": "winonly@1.0"},
        "packages": {
            "winonly@1.0": {
                "name": "winonly",
                "version": "1.0",
                "dependencies": [],
                "files": [_whl("winonly-1.0-cp312-cp312-win_amd64.whl", "w1")],
            },
        },
    }
    unavail_res = resolve(unavail_lock, environments = [_LINUX_312])
    env.expect.that_collection(unavail_res.packages["winonly@1.0"]["wheel_candidates"]).contains_exactly([])
    env.expect.that_bool(bool(unavail_res.packages["winonly@1.0"].get("wheel_unavailable"))).equals(True)
    unavail_slim = slim_member_lock(
        {"pins": unavail_res.pins, "packages": unavail_res.packages},
        unavail_res.packages,
        fork_slots = {"winonly@1.0": ""},
    )
    env.expect.that_bool(bool(unavail_slim["packages"]["winonly"].get("wheel_unavailable"))).equals(True)
    env.expect.that_bool(bool(unavail_slim["packages"]["winonly"].get("wheel_platform_specific"))).equals(True)
    u_plan = compile_pin_plan(unavail_slim["pins"]["winonly"], {}, {})
    u_maybe_lines = []
    emit_maybe_alias(
        u_maybe_lines,
        "maybe",
        ":pkg",
        u_plan,
        ["winonly"],
        "ws",
        packages = unavail_slim["packages"],
    )
    u_maybe_text = "\n".join(u_maybe_lines)
    env.expect.that_str(u_maybe_text).contains(EMPTY_LIBRARY_TARGET)
    env.expect.that_bool("wheel_available" not in u_maybe_text).equals(True)
    u_reqs = requirements_bzl(struct(name = "repo"), {"winonly": u_plan}, unavail_slim["packages"])
    env.expect.that_str(u_reqs).contains("@@repo//winonly:maybe")
    u_mm = modules_mapping_deps({"winonly": u_plan}, unavail_slim["packages"], "ws")
    env.expect.that_collection(u_mm.maybe_mapping_targets.keys()).contains_exactly([])
    env.expect.that_bool("winonly" not in "\n".join(u_mm.deps_lines)).equals(True)

def _test_wheel_and_sdist_pruning(name):
    _subject(name)
    analysis_test(name = name, target = name + "_subject", impl = _test_wheel_and_sdist_pruning_impl)

def _test_marker_and_pin_pruning_impl(env, _target):
    deps = [
        ("win", "sys_platform == 'win32'"),
        ("old_py", "python_full_version < '3.14'"),
        ("not_314_wild", "python_full_version != '3.14.*'"),
        ("is_314_wild", "python_full_version == '3.14.*'"),
        ("is_313_exact", "python_full_version == '3.13.5'"),
        ("patch_ge", "python_full_version >= '3.14.2'"),
        ("patch_eq", "python_full_version == '3.14.2'"),
        ("patch_ne", "python_full_version != '3.14.2'"),
        ("compat_314_0", "python_full_version ~= '3.14.0'"),
        ("compat_314_1_0", "python_full_version ~= '3.14.1.0'"),
        ("compat_313_1_0", "python_full_version ~= '3.13.1.0'"),
        ("ge_local", "python_full_version >= '3.14.1+local'"),
        ("kernel", "platform_release == '6.8'"),
        ("win_and_var", "sys_platform == 'win32' and extra == '__variant_extra_app_gpu'"),
        ("linux_and_var", "sys_platform == 'linux' and extra == '__variant_extra_app_gpu'"),
        ("linux_or_kernel", "sys_platform == 'win32' or platform_release == '6.8'"),
    ]
    packages = {
        "root@1.0": {
            "name": "root",
            "version": "1.0",
            "files": [_whl("root-1.0-py3-none-any.whl")],
            "dependencies": [
                {"name": d, "version": "1.0", "marker": m}
                for d, m in deps
            ],
        },
        "root[feat]@1.0": {
            "name": "root",
            "version": "1.0",
            "files": [],
            "dependencies": [
                {"name": "root", "version": "1.0", "marker": ""},
                {"name": "win", "version": "1.0", "marker": "extra == 'feat' and sys_platform == 'win32'"},
                {"name": "is_314_wild", "version": "1.0", "marker": "extra == 'feat' and sys_platform == 'linux'"},
                {"name": "old_py", "version": "1.0", "marker": "extra == 'other'"},
            ],
        },
        "pywin@1.0": {"name": "pywin", "version": "1.0", "files": [_sdist("pywin-1.0.tar.gz")], "dependencies": []},
        "torch@2.0~cu": {"name": "torch", "version": "2.0", "files": [_whl("torch-2.0-py3-none-any.whl")], "dependencies": []},
        "torch@2.0~cpu": {"name": "torch", "version": "2.0", "files": [_whl("torch-2.0-py3-none-any.whl")], "dependencies": []},
    }
    for d, _ in deps:
        packages[d + "@1.0"] = {"name": d, "version": "1.0", "files": [_whl(d + "-1.0-py3-none-any.whl")], "dependencies": []}

    lock = {
        "pins": {
            "root": "root@1.0",
            "root[feat]": "root[feat]@1.0",
            "pywin": [{"target": "pywin@1.0", "marker": "sys_platform == 'win32'"}],
            "torch": [
                {"target": "torch@2.0~cu", "variant": "extra_app_cu", "marker": "sys_platform == 'linux'"},
                {"target": "torch@2.0~cpu", "variant": "extra_app_cpu", "marker": "sys_platform == 'win32'"},
            ],
        },
        "packages": packages,
        "env_packages": {
            "root@1.0": "",
            "pywin@1.0": "sys_platform == 'win32'",
        },
    }

    # Minor-only 3.14: prunes definitely-false markers, keeps patch-specific & unknown-field ones.
    res_minor = resolve(lock, environments = [_LINUX_314])
    kept_deps = [md["key"] for md in res_minor.packages["root@1.0"]["marker_dependencies"]]
    env.expect.that_collection(kept_deps).contains_exactly([
        "is_314_wild@1.0",
        "patch_ge@1.0",
        "patch_eq@1.0",
        "patch_ne@1.0",
        "compat_314_0@1.0",
        "compat_314_1_0@1.0",
        "ge_local@1.0",
        "kernel@1.0",
        "linux_and_var@1.0",
        "linux_or_kernel@1.0",
    ])
    kept_extra_deps = [md["key"] for md in res_minor.packages["root[feat]@1.0"]["marker_dependencies"]]
    env.expect.that_collection(kept_extra_deps).contains_exactly([
        "root@1.0",
        "is_314_wild@1.0",
    ])

    # Exact 3.14.1: evaluates patch comparisons strictly.
    res_exact = resolve(lock, environments = [dict(_LINUX_314, python_version = "3.14.1")])
    kept_exact = [md["key"] for md in res_exact.packages["root@1.0"]["marker_dependencies"]]
    env.expect.that_collection(kept_exact).contains_exactly([
        "is_314_wild@1.0",
        "patch_ne@1.0",
        "compat_314_0@1.0",
        "compat_314_1_0@1.0",
        "kernel@1.0",
        "linux_and_var@1.0",
        "linux_or_kernel@1.0",
    ])

    # Flipped wildcard equality stays "N" (never "T") under minor-only version_range.
    range_314 = pypackaging.specifiers.to_range(pypackaging.specifiers.parse("~=3.14.0"))
    prep_314 = prepare_markers(build_marker_environment("linux", "x86_64", "3.14"))
    env.expect.that_str(fold_variant_marker(
        "'3.14.*' == python_full_version",
        markers_env = prep_314,
        version_range = range_314,
    )).equals("N")
    env.expect.that_str(fold_variant_marker(
        "'3.13.*' != python_full_version",
        markers_env = prep_314,
        version_range = range_314,
    )).equals("N")

    # All-pruned pin becomes [] -> omitted plan with no resolver and plain alias :maybe.
    env.expect.that_collection(res_minor.pins["pywin"]).contains_exactly([])
    env.expect.that_collection(res_minor.env_packages.keys()).contains_exactly(["root@1.0"])
    resolvers = {}
    pywin_plan = compile_pin_plan(res_minor.pins["pywin"], {}, resolvers)
    env.expect.that_str(str(pywin_plan.resolver)).equals("None")
    env.expect.that_bool(pywin_plan.can_omit).equals(True)
    pywin_maybe = []
    emit_maybe_alias(pywin_maybe, "maybe", ":pkg", pywin_plan, [], "ws")
    env.expect.that_str("\n".join(pywin_maybe)).contains(EMPTY_LIBRARY_TARGET)
    env.expect.that_bool("select(" not in "\n".join(pywin_maybe)).equals(True)
    env.expect.that_str(
        target_select(pywin_plan, "@ws__pkg_{}//:pkg".format, omitted_target = EMPTY_LIBRARY_TARGET).label,
    ).equals(EMPTY_LIBRARY_TARGET)
    env.expect.that_str(
        target_select(pywin_plan, "@ws__pkg_{}//:wheel".format).label,
    ).equals(NO_MATCH_ERROR_TARGET)

    # All-pruned base + extra still produces an omitted effective_base_pin.
    env.expect.that_collection(effective_base_pin({"base_target": [], "extras": {"x": []}})).contains_exactly([])

    # Variant pin retains target = "" sentinel for pruned win32 branch so _omitted is preserved
    # while the pruned target is absent from pin_target_keys, slim_member_lock, and slots.
    env.expect.that_collection(pin_target_keys(res_minor.pins["torch"])).contains_exactly(["torch@2.0~cu"])
    slim = slim_member_lock(
        {"pins": {"torch": res_minor.pins["torch"]}, "packages": res_minor.packages},
        res_minor.packages,
        fork_slots = {"torch@2.0~cu": "", "torch@2.0~cpu": "s0"},
    )
    env.expect.that_collection(slim["packages"].keys()).contains_exactly(["torch"])
    torch_plan = compile_pin_plan(
        slim["pins"]["torch"],
        {"extra_app_cu": ["s"], "extra_app_cpu": ["s"]},
        resolvers,
    )
    env.expect.that_collection(torch_plan.slots).contains_exactly(["torch"])
    spec = resolvers[torch_plan.resolver]
    linux_markers = build_marker_environment("linux", "x86_64", "3.14.1")
    vs_cpu = struct(
        sets = {"s": ["extra_app_cu", "extra_app_cpu"]},
        active_items = {"extra_app_cpu": True},
        excluded_items = {"extra_app_cu": True},
        open_sets = {},
    )
    env.expect.that_str(resolve_pin_rules(
        spec.rules,
        spec.touched_sets,
        spec.fallback,
        linux_markers,
        variant_state = vs_cpu,
    ).value).equals("_omitted")

    # Transitive fork_markers route through _prune_pin_rules (keeping target="" sentinel
    # for pruned variant-bearing forks), and ungated_fallback handles [] and sentinels.
    trans_lock = {
        "pins": {
            "app": "app@1.0",
            "pywin": [{"target": "pywin@1.0", "marker": "sys_platform == 'win32'"}],
        },
        "packages": {
            "app@1.0": {
                "name": "app",
                "version": "1.0",
                "files": [_whl("app-1.0-py3-none-any.whl")],
                "dependencies": [
                    {"name": "accel", "version": "1.0", "key": "accel@1.0~cu", "marker": ""},
                    {"name": "accel", "version": "1.0", "key": "accel@1.0~cpu", "marker": ""},
                    {"name": "winfork", "version": "1.0", "key": "winfork@1.0~w", "marker": ""},
                ],
            },
            "accel@1.0~cu": {"name": "accel", "version": "1.0", "files": [_whl("accel-1.0-py3-none-any.whl")], "dependencies": []},
            "accel@1.0~cpu": {"name": "accel", "version": "1.0", "files": [_whl("accel-1.0-py3-none-any.whl")], "dependencies": []},
            "winfork@1.0~w": {"name": "winfork", "version": "1.0", "files": [_whl("winfork-1.0-py3-none-any.whl")], "dependencies": []},
            "pywin@1.0": {"name": "pywin", "version": "1.0", "files": [_whl("pywin-1.0-py3-none-any.whl")], "dependencies": []},
        },
        "fork_markers": {
            "accel@1.0~cu": "extra == '__variant_extra_app_cu' and sys_platform == 'linux'",
            "accel@1.0~cpu": "extra == '__variant_extra_app_cpu' and sys_platform == 'win32'",
            "winfork@1.0~w": "sys_platform == 'win32'",
        },
    }
    trans_res = resolve(trans_lock, include_transitive = True, environments = [_LINUX_314])
    env.expect.that_bool("winfork" not in trans_res.pins).equals(True)
    env.expect.that_collection(pin_target_keys(trans_res.pins["accel"])).contains_exactly(["accel@1.0~cu"])
    env.expect.that_int(len(trans_res.pins["accel"])).equals(2)
    env.expect.that_bool(any([r["target"] == "" for r in trans_res.pins["accel"]])).equals(True)

    ug_res = resolve(trans_lock, include_transitive = True, ungated_fallback = True, environments = [_LINUX_314])
    env.expect.that_collection(ug_res.pins["pywin"]).contains_exactly([])
    env.expect.that_bool(any([
        r.get("fallback") and r["target"] == "accel@1.0~cu"
        for r in ug_res.pins["accel"]
    ])).equals(True)

    # resolve_workspace applies environment pruning for both shared and unshared packages,
    # including member-only synthesized extras absent from base.packages_by_key.
    base_pkg = {
        "name": "lib",
        "version": "1.0",
        "files": [
            _whl("lib-1.0-cp314-cp314-manylinux_2_28_x86_64.whl", "l1"),
            _whl("lib-1.0-cp314-cp314-win_amd64.whl", "l2"),
        ],
        "dependencies": [
            {"name": "ok", "version": "1.0", "marker": "extra == 'opt' and sys_platform == 'linux'"},
            {"name": "nope", "version": "1.0", "marker": "extra == 'opt' and sys_platform == 'win32'"},
        ],
    }
    ws_pkgs = {
        "lib@1.0": base_pkg,
        "ok@1.0": {"name": "ok", "version": "1.0", "files": [_whl("ok-1.0-py3-none-any.whl")], "dependencies": []},
        "nope@1.0": {"name": "nope", "version": "1.0", "files": [_whl("nope-1.0-py3-none-any.whl")], "dependencies": []},
    }
    for shared in (True, False):
        ws_res = resolve_workspace(
            [
                struct(name = "m1", lock_model_data = {"pins": {"lib[opt]": "lib[opt]@1.0"}, "packages": ws_pkgs}),
                struct(name = "m2", lock_model_data = {"pins": {"lib": "lib@1.0"}, "packages": ws_pkgs}),
            ],
            shared_packages = shared,
            environments = [_LINUX_314],
        )
        env.expect.that_collection([
            c["filename"]
            for c in ws_res["m2"]["packages"]["lib@1.0"]["wheel_candidates"]
        ]).contains_exactly(["lib-1.0-cp314-cp314-manylinux_2_28_x86_64.whl"])
        env.expect.that_collection([
            md["key"]
            for md in ws_res["m1"]["packages"]["lib[opt]@1.0"]["marker_dependencies"]
        ]).contains_exactly(["lib@1.0", "ok@1.0"])

def _test_marker_and_pin_pruning(name):
    _subject(name)
    analysis_test(name = name, target = name + "_subject", impl = _test_marker_and_pin_pruning_impl)

def _test_environment_tag_collection_impl(env, _target):
    mod = struct(
        name = "m",
        tags = struct(
            environment = [
                _env_tag(workspace = "*", os = "linux", cpu = "x86_64", python_versions = ["3.12", "3.13", "3.12"]),
                _env_tag(workspace = "ws1", os = "osx", cpu = "aarch64", python_versions = ["3.12"]),
                _env_tag(workspace = "ws2", os = "linux", cpu = "x86_64", libc = "none", python_versions = ["3.12"]),
            ],
        ),
    )
    collected = collect_environment_tags_for_testing(
        [mod],
        {"m": ["ws1", "ws2"]},
        {"ws1": True, "ws2": True},
        default_glibc = "2.17",
        default_musl = "1.2",
        default_macos = "14.0",
    )
    env.expect.that_int(len(collected["ws1"])).equals(3)
    env.expect.that_str(collected["ws1"][0]["glibc_version"]).equals("2.17")
    env.expect.that_str(collected["ws1"][0]["libc"]).equals("glibc")
    env.expect.that_str(collected["ws1"][2]["macos_version"]).equals("14.0")
    env.expect.that_str(collected["ws2"][2]["libc"]).equals("none")

    # End-to-end libc = "none" round-trip: keeps linux_x86_64 and rejects manylinux-only
    # (testing a manylinux-only package ensures a silent glibc fallback cannot slip through,
    # since glibc ranks linux_x86_64 ahead of manylinux_2_28_x86_64).
    bare_lock = {
        "pins": {"native": "native@1.0", "mlonly": "mlonly@1.0"},
        "packages": {
            "native@1.0": {
                "name": "native",
                "version": "1.0",
                "dependencies": [],
                "files": [
                    _whl("native-1.0-cp312-cp312-manylinux_2_28_x86_64.whl", "n1"),
                    _whl("native-1.0-cp312-cp312-linux_x86_64.whl", "n2"),
                ],
            },
            "mlonly@1.0": {
                "name": "mlonly",
                "version": "1.0",
                "dependencies": [],
                "files": [
                    _whl("mlonly-1.0-cp312-cp312-manylinux_2_28_x86_64.whl", "n3"),
                ],
            },
        },
    }
    bare_res = resolve(bare_lock, environments = [collected["ws2"][2]])
    env.expect.that_collection([
        c["filename"]
        for c in bare_res.packages["native@1.0"]["wheel_candidates"]
    ]).contains_exactly(["native-1.0-cp312-cp312-linux_x86_64.whl"])
    env.expect.that_collection(bare_res.packages["mlonly@1.0"]["wheel_candidates"]).contains_exactly([])
    env.expect.that_bool(bool(bare_res.packages["mlonly@1.0"].get("wheel_unavailable"))).equals(True)

def _test_environment_tag_collection(name):
    _subject(name)
    analysis_test(name = name, target = name + "_subject", impl = _test_environment_tag_collection_impl)

def _make_env_fail_rule(case):
    def _impl(_ctx):
        if case == "os_alias":
            tag = _env_tag(os = "macos")
        elif case == "cpu_alias":
            tag = _env_tag(cpu = "arm64")
        elif case == "empty_py":
            tag = _env_tag(python_versions = [])
        elif case == "bad_py":
            tag = _env_tag(python_versions = ["3"])
        elif case == "bad_py_pep440":
            tag = _env_tag(python_versions = ["3.14.foo"])
        elif case == "bad_py_leading_zero":
            tag = _env_tag(python_versions = ["3.014"])
        elif case == "glibc_on_osx":
            tag = _env_tag(os = "osx", cpu = "aarch64", glibc_version = "2.28")
        elif case == "macos_on_linux":
            tag = _env_tag(macos_version = "15.0")
        elif case == "musl_with_glibc":
            tag = _env_tag(libc = "glibc", musl_version = "1.2")
        elif case == "glibc_with_none":
            tag = _env_tag(libc = "none", glibc_version = "2.28")
        elif case == "ft_pypy":
            tag = _env_tag(implementation = "pypy", freethreaded = True)
        else:
            fail("unknown case: " + case)
        mod = struct(name = "m", tags = struct(environment = [tag]))
        collect_environment_tags_for_testing([mod], {"m": ["ws"]}, {"ws": True})
        return []

    return rule(implementation = _impl)

_fail_os_alias = _make_env_fail_rule("os_alias")
_fail_cpu_alias = _make_env_fail_rule("cpu_alias")
_fail_empty_py = _make_env_fail_rule("empty_py")
_fail_bad_py = _make_env_fail_rule("bad_py")
_fail_bad_py_pep440 = _make_env_fail_rule("bad_py_pep440")
_fail_bad_py_leading_zero = _make_env_fail_rule("bad_py_leading_zero")
_fail_glibc_on_osx = _make_env_fail_rule("glibc_on_osx")
_fail_macos_on_linux = _make_env_fail_rule("macos_on_linux")
_fail_musl_with_glibc = _make_env_fail_rule("musl_with_glibc")
_fail_glibc_with_none = _make_env_fail_rule("glibc_with_none")
_fail_ft_pypy = _make_env_fail_rule("ft_pypy")

def _fail_test(name, target_rule, expected):
    util.helper_target(target_rule, name = name + "_subject")
    analysis_test(
        name = name,
        target = name + "_subject",
        expect_failure = True,
        impl = lambda env, target: env.expect.that_target(target).failures().contains_predicate(
            matching.contains(expected),
        ),
    )

def _test_fail_os_alias(name):
    _fail_test(name, _fail_os_alias, 'use @platforms name "osx"')

def _test_fail_cpu_alias(name):
    _fail_test(name, _fail_cpu_alias, 'use @platforms name "aarch64"')

def _test_fail_empty_py(name):
    _fail_test(name, _fail_empty_py, "python_versions must be non-empty")

def _test_fail_bad_py(name):
    _fail_test(name, _fail_bad_py, "invalid python_versions entry")

def _test_fail_bad_py_pep440(name):
    _fail_test(name, _fail_bad_py_pep440, "invalid python_versions entry")

def _test_fail_bad_py_leading_zero(name):
    _fail_test(name, _fail_bad_py_leading_zero, "invalid python_versions entry")

def _test_fail_glibc_on_osx(name):
    _fail_test(name, _fail_glibc_on_osx, "only valid when os = 'linux'")

def _test_fail_macos_on_linux(name):
    _fail_test(name, _fail_macos_on_linux, "only valid when os = 'osx'")

def _test_fail_musl_with_glibc(name):
    _fail_test(name, _fail_musl_with_glibc, "only valid when libc = 'musl'")

def _test_fail_glibc_with_none(name):
    _fail_test(name, _fail_glibc_with_none, "cannot be set when libc = 'none'")

def _test_fail_ft_pypy(name):
    _fail_test(name, _fail_ft_pypy, "only supported when implementation = 'cpython'")

def environments_test_suite(name):
    test_suite(
        name = name,
        tests = [
            _test_wheel_and_sdist_pruning,
            _test_marker_and_pin_pruning,
            _test_environment_tag_collection,
            _test_fail_os_alias,
            _test_fail_cpu_alias,
            _test_fail_empty_py,
            _test_fail_bad_py,
            _test_fail_bad_py_pep440,
            _test_fail_bad_py_leading_zero,
            _test_fail_glibc_on_osx,
            _test_fail_macos_on_linux,
            _test_fail_musl_with_glibc,
            _test_fail_glibc_with_none,
            _test_fail_ft_pypy,
        ],
    )
