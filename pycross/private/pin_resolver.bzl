"""Analysis-time pin resolver rule and modules_mapping slot projection.

Evaluates a conditional pin's `(variant, marker, slot)` rules against the
concrete `Pep508EnvInfo` and `VariantStateInfo` for the current Bazel
configuration and returns a single `config_common.FeatureFlagInfo` value:

  - `"<slot>"` (e.g. `"0"`, `"1"`) when a rule or fallback selects a slot.
  - `"_no_variant_<set_suffix>"` when no variant rule matches, no conflict-free
    rule or fallback applies, and at least one touched conflict set is still
    open with a live (non-excluded) variant rule.
  - `"_omitted"` when at least one rule is permitted by the active conflict
    variants but every permitted rule fails its PEP 508 environment marker.
  - `"_unavailable"` when the active conflict variants exclude every rule.

Because a single `FeatureFlagInfo.value` matches at most one `config_setting`,
Bazel `select()` ambiguity is impossible by construction.
"""

load("@pypackaging.bzl", "pypackaging")
load(":pep508_marker_values.bzl", "collect_prepared_markers", "marker_value_attrs", "prepare_markers")
load(":providers.bzl", "PinResolutionInfo", "VariantStateInfo")
load(":variant_util.bzl", "fold_variant_marker", "has_variant_token", "variant_active_tokens", "variant_conflict_pairs")

def _eval_marker(marker, prepared_env, parsed_cache):
    if not marker:
        return True
    parsed = parsed_cache.get(marker)
    if parsed == None:
        parsed = pypackaging.markers.parse(marker)
        parsed_cache[marker] = parsed
    return pypackaging.markers.evaluate_prepared(parsed, prepared_env)

def _format_rule(variant, marker, is_fallback = False):
    parts = []
    if variant:
        parts.append("variant=" + variant)
    if marker:
        parts.append("marker=" + repr(marker))
    if is_fallback:
        parts.append("fallback=True")
    return "(" + (", ".join(parts) if parts else "unconditional") + ")"

def _record_slot(slots_dict, slot, rule_desc):
    existing = slots_dict.get(slot)
    if existing == None:
        slots_dict[slot] = [rule_desc]
    elif rule_desc not in existing:
        existing.append(rule_desc)

def _merge_slots(first, second):
    merged = {k: list(v) for k, v in first.items()}
    for k, descs in second.items():
        for d in descs:
            _record_slot(merged, k, d)
    return merged

def _single_slot(slots_dict, label):
    keys = sorted(slots_dict.keys())
    if len(keys) > 1:
        details = [
            "slot {}: {}".format(k, ", ".join(slots_dict[k]))
            for k in keys
        ]
        fail("Ambiguous pin resolution for {}: matched multiple slots {} ({})".format(
            label,
            ", ".join(keys),
            "; ".join(details),
        ))
    return keys[0]

def _is_env_omitted(rules, fallback_rules, active_items, parsed_cache):
    """Return True when active conflict variants permit at least one rule that failed only on env markers."""
    active_tokens = None
    for variant, marker, _slot in rules:
        if variant and variant not in active_items:
            continue
        if not has_variant_token(marker):
            return True
        if active_tokens == None:
            active_tokens = variant_active_tokens(active_items.keys(), None)
        if fold_variant_marker(
            marker,
            parse_cache = parsed_cache,
            active_tokens = active_tokens,
            all_inactive_false = True,
        ) != "F":
            return True
    for marker, _slot in fallback_rules:
        if not has_variant_token(marker):
            return True
        if active_tokens == None:
            active_tokens = variant_active_tokens(active_items.keys(), None)
        if fold_variant_marker(
            marker,
            parse_cache = parsed_cache,
            active_tokens = active_tokens,
            all_inactive_false = True,
        ) != "F":
            return True
    return False

def resolve_pin_rules(
        rules,
        touched_sets,
        fallback,
        markers_env,
        variant_state = None,
        label = "",
        fallback_rules = ()):
    """Evaluate a pin's `(variant, marker, slot)` rules under concrete markers and variant state.

    Args:
        rules: Sequence of `[variant, marker, slot]` triples (excluding fallback).
        touched_sets: Sequence of conflict set suffixes touched by any rule with
            `variant != ""`, ordered by preferred error set first.
        fallback: Optional unconditional fallback slot string (e.g. `"1"`), or `""`.
        markers_env: PEP 508 environment marker dict (or prepared struct from
            `pypackaging.markers.prepare_environment`), including active
            `__variant_` tokens.
        variant_state: Optional `VariantStateInfo` provider (or struct with
            `sets`, `active_items`, `excluded_items`, `open_sets`).
        label: Target label or identifier for ambiguity diagnostics.
        fallback_rules: Optional sequence of `[marker, slot]` pairs evaluated at
            fallback precedence only when no primary rule matches.

    Returns:
        `struct(value = str, mm_slots = dict[str, bool])`.
    """
    active_items = variant_state.active_items if variant_state != None else {}
    excluded_items = variant_state.excluded_items if variant_state != None else {}
    open_sets = variant_state.open_sets if variant_state != None else {}
    prepared_env = prepare_markers(markers_env)

    variant_slots = {}
    conflict_free_slots = {}
    variant_plain_slots = {}
    parsed_cache = {}
    for variant, marker, slot in rules:
        if not slot:
            continue
        if variant and variant not in active_items:
            continue
        if not _eval_marker(marker, prepared_env, parsed_cache):
            continue
        desc = _format_rule(variant, marker)
        if variant:
            _record_slot(variant_slots, slot, desc)
        elif has_variant_token(marker):
            _record_slot(variant_plain_slots, slot, desc)
        else:
            _record_slot(conflict_free_slots, slot, desc)

    cf_fallback_slots = {}
    vp_fallback_slots = {}
    for marker, slot in fallback_rules:
        if not slot:
            continue
        if not _eval_marker(marker, prepared_env, parsed_cache):
            continue
        desc = _format_rule("", marker, is_fallback = True)
        if has_variant_token(marker):
            _record_slot(vp_fallback_slots, slot, desc)
        else:
            _record_slot(cf_fallback_slots, slot, desc)

    live_variants = {v: True for v, _m, s in rules if v and s and v not in excluded_items}
    open_touched = [
        s
        for s in touched_sets
        if s in open_sets and any([q in live_variants for q in open_sets[s]])
    ]

    if variant_slots:
        value = _single_slot(variant_slots, label)
    elif open_touched:
        if conflict_free_slots:
            value = _single_slot(conflict_free_slots, label)
        elif cf_fallback_slots:
            value = _single_slot(cf_fallback_slots, label)
        elif fallback:
            value = fallback
        else:
            value = "_no_variant_" + open_touched[0]
    else:
        plain_slots = _merge_slots(conflict_free_slots, variant_plain_slots)
        if plain_slots:
            value = _single_slot(plain_slots, label)
        else:
            all_fb_slots = _merge_slots(cf_fallback_slots, vp_fallback_slots)
            if all_fb_slots:
                value = _single_slot(all_fb_slots, label)
            elif fallback:
                value = fallback
            else:
                value = "_omitted" if _is_env_omitted(rules, fallback_rules, active_items, parsed_cache) else "_unavailable"

    if value in ("_unavailable", "_omitted"):
        mm_slots = {}
    elif not value.startswith("_no_variant_"):
        mm_slots = {value: True}
    else:
        mm_slots = {}
        open_qname_lists = open_sets.values()
        pairs = variant_conflict_pairs(open_qname_lists)
        open_token_sets = [
            [pypackaging.utils.canonicalize_name("__variant_" + q) for q in qlist]
            for qlist in open_qname_lists
        ]
        base_active = active_items.keys()
        base_tokens = variant_active_tokens(base_active, open_qname_lists, excluded_qnames = excluded_items)
        base_open_token_sets = [
            tset
            for tset in open_token_sets
            if not any([t in base_tokens.true_tokens for t in tset])
        ]
        variant_tokens_cache = {}

        for variant, marker, slot in rules:
            if not slot or slot in mm_slots:
                continue
            if variant:
                if variant in excluded_items:
                    continue
                if not marker:
                    mm_slots[slot] = True
                    continue
                if not has_variant_token(marker):
                    if _eval_marker(marker, prepared_env, parsed_cache):
                        mm_slots[slot] = True
                    continue
                vtok = variant_tokens_cache.get(variant)
                if vtok == None:
                    vtok = variant_active_tokens(
                        base_active + [variant],
                        open_qname_lists,
                        excluded_qnames = excluded_items,
                    )
                    variant_tokens_cache[variant] = vtok
                v_open_sets = [
                    tset
                    for tset in open_token_sets
                    if not any([t in vtok.true_tokens for t in tset])
                ]
                if fold_variant_marker(
                    marker,
                    conflict_pairs = pairs,
                    parse_cache = parsed_cache,
                    active_tokens = vtok,
                    markers_env = prepared_env,
                    open_token_sets = v_open_sets,
                ) != "F":
                    mm_slots[slot] = True
            elif has_variant_token(marker):
                if fold_variant_marker(
                    marker,
                    conflict_pairs = pairs,
                    parse_cache = parsed_cache,
                    active_tokens = base_tokens,
                    markers_env = prepared_env,
                    open_token_sets = base_open_token_sets,
                ) != "F":
                    mm_slots[slot] = True
            elif _eval_marker(marker, prepared_env, parsed_cache):
                mm_slots[slot] = True

        for marker, slot in fallback_rules:
            if not slot or slot in mm_slots:
                continue
            if has_variant_token(marker):
                if fold_variant_marker(
                    marker,
                    conflict_pairs = pairs,
                    parse_cache = parsed_cache,
                    active_tokens = base_tokens,
                    markers_env = prepared_env,
                    open_token_sets = base_open_token_sets,
                ) != "F":
                    mm_slots[slot] = True
            elif _eval_marker(marker, prepared_env, parsed_cache):
                mm_slots[slot] = True

    return struct(value = value, mm_slots = mm_slots)

def _pycross_pin_resolver_impl(ctx):
    rules = [json.decode(r) for r in ctx.attr.rules]
    fallback_rules = [json.decode(r) for r in ctx.attr.fallback_rules]
    markers_env = collect_prepared_markers(ctx)
    variant_state = ctx.attr.variants[0][VariantStateInfo] if ctx.attr.variants else None
    result = resolve_pin_rules(
        rules = rules,
        touched_sets = ctx.attr.touched_sets,
        fallback = ctx.attr.fallback,
        markers_env = markers_env,
        variant_state = variant_state,
        label = str(ctx.label),
        fallback_rules = fallback_rules,
    )
    return [
        config_common.FeatureFlagInfo(value = result.value),
        PinResolutionInfo(mm_slots = result.mm_slots),
    ]

pycross_pin_resolver = rule(
    implementation = _pycross_pin_resolver_impl,
    doc = "Evaluate a conditional pin's rules at analysis time, returning FeatureFlagInfo and PinResolutionInfo.",
    provides = [config_common.FeatureFlagInfo, PinResolutionInfo],
    attrs = {
        "fallback": attr.string(
            default = "",
            doc = "Optional lowest-precedence unconditional fallback slot index.",
        ),
        "fallback_rules": attr.string_list(
            default = [],
            doc = "Optional JSON-encoded `[marker, slot]` conditional fallback pairs.",
        ),
        "rules": attr.string_list(
            mandatory = True,
            doc = "JSON-encoded `[variant, marker, slot]` rule triples.",
        ),
        "touched_sets": attr.string_list(
            default = [],
            doc = "Conflict set suffixes touched by variant rules, ordered by preferred error set first.",
        ),
    } | marker_value_attrs(),
)

def _pycross_pin_mm_slot_impl(ctx):
    info = ctx.attr.resolver[PinResolutionInfo]
    return [config_common.FeatureFlagInfo(value = "true" if ctx.attr.slot in info.mm_slots else "false")]

pycross_pin_mm_slot = rule(
    implementation = _pycross_pin_mm_slot_impl,
    doc = "Project one slot's modules_mapping inclusion boolean from a pycross_pin_resolver target.",
    provides = [config_common.FeatureFlagInfo],
    attrs = {
        "resolver": attr.label(
            mandatory = True,
            providers = [PinResolutionInfo],
            doc = "The pycross_pin_resolver target to project from.",
        ),
        "slot": attr.string(
            mandatory = True,
            doc = "Slot index string to check in PinResolutionInfo.mm_slots.",
        ),
    },
)
