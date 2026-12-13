"""Tests for pycross_pin_resolver, pycross_pin_mm_slot, and VariantStateInfo open/excluded state."""

load("@bazel_skylib//rules:common_settings.bzl", "bool_flag", "string_flag")
load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:truth.bzl", "matching")
load("@rules_testing//lib:util.bzl", "util")

# buildifier: disable=bzl-visibility
load("//pycross/private:pin_resolver.bzl", "pycross_pin_mm_slot", "pycross_pin_resolver", "resolve_pin_rules")

# buildifier: disable=bzl-visibility
load("//pycross/private:providers.bzl", "PinResolutionInfo", "VariantStateInfo")

# buildifier: disable=bzl-visibility
load("//pycross/private:variant_resolver.bzl", "variant_state")

# buildifier: disable=bzl-visibility
load("//pycross/private:variant_util.bzl", "has_variant_token", "marker_has_env_predicates", "merge_variant_state")

_ProbeInfo = provider(
    doc = "Test probe provider capturing resolved slot and mm_slot states.",
    fields = ["value", "mm_0", "mm_1", "mm_2"],
)

def _probe_impl(ctx):
    return [
        _ProbeInfo(
            value = ctx.attr.value,
            mm_0 = ctx.attr.mm_0,
            mm_1 = ctx.attr.mm_1,
            mm_2 = ctx.attr.mm_2,
        ),
    ]

_probe = rule(
    implementation = _probe_impl,
    attrs = {
        "mm_0": attr.string(default = ""),
        "mm_1": attr.string(default = ""),
        "mm_2": attr.string(default = ""),
        "value": attr.string(mandatory = True),
    },
)

def _vstate(sets = {}, active_items = {}, excluded_items = {}, open_sets = {}):
    return struct(
        sets = sets,
        active_items = active_items,
        excluded_items = excluded_items,
        open_sets = open_sets,
    )

# ── Pure resolve_pin_rules tests ─────────────────────────────────────

# buildifier: disable=unused-variable
def _test_resolve_pin_rules_precedence_and_shapes_impl(env, target):
    """Variant precedence, asymmetric markers, overlapping sets, fallbacks, and mm_slots."""

    # 1. Variant rule beats plain variant-marker rule without ambiguity.
    s_ab = "a_b"
    rules_asym = [
        ["a", "", "0"],
        ["", "extra == '__variant_a'", "0"],
        ["", "extra != '__variant_a'", "1"],
    ]
    a_state = _vstate(sets = {s_ab: "a"}, active_items = {"a": True}, excluded_items = {"b": True})
    b_state = _vstate(sets = {s_ab: "b"}, active_items = {"b": True}, excluded_items = {"a": True})
    open_ab = _vstate(sets = {s_ab: ""}, open_sets = {s_ab: ["a", "b"]})

    env.expect.that_str(resolve_pin_rules(rules_asym, [s_ab], "", {"extra": ["", "__variant_a"]}, a_state).value).equals("0")
    env.expect.that_str(resolve_pin_rules(rules_asym, [s_ab], "", {"extra": ["", "__variant_b"]}, b_state).value).equals("1")
    env.expect.that_str(resolve_pin_rules(rules_asym, [s_ab], "", {"extra": ""}, open_ab).value).equals("_no_variant_" + s_ab)

    # Without touched_sets (unconflicted member), plain variant-marker rule resolves cleanly when unselected.
    env.expect.that_str(resolve_pin_rules(rules_asym[1:], [], "", {"extra": ""}, open_ab).value).equals("1")

    # 2. Conflict-free plain rule beats _no_variant when unselected (@everything//six shape).
    rules_shared = [["a", "", "0"], ["", "", "0"]]
    env.expect.that_str(resolve_pin_rules(rules_shared, [s_ab], "", {"extra": ""}, open_ab).value).equals("0")

    # 3. Asymmetric per-variant markers (e.g. cpu unconditional vs vllm linux-only):
    #    env-marker failure under active variant returns _omitted, while variant exclusion returns _unavailable.
    rules_peft = [
        ["cpu", "", "0"],
        ["vllm", "sys_platform == 'linux'", "1"],
    ]
    s_cv = "cpu_vllm"
    cpu_state = _vstate(sets = {s_cv: "cpu"}, active_items = {"cpu": True}, excluded_items = {"vllm": True})
    vllm_state = _vstate(sets = {s_cv: "vllm"}, active_items = {"vllm": True}, excluded_items = {"cpu": True})
    env.expect.that_str(resolve_pin_rules(rules_peft, [s_cv], "", {"sys_platform": "linux", "extra": ["", "__variant_vllm"]}, vllm_state).value).equals("1")
    res_peft_darwin = resolve_pin_rules(rules_peft, [s_cv], "", {"sys_platform": "darwin", "extra": ["", "__variant_vllm"]}, vllm_state)
    env.expect.that_str(res_peft_darwin.value).equals("_omitted")
    env.expect.that_dict(res_peft_darwin.mm_slots).contains_exactly({})
    env.expect.that_str(resolve_pin_rules([["vllm", "sys_platform == 'linux'", "0"]], [s_cv], "", {"sys_platform": "darwin", "extra": ["", "__variant_cpu"]}, cpu_state).value).equals("_unavailable")

    # Plain rules combining variant tokens with env markers distinguish variant exclusion from env omission.
    rules_vp_pos = [["", "extra == '__variant_a' and sys_platform == 'linux'", "0"]]
    rules_vp_neg = [["", "extra != '__variant_a' and sys_platform == 'linux'", "0"]]
    env.expect.that_str(resolve_pin_rules(rules_vp_pos, [s_ab], "", {"sys_platform": "darwin", "extra": ["", "__variant_b"]}, b_state).value).equals("_unavailable")
    env.expect.that_str(resolve_pin_rules(rules_vp_pos, [s_ab], "", {"sys_platform": "darwin", "extra": ["", "__variant_a"]}, a_state).value).equals("_omitted")
    env.expect.that_str(resolve_pin_rules(rules_vp_neg, [s_ab], "", {"sys_platform": "darwin", "extra": ["", "__variant_b"]}, b_state).value).equals("_omitted")

    env.expect.that_bool(marker_has_env_predicates("")).equals(False)
    env.expect.that_bool(marker_has_env_predicates("extra != '__variant_a'")).equals(False)
    env.expect.that_bool(marker_has_env_predicates("sys_platform == 'linux'")).equals(True)
    env.expect.that_bool(marker_has_env_predicates("extra != '__variant_a' and sys_platform == 'linux'")).equals(True)

    # 4. Overlapping sets [[a, b], [b, c]] under --variants=c: b is excluded so [a, b] is NOT open -> _unavailable.
    rules_b_only = [["b", "", "0"]]
    c_active_state = _vstate(
        sets = {"a_b": "", "b_c": "c"},
        active_items = {"c": True},
        excluded_items = {"b": True},
        open_sets = {},
    )
    res_narrowed = resolve_pin_rules(rules_b_only, ["a_b", "b_c"], "", {"extra": ["", "__variant_c"]}, c_active_state)
    env.expect.that_str(res_narrowed.value).equals("_unavailable")
    env.expect.that_dict(res_narrowed.mm_slots).contains_exactly({})

    # 5. Fallback (<ws>__build) beats _no_variant and never collides with variant_plain rules.
    rules_build = [
        ["a", "", "0"],
        ["", "extra != '__variant_a'", "1"],
    ]
    env.expect.that_str(resolve_pin_rules(rules_build, [s_ab], "1", {"extra": ""}, open_ab).value).equals("1")
    env.expect.that_str(resolve_pin_rules(rules_build, [s_ab], "1", {"extra": ["", "__variant_a"]}, a_state).value).equals("0")
    env.expect.that_str(resolve_pin_rules(rules_build, [s_ab], "0", {"extra": ["", "__variant_b"]}, b_state).value).equals("1")

    # 6. mm_slots under _no_variant filters by platform markers and excluded_items.
    rules_mm = [
        ["a", "sys_platform == 'linux'", "0"],
        ["b", "sys_platform == 'win32'", "1"],
        ["c", "sys_platform == 'linux'", "2"],
    ]
    open_abc = _vstate(
        sets = {"a_b_c": ""},
        excluded_items = {"c": True},
        open_sets = {"a_b_c": ["a", "b"]},
    )
    res_mm = resolve_pin_rules(rules_mm, ["a_b_c"], "", {"sys_platform": "linux", "extra": ""}, open_abc)
    env.expect.that_str(res_mm.value).equals("_no_variant_a_b_c")
    env.expect.that_dict(res_mm.mm_slots).contains_exactly({"0": True})

def _test_resolve_pin_rules_precedence_and_shapes(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_resolve_pin_rules_precedence_and_shapes_impl)

# buildifier: disable=unused-variable
def _test_resolve_pin_rules_multiset_and_fallbacks_impl(env, target):
    """Multi-set partial selection, conditional fallback_rules, and multi-open-set mm_slots."""

    # 1. 3-set overlapping chain [[g-a, g-b], [g-a, x], [x, y]] under --variants=y:
    # x is excluded, [g-a, x] has only g-a left (not open), [g-a, g-b] is still open.
    chain_y = _vstate(
        sets = {"ga_gb": "", "ga_x": "", "x_y": "y"},
        active_items = {"y": True},
        excluded_items = {"x": True},
        open_sets = {"ga_gb": ["g-a", "g-b"]},
    )
    rules_chain = [["x", "", "0"], ["g-a", "", "1"], ["g-b", "", "2"]]
    res_chain = resolve_pin_rules(rules_chain, ["ga_gb", "ga_x", "x_y"], "", {"extra": ["", "__variant_y"]}, chain_y)
    env.expect.that_str(res_chain.value).equals("_no_variant_ga_gb")
    env.expect.that_dict(res_chain.mm_slots).contains_exactly({"1": True, "2": True})

    # 2. Orthogonal sets [[a, b], [c, d]] under --variants=d: [a, b] stays open.
    ortho_d = _vstate(
        sets = {"a_b": "", "c_d": "d"},
        active_items = {"d": True},
        excluded_items = {"c": True},
        open_sets = {"a_b": ["a", "b"]},
    )
    rules_ortho = [["a", "", "0"], ["b", "", "1"], ["c", "", "2"]]
    res_ortho = resolve_pin_rules(rules_ortho, ["a_b", "c_d"], "", {"extra": ["", "__variant_d"]}, ortho_d)
    env.expect.that_str(res_ortho.value).equals("_no_variant_a_b")
    env.expect.that_dict(res_ortho.mm_slots).contains_exactly({"0": True, "1": True})

    # 3. 3-item overlapping set [[a, b, e], [b, c]] under --variants=c:
    # b is excluded while [a, b, e] stays open with [a, e].
    # A b-only pin has no live variants in [a, e] -> _unavailable;
    # a pin mentioning a and b still needs a choice between a and e -> _no_variant_a_b_e.
    three_c = _vstate(
        sets = {"a_b_e": "", "b_c": "c"},
        active_items = {"c": True},
        excluded_items = {"b": True},
        open_sets = {"a_b_e": ["a", "e"]},
    )
    env.expect.that_str(resolve_pin_rules([["b", "", "0"]], ["a_b_e", "b_c"], "", {"extra": ["", "__variant_c"]}, three_c).value).equals("_unavailable")
    res_three = resolve_pin_rules(
        [["a", "", "0"], ["b", "", "1"], ["", "extra != '__variant_a'", "2"]],
        ["a_b_e", "b_c"],
        "",
        {"extra": ["", "__variant_c"]},
        three_c,
    )
    env.expect.that_str(res_three.value).equals("_no_variant_a_b_e")
    env.expect.that_dict(res_three.mm_slots).contains_exactly({"0": True, "2": True})

    # 4. Conditional fallback_rules: primary beats fallback, fallback beats _omitted.
    rules_primary = [["", "sys_platform == 'linux' and python_version ~= '3.10'", "0"]]
    fb_rules = [["sys_platform == 'linux'", "1"]]
    env.expect.that_str(resolve_pin_rules(
        rules_primary,
        [],
        "",
        {"sys_platform": "linux", "python_version": "3.10", "extra": ""},
        fallback_rules = fb_rules,
    ).value).equals("0")
    env.expect.that_str(resolve_pin_rules(
        rules_primary,
        [],
        "",
        {"sys_platform": "linux", "python_version": "3.9", "extra": ""},
        fallback_rules = fb_rules,
    ).value).equals("1")
    env.expect.that_str(resolve_pin_rules(
        rules_primary,
        [],
        "",
        {"sys_platform": "win32", "python_version": "3.9", "extra": ""},
        fallback_rules = fb_rules,
    ).value).equals("_omitted")

    # Conflict-free fallback_rules beat _no_variant while open; __variant_-bearing ones yield.
    open_ab = _vstate(sets = {"a_b": ""}, open_sets = {"a_b": ["a", "b"]})
    env.expect.that_str(resolve_pin_rules(
        [["a", "", "0"]],
        ["a_b"],
        "",
        {"sys_platform": "linux", "extra": ""},
        open_ab,
        fallback_rules = [["sys_platform == 'linux'", "1"]],
    ).value).equals("1")
    env.expect.that_str(resolve_pin_rules(
        [["a", "", "0"]],
        ["a_b"],
        "",
        {"sys_platform": "linux", "extra": ""},
        open_ab,
        fallback_rules = [["extra != '__variant_a'", "1"]],
    ).value).equals("_no_variant_a_b")

    # Normalized `-variant-` spelling (from markers.to_string) is classified identically.
    env.expect.that_bool(has_variant_token("extra == '__variant_extra_a'")).equals(True)
    env.expect.that_bool(has_variant_token('extra != "-variant-extra-a"')).equals(True)
    env.expect.that_bool(has_variant_token("sys_platform == 'linux'")).equals(False)
    env.expect.that_str(resolve_pin_rules(
        [["a", "", "0"]],
        ["a_b"],
        "",
        {"sys_platform": "linux", "extra": ""},
        open_ab,
        fallback_rules = [['extra != "-variant-a"', "1"]],
    ).value).equals("_no_variant_a_b")

    # 5. mm_slots under _no_variant with two open sets and negative variant_plain rules:
    # - slot 0 (variant a + extra == __variant_c) and slot 1 (a and c) are satisfiable
    # - slot 2 (extra != a and extra != b) contradicts open set [a, b] -> excluded
    # - slot 3 (win32 and a) fails concrete platform check on linux -> excluded
    two_open = _vstate(
        sets = {"a_b": "", "c_d": ""},
        open_sets = {"a_b": ["a", "b"], "c_d": ["c", "d"]},
    )
    res_two = resolve_pin_rules(
        [
            ["a", "extra == '__variant_c'", "0"],
            ["", "extra == '__variant_a' and extra == '__variant_c'", "1"],
            ["", "extra != '__variant_a' and extra != '__variant_b'", "2"],
            ["", "sys_platform == 'win32' and extra == '__variant_a'", "3"],
        ],
        ["a_b", "c_d"],
        "",
        {"sys_platform": "linux", "extra": ""},
        two_open,
    )
    env.expect.that_str(res_two.value).equals("_no_variant_a_b")
    env.expect.that_dict(res_two.mm_slots).contains_exactly({"0": True, "1": True})

def _test_resolve_pin_rules_multiset_and_fallbacks(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_resolve_pin_rules_multiset_and_fallbacks_impl)

# ── Ambiguity fail() tests ───────────────────────────────────────────

def _ambiguous_resolver_subject_impl(ctx):
    if ctx.attr.mode == "plain":
        resolve_pin_rules(
            [["", "sys_platform == 'linux'", "0"], ["", "", "1"]],
            [],
            "",
            {"sys_platform": "linux", "extra": ""},
            label = "//pkg:ambig_plain",
        )
    else:
        resolve_pin_rules(
            [["a", "", "0"], ["a", "", "1"]],
            ["a_b"],
            "",
            {"extra": ["", "__variant_a"]},
            _vstate(sets = {"a_b": "a"}, active_items = {"a": True}),
            label = "//pkg:ambig",
        )
    return []

_ambiguous_resolver_subject = rule(
    implementation = _ambiguous_resolver_subject_impl,
    attrs = {"mode": attr.string(default = "variant")},
)

def _test_resolve_pin_rules_ambiguous_fails_impl(env, target):
    env.expect.that_target(target).failures().contains_predicate(
        matching.contains(
            "Ambiguous pin resolution for //pkg:ambig: matched multiple slots 0, 1 (slot 0: (variant=a); slot 1: (variant=a))",
        ),
    )

def _test_resolve_pin_rules_plain_ambiguous_fails_impl(env, target):
    env.expect.that_target(target).failures().contains_predicate(
        matching.contains(
            'Ambiguous pin resolution for //pkg:ambig_plain: matched multiple slots 0, 1 (slot 0: (marker="sys_platform == \'linux\'"); slot 1: (unconditional))',
        ),
    )

def _test_resolve_pin_rules_ambiguous_fails(name):
    util.helper_target(_ambiguous_resolver_subject, name = name + "_subject")
    util.helper_target(_ambiguous_resolver_subject, name = name + "_plain_subject", mode = "plain")
    analysis_test(
        name = name + "_variant",
        target = ":" + name + "_subject",
        expect_failure = True,
        impl = _test_resolve_pin_rules_ambiguous_fails_impl,
    )
    analysis_test(
        name = name + "_plain",
        target = ":" + name + "_plain_subject",
        expect_failure = True,
        impl = _test_resolve_pin_rules_plain_ambiguous_fails_impl,
    )
    native.test_suite(
        name = name,
        tests = [":" + name + "_variant", ":" + name + "_plain"],
    )

# ── Rule-level pycross_pin_resolver + pycross_pin_mm_slot tests ──────

def _wire_pin_resolver_fixture(name, sets, flags, rules, touched_sets, fallback = "", state_overrides = None):
    state_flag = name + "_state_flag"
    string_flag(
        name = state_flag,
        build_setting_default = merge_variant_state("", state_overrides or {}),
    )
    state_target = name + "_vstate"
    variant_state(
        name = state_target,
        state = ":" + state_flag,
        sets = sets,
        flags = flags,
        tags = ["manual"],
    )
    resolver = name + "_resolver"
    pycross_pin_resolver(
        name = resolver,
        rules = [json.encode(r) for r in rules],
        touched_sets = touched_sets,
        fallback = fallback,
        variants = [":" + state_target],
        tags = ["manual"],
    )

    branches = {}
    for idx in range(3):
        cs = "{}_slot_{}".format(name, idx)
        native.config_setting(
            name = cs,
            flag_values = {":" + resolver: str(idx)},
            tags = ["manual"],
        )
        branches[":" + cs] = "slot_" + str(idx)
    for set_idx, set_suffix in enumerate(touched_sets):
        cs = "{}_nv_{}".format(name, set_idx)
        native.config_setting(
            name = cs,
            flag_values = {":" + resolver: "_no_variant_" + set_suffix},
            tags = ["manual"],
        )
        branches[":" + cs] = "no_variant_" + set_suffix
    omitted_cs = name + "_omitted_cs"
    native.config_setting(
        name = omitted_cs,
        flag_values = {":" + resolver: "_omitted"},
        tags = ["manual"],
    )
    branches[":" + omitted_cs] = "omitted"
    branches["//conditions:default"] = "unavailable"

    mm_selects = {}
    for idx in range(3):
        mm_eval = "{}_mm_eval_{}".format(name, idx)
        pycross_pin_mm_slot(
            name = mm_eval,
            resolver = ":" + resolver,
            slot = str(idx),
            tags = ["manual"],
        )
        mm_cs = "{}_mm_cs_{}".format(name, idx)
        native.config_setting(
            name = mm_cs,
            flag_values = {":" + mm_eval: "true"},
            tags = ["manual"],
        )
        mm_selects["mm_" + str(idx)] = select({
            ":" + mm_cs: "included",
            "//conditions:default": "excluded",
        })

    _probe(
        name = name + "_probe",
        value = select(branches),
        tags = ["manual"],
        **mm_selects
    )
    return state_target, resolver, name + "_probe"

def _test_pin_resolver_rule_selected_and_open_impl(env, target):
    info = target[_ProbeInfo]
    env.expect.that_str(info.value).equals("slot_0")
    env.expect.that_str(info.mm_0).equals("included")
    env.expect.that_str(info.mm_1).equals("excluded")
    env.expect.that_str(info.mm_2).equals("excluded")

def _test_pin_resolver_rule_open_unions_mm_impl(env, target):
    info = target[_ProbeInfo]
    env.expect.that_str(info.value).equals("no_variant_s")
    env.expect.that_str(info.mm_0).equals("included")
    env.expect.that_str(info.mm_1).equals("included")

    # Slot 2 has an unsatisfiable platform marker, so mm_slot filters it out even while open.
    env.expect.that_str(info.mm_2).equals("excluded")

def _test_pin_resolver_rule_selected_and_open(name):
    bool_flag(name = name + "_flag_a", build_setting_default = False)
    bool_flag(name = name + "_flag_b", build_setting_default = False)
    _, _, probe = _wire_pin_resolver_fixture(
        name,
        sets = {"s": ["a", "b"]},
        flags = {
            ":" + name + "_flag_a": "a",
            ":" + name + "_flag_b": "b",
        },
        rules = [
            ["a", "", "0"],
            ["b", "", "1"],
            ["b", "sys_platform == 'definitely_nonexistent_os'", "2"],
        ],
        touched_sets = ["s"],
    )
    analysis_test(
        name = name + "_selected",
        target = ":" + probe,
        impl = _test_pin_resolver_rule_selected_and_open_impl,
        config_settings = {
            str(Label(":" + name + "_flag_a")): True,
        },
    )
    analysis_test(
        name = name + "_open",
        target = ":" + probe,
        impl = _test_pin_resolver_rule_open_unions_mm_impl,
    )
    native.test_suite(
        name = name,
        tests = [":" + name + "_selected", ":" + name + "_open"],
    )

def _test_pin_resolver_overlapping_narrowed_vstate_impl(env, target):
    vinfo = target[VariantStateInfo]
    env.expect.that_dict(vinfo.sets).contains_exactly({"a_b": "", "b_c": "c"})
    env.expect.that_dict(vinfo.excluded_items).contains_exactly({"b": True})
    env.expect.that_dict(vinfo.open_sets).contains_exactly({})

def _test_pin_resolver_overlapping_narrowed_probe_impl(env, target):
    info = target[_ProbeInfo]
    env.expect.that_str(info.value).equals("unavailable")
    env.expect.that_str(info.mm_0).equals("excluded")

def _test_pin_resolver_overlapping_narrowed(name):
    bool_flag(name = name + "_flag_a", build_setting_default = False)
    bool_flag(name = name + "_flag_b", build_setting_default = False)
    bool_flag(name = name + "_flag_c", build_setting_default = False)
    vstate_target, _, probe = _wire_pin_resolver_fixture(
        name,
        sets = {"a_b": ["a", "b"], "b_c": ["b", "c"]},
        flags = {
            ":" + name + "_flag_a": "a",
            ":" + name + "_flag_b": "b",
            ":" + name + "_flag_c": "c",
        },
        rules = [["b", "", "0"]],
        touched_sets = ["a_b", "b_c"],
    )
    analysis_test(
        name = name + "_vstate_check",
        target = ":" + vstate_target,
        impl = _test_pin_resolver_overlapping_narrowed_vstate_impl,
        config_settings = {
            str(Label(":" + name + "_flag_c")): True,
        },
    )
    analysis_test(
        name = name + "_probe_check",
        target = ":" + probe,
        impl = _test_pin_resolver_overlapping_narrowed_probe_impl,
        config_settings = {
            str(Label(":" + name + "_flag_c")): True,
        },
    )
    native.test_suite(
        name = name,
        tests = [":" + name + "_vstate_check", ":" + name + "_probe_check"],
    )

def _test_variant_state_usable_narrowing_vstate_impl(env, target):
    vinfo = target[VariantStateInfo]
    env.expect.that_dict(vinfo.sets).contains_exactly({"s1": "", "s2": ""})
    env.expect.that_dict(vinfo.excluded_items).contains_exactly({"a1": True, "a2": True})
    env.expect.that_dict(vinfo.open_sets).contains_exactly({"s2": ["b", "c"]})

def _test_variant_state_usable_narrowing_probe_impl(env, target):
    info = target[_ProbeInfo]
    env.expect.that_str(info.value).equals("unavailable")
    env.expect.that_str(info.mm_0).equals("excluded")

def _test_variant_state_usable_narrowing(name):
    """Usable narrowing (`u:<set>`) excludes unusable items and closes sets with < 2 usable choices."""
    vstate_target, _, probe = _wire_pin_resolver_fixture(
        name,
        sets = {"s1": ["a1", "a2", "b"], "s2": ["b", "c"]},
        flags = {},
        rules = [["a1", "", "0"]],
        touched_sets = ["s1"],
        state_overrides = {"u:s1": "b"},
    )
    analysis_test(
        name = name + "_vstate_check",
        target = ":" + vstate_target,
        impl = _test_variant_state_usable_narrowing_vstate_impl,
    )
    analysis_test(
        name = name + "_probe_check",
        target = ":" + probe,
        impl = _test_variant_state_usable_narrowing_probe_impl,
    )
    native.test_suite(
        name = name,
        tests = [":" + name + "_vstate_check", ":" + name + "_probe_check"],
    )

def _test_pin_resolver_rule_provider_impl(env, target):
    info = target[PinResolutionInfo]
    env.expect.that_dict(info.mm_slots).contains_exactly({"0": True})

def _test_pin_resolver_rule_provider(name):
    resolver = name + "_resolver"
    pycross_pin_resolver(
        name = resolver,
        rules = [json.encode(["", "", "0"])],
        tags = ["manual"],
    )
    analysis_test(
        name = name,
        target = ":" + resolver,
        impl = _test_pin_resolver_rule_provider_impl,
    )

def _test_pin_resolver_rule_omitted_vs_unavailable_omitted_impl(env, target):
    info = target[_ProbeInfo]
    env.expect.that_str(info.value).equals("omitted")
    env.expect.that_str(info.mm_0).equals("excluded")

def _test_pin_resolver_rule_omitted_vs_unavailable_unavail_impl(env, target):
    info = target[_ProbeInfo]
    env.expect.that_str(info.value).equals("unavailable")
    env.expect.that_str(info.mm_0).equals("excluded")

def _test_pin_resolver_rule_omitted_vs_unavailable(name):
    bool_flag(name = name + "_flag_a", build_setting_default = False)
    bool_flag(name = name + "_flag_b", build_setting_default = False)
    _, _, probe = _wire_pin_resolver_fixture(
        name,
        sets = {"s": ["a", "b"]},
        flags = {
            ":" + name + "_flag_a": "a",
            ":" + name + "_flag_b": "b",
        },
        rules = [["b", "sys_platform == 'definitely_nonexistent_os'", "0"]],
        touched_sets = ["s"],
    )
    analysis_test(
        name = name + "_omitted",
        target = ":" + probe,
        impl = _test_pin_resolver_rule_omitted_vs_unavailable_omitted_impl,
        config_settings = {
            str(Label(":" + name + "_flag_b")): True,
        },
    )
    analysis_test(
        name = name + "_unavailable",
        target = ":" + probe,
        impl = _test_pin_resolver_rule_omitted_vs_unavailable_unavail_impl,
        config_settings = {
            str(Label(":" + name + "_flag_a")): True,
        },
    )
    native.test_suite(
        name = name,
        tests = [":" + name + "_omitted", ":" + name + "_unavailable"],
    )

def pin_resolver_test_suite(name):
    test_suite(
        name = name,
        tests = [
            _test_resolve_pin_rules_precedence_and_shapes,
            _test_resolve_pin_rules_multiset_and_fallbacks,
            _test_resolve_pin_rules_ambiguous_fails,
            _test_pin_resolver_rule_selected_and_open,
            _test_pin_resolver_rule_omitted_vs_unavailable,
            _test_pin_resolver_overlapping_narrowed,
            _test_variant_state_usable_narrowing,
            _test_pin_resolver_rule_provider,
        ],
    )
