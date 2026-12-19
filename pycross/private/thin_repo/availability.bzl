"""Wheel availability checks and `:maybe` / `__maybe` alias generation."""

load("//pycross/private:build_text.bzl", "alias", "select_expr")
load(
    "//pycross/private:lock_contract.bzl",
    "is_extras_proxy",
    "member_pin_no_variant_label",
    "member_pin_slot_label",
    "slot_key_id",
    "spoke_slot_label",
)
load("//pycross/private:util.bzl", "base_package_key")
load(":common.bzl", "EMPTY_LIBRARY_TARGET", "NO_VARIANT_PREFIX", "is_key_wheel_unavailable")

def _maybe_select_alias(name, avail_cond, target):
    """Emit an `alias` selecting `target` when `avail_cond` matches, else `//:_empty_library`."""
    return alias(
        name,
        select_expr([(avail_cond, target)], default = "//:_empty_library", indent = 1),
        actual_is_expr = True,
    )

def wheel_availability_label(slot_key, packages, workspace_name):
    """Return the spoke `_wheel_available` config_setting label for a slot key.

    Args:
        slot_key: Version-free slot key (for a base package or extra).
        packages: Slimmed member packages dict, or None.
        workspace_name: Workspace name used to build the spoke repo label.

    Returns:
        Label string pointing to the spoke's `_wheel_available` config_setting.
    """
    if packages == None:
        return spoke_slot_label(workspace_name, slot_key, "wheel_available")
    pkg = packages.get(slot_key, {})
    wheel_slot_key = base_package_key(slot_key) if is_extras_proxy(slot_key, pkg) else slot_key
    return spoke_slot_label(workspace_name, wheel_slot_key, "wheel_available")

def emit_maybe_alias(
        lines,
        maybe_name,
        pkg_target,
        plan,
        available_keys,
        workspace_name,
        helper_prefix = "_maybe",
        packages = None):
    """Emit a `:maybe` or `:[extra]_maybe` alias for a compiled pin plan.

    Args:
        lines: Mutable list of BUILD file lines to append to.
        maybe_name: Name of the alias target to emit.
        pkg_target: Target label selected when the package is available.
        plan: Compiled `pin_plan` struct, or None.
        available_keys: Sequence of slot keys that require wheel availability checks.
        workspace_name: Workspace name used to reference spoke repos.
        helper_prefix: Prefix for per-slot availability helper aliases.
        packages: Optional slimmed member packages dict.
    """
    if plan == None:
        return
    available_set = {k: True for k in (available_keys or [])}

    if plan.unconditional != None:
        if plan.unconditional not in available_set:
            return
        if is_key_wheel_unavailable(packages, plan.unconditional):
            lines.extend(alias(maybe_name, EMPTY_LIBRARY_TARGET))
            return
        avail_cond = wheel_availability_label(plan.unconditional, packages, workspace_name)
        lines.extend(_maybe_select_alias(maybe_name, avail_cond, pkg_target))
        return

    if plan.fallback and not available_set:
        return

    emitted_helpers = {}
    branches = []
    for idx, slot_key in enumerate(plan.slots):
        if slot_key not in available_set:
            branch_target = pkg_target
        elif is_key_wheel_unavailable(packages, slot_key):
            branch_target = EMPTY_LIBRARY_TARGET
        else:
            if slot_key not in emitted_helpers:
                helper_name = "{}_{}".format(helper_prefix, slot_key_id(slot_key))
                emitted_helpers[slot_key] = helper_name
                avail_cond = wheel_availability_label(slot_key, packages, workspace_name)
                lines.extend(_maybe_select_alias(helper_name, avail_cond, pkg_target))
            branch_target = ":{}".format(emitted_helpers[slot_key])
        branches.append((member_pin_slot_label(plan.resolver, idx), branch_target))

    if not plan.fallback:
        for set_idx, set_suffix in enumerate(plan.touched_sets):
            branches.append((
                member_pin_no_variant_label(plan.resolver, set_idx),
                NO_VARIANT_PREFIX + set_suffix,
            ))

    if not branches:
        lines.extend(alias(maybe_name, EMPTY_LIBRARY_TARGET))
        return

    lines.extend(alias(
        maybe_name,
        select_expr(branches, default = EMPTY_LIBRARY_TARGET, indent = 1),
        actual_is_expr = True,
    ))

def render_maybe_build(maybe_mapping_targets, packages, workspace_name):
    """Render `__maybe/BUILD.bazel` with wheel-availability aliases.

    Args:
        maybe_mapping_targets: Dict mapping alias name to `(slot_key, spoke_label)`.
        packages: Slimmed member packages dict.
        workspace_name: Workspace name used to reference spoke repos.

    Returns:
        Generated `__maybe/BUILD.bazel` content as a string.
    """
    lines = [
        'package(default_visibility = ["//visibility:public"])',
        "",
    ]
    for maybe_name, (slot_key, spoke_label) in sorted(maybe_mapping_targets.items()):
        avail_cond = wheel_availability_label(slot_key, packages, workspace_name)
        lines.extend(_maybe_select_alias(maybe_name, avail_cond, spoke_label))
    return "\n".join(lines)
