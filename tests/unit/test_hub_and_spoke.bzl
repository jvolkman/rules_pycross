"""Unit tests for state_repo, spoke_repo, and cross-spoke tristate reset_plan."""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:util.bzl", "util")

# buildifier: disable=bzl-visibility
load(
    "//pycross/private:lock_contract.bzl",
    "slot_key_id",
)

# buildifier: disable=bzl-visibility
load(
    "//pycross/private:repo_slots.bzl",
    "assign_fork_slots",
)

# buildifier: disable=bzl-visibility
load(
    "//pycross/private:spoke_repo.bzl",
    "build_spoke_payloads",
    "render_spoke_build",
    "render_spoke_hook_files",
)

# buildifier: disable=bzl-visibility
load(
    "//pycross/private:state_repo.bzl",
    "backend_tool_deps_labels",
    "merge_workspace_locks",
    "normalize_workspace_variants",
    "render_backend_macro_bzl",
    "render_state_build",
    "slim_member_lock",
)

# buildifier: disable=bzl-visibility
load("//pycross/private:util.bzl", "marker_evaluator_name")

# buildifier: disable=bzl-visibility
load("//pycross/private/lock_render:cycle_plan.bzl", "plan_cycle_member_deps")

# buildifier: disable=bzl-visibility
load(
    "//pycross/private/lock_render:reset_plan.bzl",
    "compute_workspace_reset_states",
    "conflict_pairs",
    "render_state_reset_bzl",
)

# buildifier: disable=bzl-visibility
load("//pycross/private/thin_repo:markers.bzl", "render_member_markers_build")

# buildifier: disable=bzl-visibility
load("//pycross/private/thin_repo:modules_mapping_deps.bzl", "modules_mapping_deps")

# buildifier: disable=bzl-visibility
load("//pycross/private/thin_repo:selects.bzl", "compile_pin_plan")

def _wheel(filename, key):
    return {"filename": filename, "file_reference": {"key": key}}

# buildifier: disable=unused-variable
def _test_state_repo_rendering_impl(env, target):
    """state_repo renders variant state, cross-spoke reset.bzl, and version-free _backend macros."""
    variant_items = {
        "extra_app_cpu": True,
        "extra_app_gpu": True,
        "extra_app_tpu": True,
    }
    variant_sets = [
        {
            "qnames": ["extra_app_cpu", "extra_app_gpu"],
            "flags": {
                "@app//_variants:extra_cpu": ["extra_app_cpu"],
                "@app//_variants:extra_gpu": ["extra_app_gpu"],
            },
            "member_flags": {"app": {"extra_cpu": ["extra_app_cpu"], "extra_gpu": ["extra_app_gpu"]}},
        },
        {
            "qnames": ["extra_app_cpu", "extra_app_tpu"],
            "flags": {
                "@app//_variants:extra_cpu": ["extra_app_cpu"],
                "@app//_variants:extra_tpu": ["extra_app_tpu"],
            },
            "member_flags": {"app": {"extra_cpu": ["extra_app_cpu"], "extra_tpu": ["extra_app_tpu"]}},
        },
    ]
    norm = normalize_workspace_variants(variant_sets)
    build = render_state_build(variant_items, norm, {"app": {"extra_cpu": True}})
    env.expect.that_str(build).contains('exports_files(["reset.bzl"])')
    env.expect.that_str(build).contains('name = "_state",')
    env.expect.that_str(build).contains('name = "_variant_state",')
    env.expect.that_str(build).contains('name = "_item_extra_app_cpu",')
    env.expect.that_str(build).contains('name = "is_extra_app_gpu",')

    reset_bzl = render_state_reset_bzl(
        norm.all_flags.keys(),
        string_flag_labels = ["@app//_variants:_variants"],
    )
    env.expect.that_str(reset_bzl).contains('str(Label("//:_state")): "",')
    env.expect.that_str(reset_bzl).contains('str(Label("@app//_variants:extra_cpu")): False,')
    env.expect.that_str(reset_bzl).contains('str(Label("@app//_variants:_variants")): "",')

    labels = backend_tool_deps_labels(["setuptools", "wheel", "missing"], ["Setuptools", "wheel"], "ws__build")
    env.expect.that_collection(labels).contains_exactly(["@ws__build//setuptools:pkg", "@ws__build//wheel:pkg"]).in_order()
    macro = render_backend_macro_bzl("setuptools_build", "@rules_pycross//rules:setuptools.bzl", labels)
    env.expect.that_str(macro).contains('Label("@ws__build//setuptools:pkg"),')

def _test_state_repo_rendering(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_state_repo_rendering_impl)

# buildifier: disable=unused-variable
def _test_workspace_reset_states_parity_impl(env, target):
    """compute_workspace_reset_states matches compute_reset_plan across wheels, sdists, cycles, and variants."""
    cp = conflict_pairs([["extra_app_cpu", "extra_app_gpu"]])
    packages = {
        "pure@1.0": {
            "wheel_candidates": [_wheel("pure-1.0-py3-none-any.whl", "k_pure")],
        },
        "sdist-capable@1.0": {
            "wheel_candidates": [_wheel("sdist_capable-1.0-cp312-cp312-manylinux_2_17_x86_64.whl", "k_sc")],
            "sdist_file": {"key": "s_sc"},
        },
        "sdist-univ@1.0": {
            "wheel_candidates": [_wheel("sdist_univ-1.0-py3-none-any.whl", "k_su")],
            "sdist_file": {"key": "s_su"},
        },
        "custom-build@1.0": {
            "wheel_candidates": [],
            "build_target": "@@//custom:wheel",
        },
        "patched@1.0": {
            "wheel_candidates": [_wheel("patched-1.0-py3-none-any.whl", "k_pat")],
        },
        "variant-edge@1.0": {
            "wheel_candidates": [_wheel("variant_edge-1.0-py3-none-any.whl", "k_ve")],
            "marker_dependencies": [{"key": "pure@1.0", "marker": "extra == '__variant_extra_app_cpu'"}],
        },
        "cond-never@1.0": {
            "wheel_candidates": [_wheel("cond_never-1.0-py3-none-any.whl", "k_cn")],
            "marker_dependencies": [{"key": "custom-build@1.0", "marker": "sys_platform == 'win32'"}],
        },
        "above-gated@1.0": {
            "wheel_candidates": [_wheel("above_gated-1.0-py3-none-any.whl", "k_ag")],
            "marker_dependencies": [{"key": "sdist-capable@1.0", "marker": "sys_platform == 'linux'"}],
        },
        "cyc-a@1.0": {
            "cycle_group": "cg_gated",
            "wheel_candidates": [_wheel("cyc_a-1.0-py3-none-any.whl", "k_ca")],
            "marker_dependencies": [{"key": "cyc-b@1.0", "marker": None}],
        },
        "cyc-b@1.0": {
            "cycle_group": "cg_gated",
            "wheel_candidates": [_wheel("cyc_b-1.0-cp312-cp312-manylinux_2_17_x86_64.whl", "k_cb")],
            "sdist_file": {"key": "s_cb"},
            "marker_dependencies": [{"key": "cyc-a@1.0", "marker": None}],
        },
        "cyc-caller@1.0": {
            "wheel_candidates": [_wheel("cyc_caller-1.0-py3-none-any.whl", "k_cc")],
            "marker_dependencies": [{"key": "cyc-a@1.0", "marker": None}],
        },
        "mix-a@1.0": {
            "cycle_group": "cg_mix",
            "wheel_candidates": [_wheel("mix_a-1.0-py3-none-any.whl", "k_ma")],
            "marker_dependencies": [
                {"key": "mix-b@1.0", "marker": None},
                {"key": "custom-build@1.0", "marker": None},
            ],
        },
        "mix-b@1.0": {
            "cycle_group": "cg_mix",
            "wheel_candidates": [_wheel("mix_b-1.0-py3-none-any.whl", "k_mb")],
            "marker_dependencies": [{"key": "mix-a@1.0", "marker": None}],
        },
        "mix-caller@1.0": {
            "wheel_candidates": [_wheel("mix_caller-1.0-py3-none-any.whl", "k_mc")],
            "marker_dependencies": [{"key": "mix-b@1.0", "marker": None}],
        },
    }
    repo_map = {
        k: "@pypi_{}//:wheel".format(k)
        for k in ("k_pure", "k_sc", "k_su", "k_pat", "k_ve", "k_cn", "k_ag", "k_ca", "k_cb", "k_cc", "k_ma", "k_mb", "k_mc")
    }
    repo_map["s_sc"] = "@pypi_sc_1_0_tar_gz//file:sc.tar.gz"
    repo_map["s_su"] = "@pypi_su_1_0_tar_gz//file:su.tar.gz"
    repo_map["s_cb"] = "@pypi_cb_1_0_tar_gz//file:cb.tar.gz"

    slots = assign_fork_slots(packages)
    ws_states = compute_workspace_reset_states(packages, repo_map, cp, "ws", slots)

    expected_raw = {
        "pure@1.0": "always",
        "sdist-capable@1.0": "gated",
        "sdist-univ@1.0": "always",
        "custom-build@1.0": "never",
        "patched@1.0": "always",
        "variant-edge@1.0": "never",
        "cond-never@1.0": "gated",
        "above-gated@1.0": "gated",
        "cyc-a@1.0": "always",
        "cyc-b@1.0": "gated",
        "cyc-caller@1.0": "gated",
        "mix-a@1.0": "never",
        "mix-b@1.0": "always",
        "mix-caller@1.0": "never",
    }
    env.expect.that_dict(ws_states.raw_status).contains_exactly(expected_raw)

    # Check caller-facing SCC status & deterministic leader.
    env.expect.that_str(ws_states.raw_status["cyc-a@1.0"]).equals("always")
    env.expect.that_str(ws_states.raw_status["cyc-b@1.0"]).equals("gated")
    env.expect.that_str(ws_states.caller_status["cyc-a@1.0"]).equals("gated")
    env.expect.that_str(ws_states.caller_status["cyc-caller@1.0"]).equals("gated")
    env.expect.that_str(ws_states.scc_info["cg_gated"].leader_spoke).equals("ws__pkg_cyc_a")
    env.expect.that_collection(ws_states.scc_info["cg_gated"].gated_member_gates).contains_exactly([
        ("ws__pkg_cyc_b", "_raw_reset_gate"),
    ])

    # Mixed cycle: mix-b resets independently, but caller sees "never".
    env.expect.that_str(ws_states.raw_status["mix-b@1.0"]).equals("always")
    env.expect.that_str(ws_states.raw_status["mix-a@1.0"]).equals("never")
    env.expect.that_str(ws_states.caller_status["mix-b@1.0"]).equals("never")
    env.expect.that_str(ws_states.caller_status["mix-caller@1.0"]).equals("never")

def _test_workspace_reset_states_parity(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_workspace_reset_states_parity_impl)

# buildifier: disable=unused-variable
def _test_spoke_version_invariance_and_cycles_impl(env, target):
    """Bumping a downstream dependency's version produces a byte-identical upstream spoke BUILD.bazel."""
    cp = conflict_pairs([["extra_app_cpu", "extra_app_gpu"]])

    def _build_pair(dep_ver):
        pkgs = {
            "app@1.0.0": {
                "wheel_candidates": [_wheel("app-1.0.0-py3-none-any.whl", "k_app")],
                "marker_dependencies": [
                    {"key": "leaf@{}".format(dep_ver), "marker": "sys_platform == 'linux'"},
                ],
            },
            "leaf@{}".format(dep_ver): {
                "wheel_candidates": [_wheel("leaf-{}-cp312-cp312-manylinux_2_17_x86_64.whl".format(dep_ver), "k_leaf")],
                "sdist_file": {"key": "s_leaf"},
            },
            "cyc-a@1.0": {
                "cycle_group": "cg1",
                "wheel_candidates": [_wheel("cyc_a-1.0-py3-none-any.whl", "k_ca")],
                "marker_dependencies": [{"key": "cyc-b@{}".format(dep_ver), "marker": None}],
            },
            "cyc-b@{}".format(dep_ver): {
                "cycle_group": "cg1",
                "wheel_candidates": [_wheel("cyc_b-{}-py3-none-any.whl".format(dep_ver), "k_cb")],
                "marker_dependencies": [{"key": "cyc-c@1.0", "marker": "sys_platform == 'darwin'"}],
            },
            "cyc-c@1.0": {
                "cycle_group": "cg1",
                "wheel_candidates": [_wheel("cyc_c-1.0-py3-none-any.whl", "k_cc")],
                "marker_dependencies": [{"key": "cyc-a@1.0", "marker": None}],
            },
        }
        rmap = {
            "k_app": "@pypi_app_1_0_0_py3_none_any_whl//:wheel",
            "k_leaf": "@pypi_leaf_cp312_whl//:wheel",
            "s_leaf": "@pypi_leaf_tar_gz//file:leaf-{}.tar.gz".format(dep_ver),
            "k_ca": "@pypi_cyc_a_1_0_py3_none_any_whl//:wheel",
            "k_cb": "@pypi_cyc_b_py3_none_any_whl//:wheel",
            "k_cc": "@pypi_cyc_c_1_0_py3_none_any_whl//:wheel",
        }
        sdist_map = {"leaf@{}".format(dep_ver): "@ws__sdist_leaf__{}//:wheel".format(dep_ver.replace(".", "_"))}
        slots = assign_fork_slots(pkgs)
        reset_states = compute_workspace_reset_states(pkgs, rmap, cp, "ws", slots)
        spokes = build_spoke_payloads(
            "ws",
            "ws__state",
            pkgs,
            rmap,
            sdist_map,
            slots,
            cycle_groups = {"cg1": ["cyc-a@1.0", "cyc-b@{}".format(dep_ver), "cyc-c@1.0"]},
            has_variants = True,
            reset_states = reset_states,
        )
        return spokes

    spokes_v1 = _build_pair("2.0.0")
    spokes_v2 = _build_pair("2.1.0")

    # Upstream app spoke payload and rendered BUILD.bazel are byte-identical when leaf bumps 2.0.0 -> 2.1.0.
    env.expect.that_str(json.encode(spokes_v1["app"].payload)).equals(json.encode(spokes_v2["app"].payload))
    app_build = render_spoke_build(spokes_v1["app"].payload)
    env.expect.that_str(app_build).contains('name = "1.0.0",')
    env.expect.that_str(app_build).contains('name = "pkg",\n    actual = ":1.0.0",')
    env.expect.that_str(app_build).contains('name = "_raw",\n    actual = ":1.0.0",')
    env.expect.that_str(app_build).contains('package = "app@1.0.0",')
    env.expect.that_str(app_build).contains('"@ws__pkg_leaf//:pkg"')
    env.expect.that_str(app_build).contains('"@ws__pkg_leaf//:_reset_gate"')
    env.expect.that_str(app_build).contains('load("@ws__state//:reset.bzl", "pycross_resettable_library_proxy")')
    env.expect.that_str(app_build).contains('actual = ":_install_sel",')
    env.expect.that_str(app_build).contains('"@pypi_app_1_0_0_py3_none_any_whl//:install"')

    # Cycle member cyc-a is also byte-identical when cyc-b bumps 2.0.0 -> 2.1.0,
    # AND cyc-a emits the local evaluator for 1-hop marker `sys_platform == 'darwin'` from cyc-b -> cyc-c.
    env.expect.that_str(json.encode(spokes_v1["cyc-a"].payload)).equals(json.encode(spokes_v2["cyc-a"].payload))
    ca_build = render_spoke_build(spokes_v1["cyc-a"].payload)
    darwin_eval = marker_evaluator_name("sys_platform == 'darwin'")
    env.expect.that_str(ca_build).contains('name = "{}",'.format(darwin_eval))
    env.expect.that_str(ca_build).contains('":' + darwin_eval + '_match": ["@ws__pkg_cyc_c//:_raw"]')
    env.expect.that_bool("_cycle_needed_" in ca_build).equals(False)

def _test_spoke_version_invariance_and_cycles(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_spoke_version_invariance_and_cycles_impl)

# buildifier: disable=unused-variable
def _test_spoke_hooks_shim_and_aliases_impl(env, target):
    """Per-spoke hooks emit _sdist/BUILD.bazel shim and version-free aliases alongside hook targets."""
    payload = {
        "name": "jiter",
        "spoke_repo": "ws__pkg_jiter",
        "state_repo": "ws__state",
        "entries": [
            {
                "pkg_key": "jiter@0.5.0",
                "name": "jiter",
                "version": "0.5.0",
                "extra": "",
                "slot": "s0",
                "sdist_label": "@pypi_jiter_0_5_0_tar_gz//file:jiter-0.5.0.tar.gz",
            },
            {
                "pkg_key": "jiter@0.6.0",
                "name": "jiter",
                "version": "0.6.0",
                "extra": "",
                "slot": "s1",
                "sdist_label": "@pypi_jiter_0_6_0_tar_gz//file:jiter-0.6.0.tar.gz",
            },
        ],
    }

    def fake_cargo_hook(packages_info, override_packages):
        lines = ['package(default_visibility = ["//visibility:public"])', ""]
        for _pkg_name, info in packages_info.items():
            for v in info["versions"]:
                if v.version == "0.5.0" and "jiter@0.5.0" in override_packages:
                    lines.append('genrule(name = "{}", srcs = ["//_sdist:{}"])'.format(v.package_key, v.package_key))
        return [struct(dir = "_cargo", files = {"BUILD.bazel": "\n".join(lines)})]

    files = render_spoke_hook_files(
        payload,
        {"maturin_build": fake_cargo_hook},
        {"jiter@0.5.0": {"maturin_build": {"cargo_lock": '"//:Cargo.lock"'}}},
    )
    env.expect.that_bool("_sdist/BUILD.bazel" in files).equals(True)
    env.expect.that_str(files["_sdist/BUILD.bazel"]).contains('name = "jiter@0.5.0",\n    actual = "//:sdist_s0",')
    env.expect.that_str(files["_sdist/BUILD.bazel"]).contains('name = "jiter@0.6.0",\n    actual = "//:sdist_s1",')
    env.expect.that_str(files["_cargo/BUILD.bazel"]).contains('name = "pkg_s0",\n    actual = ":jiter@0.5.0",')
    env.expect.that_bool('name = "pkg_s1"' in files["_cargo/BUILD.bazel"]).equals(False)

def _test_spoke_hooks_shim_and_aliases(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_spoke_hooks_shim_and_aliases_impl)

# buildifier: disable=unused-variable
def _test_member_markers_and_version_free_slim_impl(env, target):
    """Member _markers/BUILD.bazel and version-free slim_member_lock stay invariant across version bumps."""

    def _make_member(ver, extra_transitive = False):
        pkgs = {
            "app@1.0.0": {
                "wheel_candidates": [_wheel("app-1.0.0-py3-none-any.whl", "k_app")],
            },
            "leaf@{}".format(ver): {
                "wheel_candidates": [_wheel("leaf-{}-py3-none-any.whl".format(ver), "k_leaf")],
                "sdist_file": {"key": "s_leaf"},
            },
            "trans@{}".format(ver): {
                "wheel_candidates": [_wheel("trans-{}-py3-none-any.whl".format(ver), "k_trans")],
            },
        }
        if extra_transitive:
            pkgs["new-trans@9.9.9"] = {"wheel_candidates": [_wheel("new_trans-9.9.9-py3-none-any.whl", "k_nt")]}
        return {
            "packages": pkgs,
            "pins": {
                "app": "app@1.0.0",
                "leaf": [{"variant": "extra_app_gpu", "marker": "sys_platform == 'linux'", "target": "leaf@{}".format(ver)}],
            },
        }

    m_v1 = _make_member("2.0.0", extra_transitive = False)
    m_v2 = _make_member("2.1.0", extra_transitive = True)
    ws_overrides = {"leaf": {"maturin_build": {"cargo_lock": '"//:Cargo.lock"'}}}
    hook_subdirs = {"maturin_build": "_cargo"}

    slim_v1 = slim_member_lock(m_v1, m_v1["packages"], ws_overrides = ws_overrides, spoke_hook_subdirs = hook_subdirs)
    slim_v2 = slim_member_lock(m_v2, m_v2["packages"], ws_overrides = ws_overrides, spoke_hook_subdirs = hook_subdirs)
    env.expect.that_str(json.encode(slim_v1)).equals(json.encode(slim_v2))
    env.expect.that_collection(slim_v1["pins"]["leaf"]).contains_exactly([
        {"variant": "extra_app_gpu", "marker": "sys_platform == 'linux'", "target": "leaf"},
    ])
    env.expect.that_bool("trans" in slim_v1["packages"]).equals(False)
    env.expect.that_collection(slim_v1["packages"]["leaf"]["hook_subdirs"]).contains_exactly(["_cargo"])

    resolvers = {}
    plan = compile_pin_plan(slim_v1["pins"]["leaf"], {"extra_app_gpu": ["extra_app_cpu_extra_app_gpu"]}, resolvers, needs_mm = True)
    markers_bzl = render_member_markers_build(
        resolvers,
        "ws__state",
        has_variants = True,
    )
    env.expect.that_str(markers_bzl).contains("pycross_pin_resolver(")
    env.expect.that_str(markers_bzl).contains('name = "{}",'.format(plan.resolver))
    env.expect.that_str(markers_bzl).contains('variants = ["@ws__state//:_variant_state"],')
    env.expect.that_str(markers_bzl).contains('name = "{}_0",'.format(plan.resolver))
    env.expect.that_str(markers_bzl).contains('name = "{}_nv_0",'.format(plan.resolver))
    env.expect.that_str(markers_bzl).contains('name = "{}_mm_0",'.format(plan.resolver))

def _test_member_markers_and_version_free_slim(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_member_markers_and_version_free_slim_impl)

# buildifier: disable=unused-variable
def _test_review_edge_cases_impl(env, target):
    """Covers delimiter collisions, None marker merges, digit-boundary fork bumps, hook syntax, and gated cycle extras."""

    # 1. merge_workspace_locks handles mixed marker=None and string marker without crashing.
    merged = merge_workspace_locks([
        ("m1", {"packages": {"a@1.0": {"marker_dependencies": [{"key": "b@1.0", "marker": None}]}}}),
        ("m2", {"packages": {"a@1.0": {"marker_dependencies": [
            {"key": "b@1.0", "marker": ""},
            {"key": "b@1.0", "marker": "sys_platform == 'linux'"},
        ]}}}),
    ])
    env.expect.that_int(len(merged["packages"]["a@1.0"]["marker_dependencies"])).equals(2)

    # 2. Upstream spoke deps and cycle _CYCLE_EDGES_JSON stay byte-identical when a fork bumps 9.0 -> 10.0.
    def _fork_digit_spokes(hi_ver):
        pkgs = {
            "app@1.0": {
                "wheel_candidates": [_wheel("app-1.0-py3-none-any.whl", "k_app")],
                "marker_dependencies": [
                    {"key": "dep@2.0", "marker": "python_version < '3.12'"},
                    {"key": "dep@{}".format(hi_ver), "marker": "python_version >= '3.12'"},
                ],
            },
            "dep@2.0": {
                "cycle_group": "cg",
                "wheel_candidates": [_wheel("dep-2.0-py3-none-any.whl", "k_d0")],
                "marker_dependencies": [{"key": "peer@1.0"}],
            },
            "dep@{}".format(hi_ver): {
                "cycle_group": "cg",
                "wheel_candidates": [_wheel("dep-{}-py3-none-any.whl".format(hi_ver), "k_d1")],
                "marker_dependencies": [{"key": "peer@1.0"}],
            },
            "peer@1.0": {
                "cycle_group": "cg",
                "wheel_candidates": [_wheel("peer-1.0-py3-none-any.whl", "k_p")],
                "marker_dependencies": [
                    {"key": "dep@2.0", "marker": "python_version < '3.12'"},
                    {"key": "dep@{}".format(hi_ver), "marker": "python_version >= '3.12'"},
                ],
            },
        }
        rmap = {
            "k_app": "@pypi_app_1_0_py3_none_any_whl//:wheel",
            "k_d0": "@pypi_dep_2_0_py3_none_any_whl//:wheel",
            "k_d1": "@pypi_dep_{}_py3_none_any_whl//:wheel".format(hi_ver.replace(".", "_")),
            "k_p": "@pypi_peer_1_0_py3_none_any_whl//:wheel",
        }
        slots = assign_fork_slots(pkgs)
        return build_spoke_payloads(
            "ws",
            "ws__state",
            pkgs,
            rmap,
            {},
            slots,
            cycle_groups = {"cg": ["dep@2.0", "dep@{}".format(hi_ver), "peer@1.0"]},
        )

    sp_9 = _fork_digit_spokes("9.0")
    sp_10 = _fork_digit_spokes("10.0")
    env.expect.that_str(json.encode(sp_9["app"].payload)).equals(json.encode(sp_10["app"].payload))
    env.expect.that_str(json.encode(sp_9["peer"].payload)).equals(json.encode(sp_10["peer"].payload))

    # 3. slot_key_id and modules_mapping_deps keep foo@s0 and foo-s0 distinct in //__maybe:.
    env.expect.that_bool(slot_key_id("foo@s0") != slot_key_id("foo-s0")).equals(True)
    mm = modules_mapping_deps(
        {
            "foo": compile_pin_plan("foo@s0", {}, {}),
            "foo_s0": compile_pin_plan("foo-s0", {}, {}),
        },
        {
            "foo@s0": {"wheel_platform_specific": True},
            "foo-s0": {"wheel_platform_specific": True},
        },
        "ws",
    )
    env.expect.that_int(len(mm.maybe_mapping_targets)).equals(2)
    env.expect.that_bool("foo__s0" in mm.maybe_mapping_targets).equals(True)
    env.expect.that_bool("foo_s0" in mm.maybe_mapping_targets).equals(True)

    # 4. cycle_plan pair_name keeps b@s0 vs b-s0 distinct.
    plan = plan_cycle_member_deps(
        "root",
        {
            "root": [{"dep": "mid", "marker": "sys_platform == 'linux'"}],
            "mid": [
                {"dep": "b@s0", "marker": "python_version < '3.12'"},
                {"dep": "b-s0", "marker": "python_version >= '3.12'"},
            ],
            "b@s0": [{"dep": "root"}],
            "b-s0": [{"dep": "root"}],
        },
    )
    pair_names = [cg.pair_name for cg in plan.conditional_groups]
    env.expect.that_int(len({p: True for p in pair_names})).equals(len(pair_names))

    # 5. render_spoke_hook_files handles compact name="..." and legacy name@version targets.
    compact_payload = {
        "name": "my-pkg",
        "spoke_repo": "ws__pkg_my_pkg",
        "state_repo": "ws__state",
        "entries": [{
            "pkg_key": "my-pkg@1.0~abcd1234",
            "name": "my-pkg",
            "version": "1.0",
            "extra": "",
            "slot": "s0",
            "sdist_label": "@pypi_my_pkg_1_0_tar_gz//file:my_pkg-1.0.tar.gz",
        }],
    }

    def compact_hook(_packages_info, _overrides):
        return [struct(dir = "_cargo", files = {"BUILD.bazel": 'genrule(name="my-pkg@1.0")\n'})]

    compact_files = render_spoke_hook_files(
        compact_payload,
        {"maturin_build": compact_hook},
        {"my-pkg": {"maturin_build": {"cargo_lock": '"//:Cargo.lock"'}}},
    )
    env.expect.that_str(compact_files["_cargo/BUILD.bazel"]).contains('name = "pkg_s0",\n    actual = ":my-pkg@1.0",')

    # 6. Extras proxy inside a gated cycle emits valid reset gate targets, AND every cross-spoke
    #    reset-gate reference across all rendered spokes resolves to a defined target.
    cp = conflict_pairs([["v_a", "v_b"]])
    gc_pkgs = {
        "ca@1.0": {
            "cycle_group": "gcyc",
            "wheel_candidates": [_wheel("ca-1.0-cp312-cp312-manylinux_2_17_x86_64.whl", "k_ca")],
            "sdist_file": {"key": "s_ca"},
            "marker_dependencies": [{"key": "ca[ext]@1.0"}],
        },
        "ca[ext]@1.0": {
            "cycle_group": "gcyc",
            "marker_dependencies": [{"key": "cb@1.0"}],
        },
        "cb@1.0": {
            "cycle_group": "gcyc",
            "wheel_candidates": [_wheel("cb-1.0-py3-none-any.whl", "k_cb")],
            "marker_dependencies": [{"key": "ca@1.0"}],
        },
        "caller@1.0": {
            "wheel_candidates": [_wheel("caller-1.0-py3-none-any.whl", "k_caller")],
            "marker_dependencies": [{"key": "cb@1.0"}],
        },
    }
    gc_rmap = {
        "k_ca": "@pypi_ca_1_0_cp312_whl//:wheel",
        "s_ca": "@pypi_ca_1_0_tar_gz//file:ca-1.0.tar.gz",
        "k_cb": "@pypi_cb_1_0_py3_none_any_whl//:wheel",
        "k_caller": "@pypi_caller_1_0_py3_none_any_whl//:wheel",
    }
    gc_slots = assign_fork_slots(gc_pkgs)
    gc_reset = compute_workspace_reset_states(gc_pkgs, gc_rmap, cp, "ws", gc_slots)
    gc_spokes = build_spoke_payloads(
        "ws",
        "ws__state",
        gc_pkgs,
        gc_rmap,
        {"ca@1.0": "@ws__sdist_ca__1_0//:wheel"},
        gc_slots,
        cycle_groups = {"gcyc": ["ca@1.0", "ca[ext]@1.0", "cb@1.0"]},
        has_variants = True,
        reset_states = gc_reset,
    )
    rendered_by_repo = {
        spoke.spoke_repo: render_spoke_build(spoke.payload)
        for spoke in gc_spokes.values()
    }
    ca_gc_build = rendered_by_repo["ws__pkg_ca"]
    env.expect.that_str(ca_gc_build).contains('name = "_raw_reset_gate",')
    env.expect.that_str(ca_gc_build).contains('name = "_scc_reset_gate",')
    env.expect.that_str(ca_gc_build).contains('name = "_reset_gate_[ext]",')

    # Cross-spoke reset-gate closure check: every @ws__pkg_*//:_*reset_gate* reference resolves.
    checked_refs = 0
    for src_repo, build_text in rendered_by_repo.items():
        for chunk in build_text.split('"@ws__pkg_')[1:]:
            label = chunk.split('"', 1)[0]
            if "//:" not in label:
                continue
            dst_suffix, target_name = label.split("//:", 1)
            if "reset_gate" not in target_name:
                continue
            dst_repo = "ws__pkg_" + dst_suffix
            env.expect.where(src = src_repo, ref = label).that_bool(dst_repo in rendered_by_repo).equals(True)
            env.expect.where(src = src_repo, ref = label).that_bool('name = "{}",'.format(target_name) in rendered_by_repo[dst_repo]).equals(True)
            checked_refs += 1
    env.expect.that_bool(checked_refs >= 2).equals(True)

    # 7. Adding a second version of a dependency shifts its fork slot ("" -> "s0"/"s1") and
    #    updates the referencing spoke's payload accordingly.
    one_ver_pkgs = {
        "app@1.0": {
            "wheel_candidates": [_wheel("app-1.0-py3-none-any.whl", "k_app")],
            "marker_dependencies": [{"key": "dep@1.0"}],
        },
        "dep@1.0": {
            "wheel_candidates": [_wheel("dep-1.0-py3-none-any.whl", "k_d1")],
        },
    }
    two_ver_pkgs = {
        "app@1.0": {
            "wheel_candidates": [_wheel("app-1.0-py3-none-any.whl", "k_app")],
            "marker_dependencies": [{"key": "dep@1.0"}],
        },
        "dep@1.0": {
            "wheel_candidates": [_wheel("dep-1.0-py3-none-any.whl", "k_d1")],
        },
        "dep@2.0": {
            "wheel_candidates": [_wheel("dep-2.0-py3-none-any.whl", "k_d2")],
        },
    }
    ver_rmap = {
        "k_app": "@pypi_app_1_0_whl//:wheel",
        "k_d1": "@pypi_dep_1_0_whl//:wheel",
        "k_d2": "@pypi_dep_2_0_whl//:wheel",
    }
    app_one = build_spoke_payloads("ws", "ws__state", one_ver_pkgs, ver_rmap, {}, assign_fork_slots(one_ver_pkgs))["app"].payload
    app_two = build_spoke_payloads("ws", "ws__state", two_ver_pkgs, ver_rmap, {}, assign_fork_slots(two_ver_pkgs))["app"].payload
    env.expect.that_bool(json.encode(app_one) != json.encode(app_two)).equals(True)
    env.expect.that_str(app_one["entries"][0]["deps"][0]["target"]).equals("pkg")
    env.expect.that_str(app_two["entries"][0]["deps"][0]["target"]).equals("pkg_s0")

def _test_review_edge_cases(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_review_edge_cases_impl)

# buildifier: disable=unused-variable
def _test_slim_member_lock_env_packages_impl(env, target):
    """slim_member_lock rewrites env_packages to version-free slots and filters sdist-fallback packages for __build."""

    def _make_lock(ver_a, ver_g2):
        pkgs = {
            "app@{}".format(ver_a): {
                "wheel_candidates": [_wheel("app-{}-py3-none-any.whl".format(ver_a), "k_app")],
                "sdist_file": {"key": "s_app"},
            },
            "greenlet@3.2.5": {
                "wheel_candidates": [_wheel("greenlet-3.2.5-cp39-cp39-manylinux_2_17_x86_64.whl", "k_g0")],
            },
            "greenlet@{}".format(ver_g2): {
                "wheel_candidates": [_wheel("greenlet-{}-cp312-cp312-manylinux_2_17_x86_64.whl".format(ver_g2), "k_g1")],
                "sdist_file": {"key": "s_g1"},
            },
            "atomicwrites@1.4.1": {
                "wheel_candidates": [],
                "sdist_file": {"key": "s_aw"},
            },
            "wrapper@1.0.0": {
                "wheel_candidates": [_wheel("wrapper-1.0.0-py3-none-any.whl", "k_wrap")],
                "marker_dependencies": [{"key": "atomicwrites@1.4.1"}],
            },
            "never-sdist@1.0.0": {
                "wheel_candidates": [_wheel("never_sdist-1.0.0-cp312-cp312-manylinux_2_17_x86_64.whl", "k_ns")],
                "sdist_file": {"key": "s_ns"},
                "build_mode": "never",
            },
            "custom-bt@1.0.0": {
                "wheel_candidates": [],
                "build_target": "//:custom_whl",
            },
        }
        return {
            "packages": pkgs,
            "pins": {"app": "app@{}".format(ver_a)},
            "env_packages": {
                "app@{}".format(ver_a): "",
                "atomicwrites@1.4.1": 'sys_platform == "win32"',
                "custom-bt@1.0.0": "",
                "greenlet@3.2.5": 'python_version < "3.10"',
                "greenlet@{}".format(ver_g2): 'python_version >= "3.10"',
                "never-sdist@1.0.0": "",
                "wrapper@1.0.0": "",
            },
        }

    m1 = _make_lock("1.0.0", "3.5.3")
    m2 = _make_lock("1.1.0", "3.6.0")
    rmap1 = {
        "k_app": "@w_app//:w",
        "s_app": "@s_app//:f",
        "k_g0": "@w_g0//:w",
        "k_g1": "@w_g1//:w",
        "s_g1": "@s_g1//:f",
        "s_aw": "@s_aw//:f",
        "k_wrap": "@w_wrap//:w",
        "k_ns": "@w_ns//:w",
        "s_ns": "@s_ns//:f",
    }
    rmap2 = dict(rmap1)

    slim1 = slim_member_lock(m1, m1["packages"], merged_repo_map = rmap1)
    slim2 = slim_member_lock(m2, m2["packages"], merged_repo_map = rmap2)
    env.expect.that_str(json.encode(slim1)).equals(json.encode(slim2))
    env.expect.that_dict(slim1["env_packages"]).contains_exactly({
        "app": "",
        "atomicwrites": 'sys_platform == "win32"',
        "custom-bt": "",
        "greenlet@s0": 'python_version < "3.10"',
        "greenlet@s1": 'python_version >= "3.10"',
        "never-sdist": "",
        "wrapper": "",
    })

    # _markers/BUILD.bazel includes evaluators for env_packages markers.
    markers = render_member_markers_build({}, "ws__state", env_packages = slim1["env_packages"])
    env.expect.that_str(markers).contains(marker_evaluator_name('sys_platform == "win32"'))
    env.expect.that_str(markers).contains(marker_evaluator_name('python_version < "3.10"'))

    # For build-tools repos, sdist-only (atomicwrites), build_target (custom-bt),
    # platform-wheel+sdist (greenlet@s1), and transitive sdist dependents (wrapper) are
    # excluded, while universal-wheel+sdist (app), wheel-only (greenlet@s0), and
    # build_mode="never" (never-sdist) stay.
    slim_build = slim_member_lock(
        m1,
        m1["packages"],
        merged_repo_map = rmap1,
        exclude_sdist_env_packages = True,
    )
    env.expect.that_dict(slim_build["env_packages"]).contains_exactly({
        "app": "",
        "greenlet@s0": 'python_version < "3.10"',
        "never-sdist": "",
    })

    # When every entry is excluded, env_packages is omitted completely.
    only_sdist = {
        "packages": {"atomicwrites@1.4.1": m1["packages"]["atomicwrites@1.4.1"]},
        "pins": {"atomicwrites": "atomicwrites@1.4.1"},
        "env_packages": {"atomicwrites@1.4.1": ""},
    }
    slim_empty_env = slim_member_lock(
        only_sdist,
        only_sdist["packages"],
        merged_repo_map = rmap1,
        exclude_sdist_env_packages = True,
    )
    env.expect.that_bool("env_packages" in slim_empty_env).equals(False)

def _test_slim_member_lock_env_packages(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_slim_member_lock_env_packages_impl)

# buildifier: disable=unused-variable
def _test_shared_install_spoke_rendering_impl(env, target):
    """Spokes route eligible wheels to @pypi_*//:install* proxies and preserve Tier 1/2 reset and fallbacks."""
    cp = conflict_pairs([["v_cpu", "v_gpu"]])
    pkgs = {
        "univ@1.0.0": {
            "wheel_candidates": [_wheel("univ-1.0.0-py3-none-any.whl", "k_u")],
            "precompile": "enabled",
        },
        "nopre@1.0.0": {
            "wheel_candidates": [
                {"filename": "nopre-1.0.0-cp312-cp312-manylinux_2_17_x86_64.whl", "file_reference": {"label": "@@//local:nopre.whl"}},
            ],
            "precompile": "disabled",
        },
        "vdep@1.0.0": {
            "wheel_candidates": [_wheel("vdep-1.0.0-py3-none-any.whl", "k_vd")],
            "marker_dependencies": [{"key": "univ@1.0.0", "marker": "extra == '__variant_v_cpu'"}],
        },
        "vdep-sdist@1.0.0": {
            "wheel_candidates": [
                _wheel("vdep_sdist-1.0.0-cp312-cp312-manylinux_2_17_x86_64.whl", "k_vs1"),
                _wheel("vdep_sdist-1.0.0-cp312-cp312-macosx_14_0_arm64.whl", "k_vs2"),
                _wheel("vdep_sdist-1.0.0-cp312-cp312-win_amd64.whl", "k_vs3"),
            ],
            "sdist_file": {"key": "s_vs"},
            "install_exclude_globs": ["tests/**"],
            "marker_dependencies": [{"key": "univ@1.0.0", "marker": "extra == '__variant_v_cpu'"}],
        },
        "gated-dep-consumer@1.0.0": {
            "wheel_candidates": [_wheel("gated_dep_consumer-1.0.0-py3-none-any.whl", "k_gdc")],
            "marker_dependencies": [{"key": "sdist-only@1.0.0", "marker": "sys_platform == 'win32'"}],
        },
        "sdist-only@1.0.0": {
            "wheel_candidates": [],
            "sdist_file": {"key": "s_only"},
            "sdist_wheel_mods": {
                "patches": [
                    {"match": "*manylinux*", "patch": "@@//:linux.patch"},
                    {"match": "*musllinux*", "patch": "@@//:linux.patch"},
                ],
                "exclude_globs": ["tests/**"],
                "match_exclude_globs": {"*win*": ["*.pdb"]},
            },
        },
        "tagged@1.0.0": {
            "wheel_candidates": [
                {
                    "filename": "tagged-1.0.0-cp312-cp312-manylinux_2_17_x86_64.whl",
                    "file_reference": {"key": "k_tag_linux"},
                    "wheel_mods": {
                        "install_exclude_globs": ["*.bak", "*.sym"],
                        "site_paths": ["tagged_linux"],
                    },
                },
                {
                    "filename": "tagged-1.0.0-cp312-cp312-macosx_14_0_arm64.whl",
                    "file_reference": {"key": "k_tag_macos"},
                    "wheel_mods": {
                        "install_exclude_globs": ["*.bak"],
                    },
                },
            ],
            "sdist_file": {"key": "s_tag"},
            "sdist_wheel_mods": {"exclude_globs": ["*.bak"]},
            "site_paths": ["tagged_default"],
            "wheel_library_tags": ["local"],
        },
        "tagged-univ@1.0.0": {
            "wheel_candidates": [
                {
                    "filename": "tagged_univ-1.0.0-py3-none-any.whl",
                    "file_reference": {"key": "k_tag_univ"},
                    "wheel_mods": {"install_exclude_globs": ["top_pkg/**"]},
                },
            ],
            "sdist_file": {"key": "s_tag_univ"},
            "wheel_library_tags": ["local"],
        },
    }
    rmap = {
        "k_u": "@pypi_univ//:wheel",
        "k_vd": "@pypi_vdep//:wheel",
        "k_vs1": "@pypi_vdep_sdist_linux//:wheel",
        "k_vs2": "@pypi_vdep_sdist_macos//:wheel",
        "k_vs3": "@pypi_vdep_sdist_win//:wheel",
        "s_vs": "@pypi_vdep_sdist_tar//file:vdep_sdist-1.0.0.tar.gz",
        "k_gdc": "@pypi_gdc//:wheel",
        "s_only": "@pypi_sdist_only_tar//file:sdist_only-1.0.0.tar.gz",
        "k_tag_linux": "@pypi_tagged_linux//:wheel",
        "k_tag_macos": "@pypi_tagged_macos//:wheel",
        "s_tag": "@pypi_tagged_tar//file:tagged-1.0.0.tar.gz",
        "k_tag_univ": "@pypi_tagged_univ//:wheel",
        "s_tag_univ": "@pypi_tagged_univ_tar//file:tagged_univ-1.0.0.tar.gz",
    }

    # Verify wheel_target_map overrides both local_wheels file_ref["label"] and merged_repo_map.
    wheel_target_map = {
        ("nopre@1.0.0", "nopre-1.0.0-cp312-cp312-manylinux_2_17_x86_64.whl"): "@pypi__local_nopre_1_0_0//:wheel",
        ("univ@1.0.0", "univ-1.0.0-py3-none-any.whl"): "@pypi_univ_w_deadbeef//:wheel",
    }
    sdist_map = {
        "vdep-sdist@1.0.0": "@ws__sdist_vdep_sdist__1_0_0//:wheel",
        "sdist-only@1.0.0": "@ws__sdist_sdist_only__1_0_0//:wheel",
        "tagged@1.0.0": "@ws__sdist_tagged__1_0_0//:wheel",
        "tagged-univ@1.0.0": "@ws__sdist_tagged_univ__1_0_0//:wheel",
    }
    slots = assign_fork_slots(pkgs)
    reset_states = compute_workspace_reset_states(pkgs, rmap, cp, "ws", slots)
    spokes = build_spoke_payloads(
        "ws",
        "ws__state",
        pkgs,
        rmap,
        sdist_map,
        slots,
        has_variants = True,
        reset_states = reset_states,
        wheel_target_map = wheel_target_map,
    )

    # Single universal remote wheel with precompile="enabled" + wheel_target_map -> Tier 1 via lazy :_install_sel.
    univ_build = render_spoke_build(spokes["univ"].payload)
    env.expect.that_str(univ_build).contains("pycross_resettable_library_proxy(")
    env.expect.that_str(univ_build).contains('actual = ":_install_sel",')
    env.expect.that_str(univ_build).contains('pycross_lazy_wheel_alias(\n    name = "_install_sel",')
    env.expect.that_str(univ_build).contains('"@pypi_univ_w_deadbeef//:install_precompile"')

    # Local wheel mapped via wheel_target_map stays eager (plain alias) with :install_no_precompile + package attr.
    nopre_build = render_spoke_build(spokes["nopre"].payload)
    env.expect.that_bool("pycross_lazy_wheel_alias" in nopre_build).equals(False)
    env.expect.that_str(nopre_build).contains('"@pypi__local_nopre_1_0_0//:install_no_precompile"')
    env.expect.that_str(nopre_build).contains('"@rules_pycross//pycross/private:no_match_error"')
    env.expect.that_str(nopre_build).contains('package = "nopre@1.0.0",')

    # Tier 1 gated proxy whose gate is dep-only (universal wheel) keeps fallback_reset_actual = True.
    gdc_build = render_spoke_build(spokes["gated-dep-consumer"].payload)
    env.expect.that_str(gdc_build).contains("pycross_resettable_library_proxy(")
    env.expect.that_str(gdc_build).contains("fallback_reset_actual = True,")

    # Variant-dependent dep (raw_status="never") with universal remote wheel -> Tier 2 reset via lazy :_install_sel.
    vdep_build = render_spoke_build(spokes["vdep"].payload)
    env.expect.that_str(vdep_build).contains("pycross_resettable_actual_library_proxy(")
    env.expect.that_str(vdep_build).contains("reset_gate = None,")
    env.expect.that_str(vdep_build).contains('actual = ":_install_sel",')
    env.expect.that_str(vdep_build).contains('"@pypi_vdep//:install"')

    # Variant-dependent dep with 3 platform wheels + sdist fallback -> Tier 2 gated reset via pycross_wheel_matched + :_sdist_install.
    vs_build = render_spoke_build(spokes["vdep-sdist"].payload)
    env.expect.that_str(vs_build).contains("pycross_wheel_matched(")
    env.expect.that_str(vs_build).contains("pycross_resettable_actual_library_proxy(")
    env.expect.that_str(vs_build).contains('reset_gate = ":_reset_wheel",')
    env.expect.that_str(vs_build).contains('name = "_sdist_install",')
    env.expect.that_str(vs_build).contains("install_exclude_globs = [")
    env.expect.that_str(vs_build).contains('"@pypi_vdep_sdist_linux//:install"')
    env.expect.that_str(vs_build).contains('":_sdist_install"')

    # sdist_wheel_mods with patches emits pycross_patch_wheel (deduping repeated patch labels via patch_indices)
    # and wires both _wheel_sel and spoke-local pycross_wheel_library (with match_install_exclude_globs) to it.
    sdist_build = render_spoke_build(spokes["sdist-only"].payload)
    env.expect.that_str(sdist_build).contains('load("@rules_pycross//pycross/private:patch_wheel.bzl", "pycross_patch_wheel")')
    env.expect.that_str(sdist_build).contains('name = "_patched_sdist_wheel",')
    env.expect.that_str(sdist_build).contains('whldir_name = "_patched_sdist_only-1.0.0.whldir",')
    env.expect.that_str(sdist_build).contains("patch_indices = [0,0],")
    env.expect.that_str(sdist_build).contains('actual = ":_patched_sdist_wheel",')
    env.expect.that_str(sdist_build).contains("match_install_exclude_globs = {")
    env.expect.that_str(sdist_build).contains('"*win*": ["*.pdb"],')

    # wheel_library_tags keeps spoke-local pycross_wheel_library:
    # - promotes excludes common to all branches ("*.bak") to install_exclude_globs,
    # - keeps branch-specific excludes ("*.sym") in match_install_exclude_globs,
    # - wraps sdist fallback in pycross_wheel_metadata and omits site_paths on pycross_wheel_library
    #   so per-wheel site_paths overrides on @pypi_*//:wheel are not clobbered.
    tag_build = render_spoke_build(spokes["tagged"].payload)
    env.expect.that_str(tag_build).contains("pycross_resettable_wheel_library(")
    env.expect.that_str(tag_build).contains("tags = [")
    env.expect.that_str(tag_build).contains('install_exclude_globs = [\n        "*.bak",\n    ],')
    env.expect.that_str(tag_build).contains('"tagged-1.0.0-cp312-cp312-manylinux_2_17_x86_64.whl": ["*.sym"],')
    env.expect.that_str(tag_build).contains('name = "_sdist_wheel_meta",')
    env.expect.that_bool("site_paths = [" in tag_build.split("pycross_resettable_wheel_library(")[1]).equals(False)

    # wheel_library_tags with a universal py3-none-any wheel + unreachable sdist still promotes
    # common wheel_mods.install_exclude_globs to install_exclude_globs (no unreachable sdist wipeout).
    tag_univ_build = render_spoke_build(spokes["tagged-univ"].payload)
    env.expect.that_str(tag_univ_build).contains('install_exclude_globs = [\n        "top_pkg/**",')
    env.expect.that_bool("match_install_exclude_globs" in tag_univ_build).equals(False)

def _test_shared_install_spoke_rendering(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_shared_install_spoke_rendering_impl)

def _test_lazy_wheel_alias_spoke_rendering_impl(env, _target):
    """Remote wheel repos use pycross_lazy_wheel_alias while local wheels and remote patches stay query-visible."""
    pkgs = {
        "local-univ@1.0.0": {
            "name": "local-univ",
            "version": "1.0.0",
            "wheel_candidates": [
                {
                    "filename": "local_univ-1.0.0-py3-none-any.whl",
                    "file_reference": {"label": "@@//wheels:local_univ-1.0.0-py3-none-any.whl"},
                    "wheel_mods": {"patches": ["@@//patches:local_only.patch"]},
                },
            ],
        },
        "mixed@1.0.0": {
            "name": "mixed",
            "version": "1.0.0",
            "wheel_candidates": [
                {
                    "filename": "mixed-1.0.0-cp312-cp312-manylinux_2_17_x86_64.whl",
                    "file_reference": {"label": "@@//wheels:mixed_linux.whl"},
                    "wheel_mods": {"patches": ["@@//patches:local_only.patch"]},
                },
                {
                    "filename": "mixed-1.0.0-cp312-cp312-macosx_14_0_arm64.whl",
                    "file_reference": {"key": "k_mixed_mac"},
                    "wheel_mods": {"patches": ["@@//patches:b.patch", "@@//patches:a.patch"]},
                },
                {
                    "filename": "mixed-1.0.0-cp312-cp312-win_amd64.whl",
                    "file_reference": {"key": "k_mixed_win"},
                    "wheel_mods": {"patches": ["@@//patches:a.patch"]},
                },
            ],
        },
    }
    wtm = {
        ("local-univ@1.0.0", "local_univ-1.0.0-py3-none-any.whl"): "@w_local_univ_11111111//:wheel",
        ("mixed@1.0.0", "mixed-1.0.0-cp312-cp312-manylinux_2_17_x86_64.whl"): "@w_mixed_22222222//:wheel",
        ("mixed@1.0.0", "mixed-1.0.0-cp312-cp312-macosx_14_0_arm64.whl"): "@w_mixed_33333333//:wheel",
        ("mixed@1.0.0", "mixed-1.0.0-cp312-cp312-win_amd64.whl"): "@w_mixed_44444444//:wheel",
        ("tagged-patched@1.0.0", "tagged_patched-1.0.0-py3-none-any.whl"): "@w_tagged_55555555//:wheel",
    }
    pkgs["tagged-patched@1.0.0"] = {
        "name": "tagged-patched",
        "version": "1.0.0",
        "wheel_library_tags": ["local"],
        "wheel_candidates": [
            {
                "filename": "tagged_patched-1.0.0-py3-none-any.whl",
                "file_reference": {"key": "k_tp"},
                "wheel_mods": {"patches": ["@@//patches:b.patch", "@@//patches:a.patch"]},
            },
        ],
    }
    spokes = build_spoke_payloads("ws", "ws__state", pkgs, {}, {}, assign_fork_slots(pkgs), wheel_target_map = wtm)

    local_build = render_spoke_build(spokes["local-univ"].payload)
    env.expect.that_bool("pycross_lazy_wheel_alias" in local_build).equals(False)
    env.expect.that_bool("_install_sel" in local_build).equals(False)
    env.expect.that_str(local_build).contains('actual = "@w_local_univ_11111111//:wheel",')
    env.expect.that_str(local_build).contains('actual = "@w_local_univ_11111111//:install",')
    env.expect.that_bool("local_only.patch" in local_build).equals(False)

    mixed_build = render_spoke_build(spokes["mixed"].payload)
    env.expect.that_str(mixed_build).contains('load("@rules_pycross//pycross/private:lazy_alias.bzl", "pycross_lazy_wheel_alias")')
    for target_name, suffix in (("_wheel_sel", "wheel"), ("_install_sel", "install")):
        env.expect.that_str(mixed_build).contains(
            "pycross_lazy_wheel_alias(\n" +
            '    name = "{}",\n'.format(target_name) +
            "    wheels = {\n" +
            '        ":_wheel_cs_mixed_1_0_0_cp312_cp312_macosx_14_0_arm64_whl": "@w_mixed_33333333//:{}",\n'.format(suffix) +
            '        ":_wheel_cs_mixed_1_0_0_cp312_cp312_win_amd64_whl": "@w_mixed_44444444//:{}",\n'.format(suffix) +
            "    },\n" +
            "    eager = {\n" +
            '        ":_wheel_cs_mixed_1_0_0_cp312_cp312_manylinux_2_17_x86_64_whl": "@w_mixed_22222222//:{}",\n'.format(suffix) +
            "    },\n" +
            '    fallback = "@rules_pycross//pycross/private:no_match_error",\n' +
            "    patches = select({\n" +
            '        ":_wheel_cs_mixed_1_0_0_cp312_cp312_macosx_14_0_arm64_whl": ["@@//patches:a.patch", "@@//patches:b.patch"],\n' +
            '        ":_wheel_cs_mixed_1_0_0_cp312_cp312_win_amd64_whl": ["@@//patches:a.patch"],\n' +
            '        "//conditions:default": [],\n' +
            "    }),",
        )
    env.expect.that_bool("local_only.patch" in mixed_build).equals(False)

    # Single universal remote wheel with wheel_library_tags emits only _wheel_sel with a plain sorted patches list.
    tp_build = render_spoke_build(spokes["tagged-patched"].payload)
    env.expect.that_bool("_install_sel" in tp_build).equals(False)
    env.expect.that_str(tp_build).contains(
        "    patches = [\n" +
        '        "@@//patches:a.patch",\n' +
        '        "@@//patches:b.patch",\n' +
        "    ],",
    )

def _test_lazy_wheel_alias_spoke_rendering(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_lazy_wheel_alias_spoke_rendering_impl)

def hub_and_spoke_test_suite(name):
    test_suite(
        name = name,
        tests = [
            _test_state_repo_rendering,
            _test_workspace_reset_states_parity,
            _test_spoke_version_invariance_and_cycles,
            _test_spoke_hooks_shim_and_aliases,
            _test_member_markers_and_version_free_slim,
            _test_slim_member_lock_env_packages,
            _test_review_edge_cases,
            _test_shared_install_spoke_rendering,
            _test_lazy_wheel_alias_spoke_rendering,
        ],
    )
