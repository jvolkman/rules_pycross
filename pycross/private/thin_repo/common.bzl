"""Shared constants and small helpers for thin package repo generation."""

load(
    "//pycross/private:util.bzl",
    "base_package_key",
    "is_wheel_platform_specific",
    "normalize_pin_rules",
    "parse_package_key",
)

EMPTY_LIBRARY_TARGET = "//:_empty_library"

NO_MATCH_ERROR_TARGET = "@rules_pycross//pycross/private:no_match_error"

# Per-repo "no variant selected" targets, emitted in _variants/BUILD.bazel with this repo's flag names.
NO_VARIANT_PREFIX = "//_variants:_no_variant_"

def safe_name(pin_name, name):
    """Avoid colliding a helper target name with the package's own pin name."""
    return name + "_" if pin_name == name else name

def is_key_wheel_platform_specific(packages, pkg_key):
    """Return whether a slot key or its base package has platform-specific wheels.

    Args:
        packages: Slimmed member packages dict keyed by slot key.
        pkg_key: Slot key to inspect (may include an extra).

    Returns:
        True when the package (or its base package for an extra) has
        platform-specific wheels without a universal wheel, sdist, or custom
        build target.
    """
    if is_wheel_platform_specific(packages.get(pkg_key, {})):
        return True
    parts = parse_package_key(pkg_key)
    if parts.extra:
        return is_wheel_platform_specific(packages.get(base_package_key(pkg_key), {}))
    return False

def is_key_wheel_unavailable(packages, pkg_key):
    """Return whether a slot key (or its base package) had all wheels pruned with no fallback.

    Args:
        packages: Slimmed member packages dict keyed by slot key, or None.
        pkg_key: Slot key to inspect (may include an extra).

    Returns:
        True when no wheel remains and no sdist/build_target fallback is enabled.
    """
    if packages == None:
        return False
    if packages.get(pkg_key, {}).get("wheel_unavailable"):
        return True
    parts = parse_package_key(pkg_key)
    if parts.extra:
        return bool(packages.get(base_package_key(pkg_key), {}).get("wheel_unavailable"))
    return False

def effective_base_pin(group):
    """Return the effective base pin value for a grouped pin.

    Merges `group["base_target"]` with any rules lifted from `group["extras"]`
    so each extra target maps to its base slot key. An extra's fallback or
    unconditional rule never overrides an existing base fallback or unconditional
    rule.

    Args:
        group: Dict with `base_target` (string, rule list, or None) and `extras`
            (dict mapping extra name to pin value).

    Returns:
        A bare slot key string, a normalized list of rule dicts (`[]` when
        `extras` is non-empty and all base/extra rules were pruned), or None
        when `extras` is empty and `base_target` is None.
    """
    base_pin = group["base_target"]
    extras = group["extras"]
    if not extras:
        return base_pin

    rules = []
    has_uncond_base = False
    has_fallback = False
    if base_pin != None:
        base_rules = [{"target": base_pin}] if type(base_pin) == "string" else base_pin
        for r in base_rules:
            rules.append(r)
            if r["target"] and not r.get("variant") and not r.get("marker"):
                if r.get("fallback"):
                    has_fallback = True
                else:
                    has_uncond_base = True

    for _extra_name, extra_pin in sorted(extras.items()):
        extra_rules = [{"target": extra_pin}] if type(extra_pin) == "string" else extra_pin
        for r in extra_rules:
            has_target = bool(r["target"])
            is_fb = bool(r.get("fallback"))
            is_uncond_fb = has_target and is_fb and not r.get("variant") and not r.get("marker")
            is_uncond = has_target and not r.get("variant") and not r.get("marker") and not is_fb
            if is_uncond_fb and (has_fallback or has_uncond_base):
                continue
            if is_uncond and has_uncond_base:
                continue
            lifted = dict(r)
            lifted["target"] = base_package_key(r["target"]) if has_target else ""
            rules.append(lifted)
            if is_uncond_fb:
                has_fallback = True
            elif is_uncond:
                has_uncond_base = True

    return normalize_pin_rules(rules) if rules else []
