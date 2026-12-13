"""Member-local `_markers/BUILD.bazel` generation for thin package repos.

Renders deduplicated `pycross_pin_resolver` targets (plus `pycross_pin_mm_slot`
projections for variant-bearing pins used in `modules_mapping`) and
`pycross_pep508_evaluator` targets for flat-environment (`env_packages`) locks.
Keeping these resolvers local to each thin repo ensures `@<ws>__state` stays
invariant when a member changes its root markers or forks.
"""

load("//pycross/private:build_text.bzl", "flag_setting")
load(
    "//pycross/private:lock_contract.bzl",
    "marker_match_target_name",
    "pin_mm_slot_eval_name",
    "pin_mm_slot_setting_name",
    "pin_no_variant_setting_name",
    "pin_omitted_setting_name",
    "pin_slot_setting_name",
    "state_variant_state_label",
)
load("//pycross/private:util.bzl", "marker_evaluator_name")
load("//pycross/private:variant_util.bzl", "has_variant_token")

def _render_pep508_evaluator(lines, eval_name, expr, setting_name, variant_state_lbl):
    lines.extend([
        "pycross_pep508_evaluator(",
        "    name = {},".format(json.encode(eval_name)),
        "    expr = {},".format(json.encode(expr)),
    ])
    if variant_state_lbl and has_variant_token(expr):
        lines.append("    variants = [{}],".format(json.encode(variant_state_lbl)))
    lines.extend([")", ""])
    lines.extend(flag_setting(setting_name, ":" + eval_name, "true"))

def _render_pin_resolver(lines, spec, variant_state_lbl):
    name = spec.name
    lines.extend([
        "pycross_pin_resolver(",
        "    name = {},".format(json.encode(name)),
        "    rules = [",
    ])
    for rule in spec.rules:
        lines.append("        {},".format(json.encode(json.encode(rule))))
    lines.append("    ],")
    if spec.touched_sets:
        lines.append("    touched_sets = [")
        for s in spec.touched_sets:
            lines.append("        {},".format(json.encode(s)))
        lines.append("    ],")
    if spec.fallback:
        lines.append("    fallback = {},".format(json.encode(spec.fallback)))
    if spec.fallback_rules:
        lines.append("    fallback_rules = [")
        for fb_rule in spec.fallback_rules:
            lines.append("        {},".format(json.encode(json.encode(fb_rule))))
        lines.append("    ],")
    if variant_state_lbl and spec.uses_variants:
        lines.append("    variants = [{}],".format(json.encode(variant_state_lbl)))
    lines.extend([")", ""])

    for idx in range(spec.num_slots):
        lines.extend(flag_setting(pin_slot_setting_name(name, idx), ":" + name, str(idx)))

    if not spec.fallback:
        for set_idx, set_suffix in enumerate(spec.touched_sets):
            lines.extend(flag_setting(
                pin_no_variant_setting_name(name, set_idx),
                ":" + name,
                "_no_variant_" + set_suffix,
            ))

    if spec.uses_variants and spec.can_omit:
        lines.extend(flag_setting(pin_omitted_setting_name(name), ":" + name, "_omitted"))

    if spec.needs_mm and spec.uses_variants:
        for idx in range(spec.num_slots):
            eval_name = pin_mm_slot_eval_name(name, idx)
            lines.extend([
                "pycross_pin_mm_slot(",
                "    name = {},".format(json.encode(eval_name)),
                "    resolver = {},".format(json.encode(":" + name)),
                "    slot = {},".format(json.encode(str(idx))),
                ")",
                "",
            ])
            lines.extend(flag_setting(pin_mm_slot_setting_name(name, idx), ":" + eval_name, "true"))

def render_member_markers_build(resolvers, state_repo, has_variants = False, env_packages = None):
    """Render `_markers/BUILD.bazel` for a thin package repo, or None if unused.

    Args:
        resolvers: Dict `{resolver_name: spec}` collected by `compile_pin_plan`.
        state_repo: Apparent name of the workspace's `@<ws>__state` repo.
        has_variants: Whether the workspace defines variant sets in `@<ws>__state`.
        env_packages: Optional `{slot_key: env_marker}` dict for flat-environment locks.

    Returns:
        Generated `_markers/BUILD.bazel` string, or None if no resolvers or evaluators are needed.
    """
    unique_env = {}
    for m in (env_packages or {}).values():
        if m:
            unique_env[m] = True

    resolvers = resolvers or {}
    if not unique_env and not resolvers:
        return None

    variant_state_lbl = state_variant_state_label(state_repo) if has_variants else ""
    needs_mm_slot = False
    body = []

    for marker_str in sorted(unique_env.keys()):
        eval_name = marker_evaluator_name(marker_str, "")
        _render_pep508_evaluator(
            body,
            eval_name,
            marker_str,
            marker_match_target_name(eval_name),
            variant_state_lbl,
        )

    for resolver_name in sorted(resolvers.keys()):
        spec = resolvers[resolver_name]
        if spec.needs_mm and spec.uses_variants:
            needs_mm_slot = True
        _render_pin_resolver(body, spec, variant_state_lbl)

    header = []
    if unique_env:
        header.append('load("@rules_pycross//pycross/private:pep508_evaluator.bzl", "pycross_pep508_evaluator")')
    if resolvers:
        syms = ['"pycross_pin_mm_slot"', '"pycross_pin_resolver"'] if needs_mm_slot else ['"pycross_pin_resolver"']
        header.append('load("@rules_pycross//pycross/private:pin_resolver.bzl", {})'.format(", ".join(syms)))
    if header:
        header.append("")
    header.extend([
        'package(default_visibility = ["//:__subpackages__"])',
        "",
    ])
    return "\n".join(header + body) + "\n"
