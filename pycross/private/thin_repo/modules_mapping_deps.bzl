"""Conditional deps computation for `pycross_modules_mapping` in thin package repos."""

load("//pycross/private:build_text.bzl", "config_setting_group", "deps_plus_selects")
load(
    "//pycross/private:lock_contract.bzl",
    "member_pin_mm_slot_label",
    "member_pin_slot_label",
    "slot_key_id",
    "spoke_slot_label",
)
load(":common.bzl", "is_key_wheel_platform_specific", "is_key_wheel_unavailable")

def modules_mapping_deps(pin_plans, packages, workspace_name):
    """Compute conditional `deps` lines for `pycross_modules_mapping`.

    Unconditional pins attach directly as static deps. Variant-free conditional
    pins switch on `//_markers:_pin_<h>_<i>`, while variant-bearing pins switch
    on `//_markers:_pin_<h>_mm_<i>` (which narrows to the active/pinned/defaulted
    variant when selected and unions marker-filtered plausible slots when open).

    Args:
        pin_plans: Dict `{pin_name: pin_plan}` compiled by `compile_pin_plan`.
        packages: Slimmed member packages dict keyed by slot key.
        workspace_name: Workspace name.

    Returns:
        `struct(deps_lines, extra_target_lines, maybe_mapping_targets, needs_selects)`.
    """
    maybe_mapping_targets = {}  # maybe_name -> (slot_key, spoke_raw_label)
    unconditional = {}  # dep_label -> True
    conditional = {}  # dep_label -> {cond_label: True}

    def _raw_or_maybe(slot_key):
        spoke_label = spoke_slot_label(workspace_name, slot_key, "raw")
        if is_key_wheel_platform_specific(packages, slot_key):
            maybe_name = slot_key_id(slot_key)
            maybe_mapping_targets[maybe_name] = (slot_key, spoke_label)
            return "//__maybe:%s" % maybe_name
        return spoke_label

    for pin_name in sorted(pin_plans.keys()):
        plan = pin_plans[pin_name]
        if plan.unconditional != None:
            if not is_key_wheel_unavailable(packages, plan.unconditional):
                unconditional[_raw_or_maybe(plan.unconditional)] = True
            continue
        for idx, slot_key in enumerate(plan.slots):
            if is_key_wheel_unavailable(packages, slot_key):
                continue
            dep_label = _raw_or_maybe(slot_key)
            cond = (
                member_pin_mm_slot_label(plan.resolver, idx) if plan.has_variants else member_pin_slot_label(plan.resolver, idx)
            )
            conditional.setdefault(dep_label, {})[cond] = True

    extra_target_lines = []
    emitted_any_groups = {}
    by_cond = {}  # condition_label -> [dep_label, ...]
    for dep_label in sorted(conditional.keys()):
        if dep_label in unconditional:
            continue
        conds = sorted(conditional[dep_label].keys())
        if len(conds) == 1:
            group_cond = conds[0]
        else:
            conds_key = tuple(conds)
            if conds_key not in emitted_any_groups:
                any_name = "_mm_any_%x" % (hash("|".join(conds)) & 0xffffffff)
                emitted_any_groups[conds_key] = any_name
                extra_target_lines.extend(config_setting_group(any_name, "match_any", conds))
            group_cond = ":{}".format(emitted_any_groups[conds_key])
        by_cond.setdefault(group_cond, []).append(dep_label)

    deps_lines = deps_plus_selects(
        "deps",
        sorted(unconditional.keys()),
        by_cond,
        indent = 1,
        inline_values = False,
        trailing_comma = True,
    )

    return struct(
        deps_lines = deps_lines,
        extra_target_lines = extra_target_lines,
        maybe_mapping_targets = maybe_mapping_targets,
        needs_selects = bool(extra_target_lines),
    )
