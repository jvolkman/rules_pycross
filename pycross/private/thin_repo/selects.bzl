"""Pin plan compilation and select() expression helpers for thin package repos."""

load("//pycross/private:build_text.bzl", "alias", "select_expr")
load(
    "//pycross/private:lock_contract.bzl",
    "member_pin_no_variant_label",
    "member_pin_omitted_label",
    "member_pin_slot_label",
    "pin_resolver_name",
    "state_unselected_label",
)
load("//pycross/private:util.bzl", "hex_hash8", "normalize_pin_rules", "pin_target_keys")
load("//pycross/private:variant_util.bzl", "has_variant_token", "marker_has_env_predicates")
load(":common.bzl", "NO_MATCH_ERROR_TARGET", "NO_VARIANT_PREFIX")

def _resolve_target_label(label_fn_or_prefix, key):
    if type(label_fn_or_prefix) == "string":
        return label_fn_or_prefix + key
    return label_fn_or_prefix(key)

def unselected_all_name(set_suffixes):
    """Return the deterministic `_unselected_all_<hash>` target name for `set_suffixes`."""
    return "_unselected_all_%x" % (hash("|".join(set_suffixes)) & 0xffffffff)

def unselected_condition(set_suffixes, state_repo, local_prefix = "//_variants:"):
    """Return the condition label matching when every conflict set is unselected.

    Used by `variants.bzl` for user-facing `_selected_<qname>` config_settings.

    Args:
        set_suffixes: Non-empty sequence of conflict set suffixes.
        state_repo: Apparent name of the workspace's `@<ws>__state` repo.
        local_prefix: Package prefix for local `_unselected_all_*` groups.

    Returns:
        Struct with `condition` (label string) and `groups` (dict of any local
        `config_setting_group` definitions to emit).
    """
    if len(set_suffixes) == 1:
        return struct(
            condition = state_unselected_label(state_repo, set_suffixes[0]),
            groups = {},
        )
    name = unselected_all_name(set_suffixes)
    return struct(
        condition = local_prefix + name,
        groups = {name: set_suffixes},
    )

def compile_pin_plan(pin_val, sets_by_qname, resolvers, needs_mm = False):
    """Compile a pin value (string or rule list) into a version-free plan and register its resolver.

    Deduplicates `pycross_pin_resolver` specs in `resolvers` by canonical
    `(rules, fallback_rules, touched_sets, fallback)` signature so pins with identical
    conditional patterns share one resolver target in `_markers/BUILD.bazel`.

    Args:
        pin_val: Bare slot key string or list of rule dicts (`target`, optional
            `variant`, `marker`, `fallback`).
        sets_by_qname: Dict `{variant_qname: [set_suffix, ...]}`.
        resolvers: Mutable dict `{resolver_name: spec}` populated in place.
        needs_mm: Whether `modules_mapping` reads this pin's resolver.

    Returns:
        `struct(unconditional, slots, resolver, touched_sets, fallback, has_variants, can_omit)`.
    """
    if type(pin_val) == "string":
        return struct(
            unconditional = pin_val,
            slots = [pin_val],
            resolver = None,
            touched_sets = [],
            fallback = "",
            has_variants = False,
            can_omit = False,
        )

    normalized = normalize_pin_rules(pin_val)
    if type(normalized) == "string":
        return struct(
            unconditional = normalized,
            slots = [normalized],
            resolver = None,
            touched_sets = [],
            fallback = "",
            has_variants = False,
            can_omit = False,
        )

    slots = sorted(pin_target_keys(normalized))
    target_to_idx = {t: str(i) for i, t in enumerate(slots)}
    rules = []
    fallback = ""
    fallback_rules = []
    set_counts = {}
    has_variant_rule = False
    has_variant_marker = False
    has_env_marker = False
    for r in normalized:
        target = r["target"]
        slot_idx = target_to_idx[target] if target else ""
        if not target:
            has_env_marker = True
        marker = r.get("marker", "")
        if has_variant_token(marker):
            has_variant_marker = True
        if not has_env_marker and marker_has_env_predicates(marker):
            has_env_marker = True
        if r.get("fallback"):
            if marker or not target:
                fallback_rules.append([marker, slot_idx])
            else:
                if fallback and fallback != slot_idx:
                    fail("Conflicting fallback slots {} and {} in pin plan".format(fallback, slot_idx))
                fallback = slot_idx
            continue
        variant = r.get("variant", "")
        if variant:
            has_variant_rule = True
            if target:
                for set_suffix in sets_by_qname.get(variant, []):
                    set_counts[set_suffix] = set_counts.get(set_suffix, 0) + 1
        rules.append([variant, marker, slot_idx])

    # Single-target unconditional fallback pins (e.g. `<ws>__build` tools) always
    # resolve to `slots[0]` on every platform and variant, so emit no resolver.
    if len(slots) == 1 and fallback == "0":
        return struct(
            unconditional = slots[0],
            slots = slots,
            resolver = None,
            touched_sets = [],
            fallback = "",
            has_variants = False,
            can_omit = False,
        )

    # All rules were pruned by workspace environment markers; omit with no resolver.
    if not slots:
        return struct(
            unconditional = None,
            slots = [],
            resolver = None,
            touched_sets = [],
            fallback = "",
            has_variants = False,
            can_omit = True,
        )

    canonical_rules = sorted(rules)
    canonical_fallback_rules = sorted(fallback_rules)
    touched_sets = [
        s
        for _, s in sorted([(-count, s) for s, count in set_counts.items()])
    ]
    uses_variants = bool(touched_sets) or has_variant_rule or has_variant_marker
    can_omit = (not fallback) and has_env_marker

    sig_payload = {
        "f": fallback,
        "r": canonical_rules,
        "s": touched_sets,
    }
    if canonical_fallback_rules:
        sig_payload["fr"] = canonical_fallback_rules
    sig_key = json.encode(sig_payload)
    resolver_name = pin_resolver_name(hex_hash8(sig_key))
    existing = resolvers.get(resolver_name)
    if existing != None:
        if (
            existing.rules != canonical_rules or
            existing.fallback_rules != canonical_fallback_rules or
            existing.touched_sets != touched_sets or
            existing.fallback != fallback
        ):
            fail("Pin resolver hash collision for '{}'".format(resolver_name))
        if needs_mm and not existing.needs_mm:
            resolvers[resolver_name] = struct(
                name = existing.name,
                rules = existing.rules,
                fallback_rules = existing.fallback_rules,
                touched_sets = existing.touched_sets,
                fallback = existing.fallback,
                num_slots = existing.num_slots,
                uses_variants = existing.uses_variants,
                can_omit = existing.can_omit,
                needs_mm = True,
            )
    else:
        resolvers[resolver_name] = struct(
            name = resolver_name,
            rules = canonical_rules,
            fallback_rules = canonical_fallback_rules,
            touched_sets = touched_sets,
            fallback = fallback,
            num_slots = len(slots),
            uses_variants = uses_variants,
            can_omit = can_omit,
            needs_mm = needs_mm,
        )

    return struct(
        unconditional = None,
        slots = slots,
        resolver = resolver_name,
        touched_sets = touched_sets,
        fallback = fallback,
        has_variants = uses_variants,
        can_omit = can_omit,
    )

def target_select(
        plan,
        label_fn_or_prefix,
        slot_filter = None,
        fallback_target = NO_MATCH_ERROR_TARGET,
        omitted_target = None):
    """Render a target label or `select({...})` from a compiled `pin_plan`.

    Args:
        plan: Struct returned by `compile_pin_plan`.
        label_fn_or_prefix: Callable `fn(slot_key) -> label` or string label prefix.
        slot_filter: Optional dict `{slot_key: True}` restricting which slots map
            to targets (omitted slots fall through to `fallback_target`, e.g. sdists).
        fallback_target: Default target when unavailable or filtered out.
        omitted_target: Optional target (e.g. `//:_empty_library`) used when the
            resolver reports `_omitted` (false PEP 508 environment marker).

    Returns:
        `struct(expr, label)` where `label` is non-None when unconditional.
    """
    if plan.unconditional != None:
        if slot_filter == None or plan.unconditional in slot_filter:
            label = _resolve_target_label(label_fn_or_prefix, plan.unconditional)
            return struct(expr = json.encode(label), label = label)
        return struct(expr = json.encode(fallback_target), label = fallback_target)

    branches = []
    for idx, slot_key in enumerate(plan.slots):
        if slot_filter != None and slot_key not in slot_filter:
            continue
        branches.append((
            member_pin_slot_label(plan.resolver, idx),
            _resolve_target_label(label_fn_or_prefix, slot_key),
        ))

    if not plan.fallback:
        for set_idx, set_suffix in enumerate(plan.touched_sets):
            branches.append((
                member_pin_no_variant_label(plan.resolver, set_idx),
                NO_VARIANT_PREFIX + set_suffix,
            ))

    default_target = fallback_target
    if omitted_target != None and plan.can_omit:
        if plan.has_variants:
            branches.append((member_pin_omitted_label(plan.resolver), omitted_target))
        else:
            default_target = omitted_target

    if plan.resolver == None and not plan.slots:
        return struct(expr = json.encode(default_target), label = default_target)

    return struct(
        expr = select_expr(branches, default = default_target, indent = 1),
        label = None,
    )

def proxy_actual(
        actual_lines,
        plan,
        label_fn_or_prefix,
        alias_name,
        actual_pkg_ref,
        has_transition = False,
        slot_filter = None,
        fallback_target = NO_MATCH_ERROR_TARGET,
        omitted_target = None):
    """Emit an intermediate select alias in `__actual/<pkg>` when transitioning a conditional plan.

    Args:
        actual_lines: Mutable list of BUILD lines for `__actual/<pkg>/BUILD.bazel`.
        plan: Compiled `pin_plan` struct.
        label_fn_or_prefix: Callable mapping a slot key to a target label, or a string prefix.
        alias_name: Name of the intermediate alias inside `__actual/<pkg>`.
        actual_pkg_ref: Package reference string (for example, `"//__actual/foo"`).
        has_transition: Whether the enclosing proxy applies a transition.
        slot_filter: Optional dict `{slot_key: True}` restricting eligible slots.
        fallback_target: Target label used for the `//conditions:default` branch.
        omitted_target: Optional target (e.g. `//:_empty_library`) used when the
            resolver reports `_omitted`.

    Returns:
        Struct with `expr` (encoded Starlark expression) and `label` (unconditional
        target label string, or None when `expr` is a `select()`).
    """
    sel = target_select(
        plan,
        label_fn_or_prefix,
        slot_filter = slot_filter,
        fallback_target = fallback_target,
        omitted_target = omitted_target,
    )
    if has_transition and sel.label == None:
        actual_lines.extend(alias(alias_name, sel.expr, actual_is_expr = True))
        label = "{}:{}".format(actual_pkg_ref, alias_name)
        return struct(expr = json.encode(label), label = label)
    return sel
