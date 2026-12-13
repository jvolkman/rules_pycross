"""Per-pin BUILD.bazel, `__actual/`, and root alias generation for thin package repos."""

load("//pycross/private:build_text.bzl", "alias", "deps_plus_selects")
load(
    "//pycross/private:lock_contract.bzl",
    "member_marker_match_label",
    "member_pin_slot_label",
    "slot_key_id",
    "spoke_slot_label",
)
load(
    "//pycross/private:util.bzl",
    "base_package_key",
    "is_wheel_platform_specific",
    "marker_evaluator_name",
    "underscore_name",
)
load(":availability.bzl", "emit_maybe_alias")
load(":common.bzl", "EMPTY_LIBRARY_TARGET", "is_key_wheel_platform_specific", "safe_name")
load(":selects.bzl", "proxy_actual", "target_select")

def _extra_deps_for_base_slot(base_slot, extra_plans, workspace_name):
    """Collect `(static_deps, conditional_by_cond)` for extras matching `base_slot`."""
    static_deps = []
    conditional_by_cond = {}
    for _extra_name, eplan in sorted(extra_plans.items()):
        if eplan.unconditional != None:
            if base_package_key(eplan.unconditional) == base_slot:
                static_deps.append(spoke_slot_label(workspace_name, eplan.unconditional, "pkg"))
            continue
        for idx, extra_slot in enumerate(eplan.slots):
            if base_package_key(extra_slot) != base_slot:
                continue
            cond = member_pin_slot_label(eplan.resolver, idx)
            dep_label = spoke_slot_label(workspace_name, extra_slot, "pkg")
            conditional_by_cond.setdefault(cond, []).append(dep_label)
    return static_deps, conditional_by_cond

def _emit_library_proxy_with_deps(out_lines, out_used, name, actual_expr, static_deps, conditional_by_cond, is_testonly = False):
    """Emit a `pycross_library_proxy` with static and conditional extra deps."""
    out_lines.extend([
        "pycross_library_proxy(",
        "    name = {},".format(json.encode(name)),
        "    actual = {},".format(actual_expr),
    ])
    out_lines.extend(deps_plus_selects(
        "deps",
        static_deps,
        conditional_by_cond,
        indent = 1,
        trailing_comma = True,
    ))
    if is_testonly:
        out_lines.append("    testonly = True,")
    out_lines.extend([")", ""])
    out_used["library_proxy"] = True

def pin_repo_context(
        workspace_name,
        target_platform = None,
        transition_bzl = None,
        packages = None,
        env_target = None):
    """Build the repo-wide context struct shared by every `pin_build` call in a thin repo.

    Args:
        workspace_name: Workspace name (used to derive spoke repo names).
        target_platform: Optional platform label for transitioning proxies.
        transition_bzl: Optional repo-local transition `.bzl` label.
        packages: Slimmed member packages dict, or None.
        env_target: Optional repo-local flat environment bundle label (e.g. `"//:_env"`)
            merged into every library pin target for graphless locks.

    Returns:
        Context struct passed to `pin_build`.
    """
    return struct(
        workspace_name = workspace_name,
        target_platform = target_platform,
        transition_bzl = transition_bzl,
        packages = packages,
        env_target = env_target,
    )

def pin_spec(
        target_name,
        base_plan,
        extra_plans = None,
        maybe_available_keys = None,
        extras_maybe_keys = None,
        testonly = False,
        sdist_slots = None):
    """Build the per-pin specification struct passed to `pin_build`.

    Args:
        target_name: Underscore-normalized pin directory and default alias name.
        base_plan: Compiled `pin_plan` struct for the effective base package (or None).
        extra_plans: Optional dict `{extra_name: pin_plan}`.
        maybe_available_keys: Slot keys needing wheel-availability gating on `:maybe`.
        extras_maybe_keys: Dict of extra name -> list of wheel-platform-specific slot keys.
        testonly: Whether library proxy targets are marked `testonly = True`.
        sdist_slots: Optional dict `{slot_key: True}` for base slots that have an sdist.

    Returns:
        Pin specification struct passed to `pin_build`.
    """
    return struct(
        target_name = target_name,
        base_plan = base_plan,
        extra_plans = extra_plans or {},
        maybe_available_keys = maybe_available_keys,
        extras_maybe_keys = extras_maybe_keys or {},
        testonly = testonly,
        sdist_slots = sdist_slots,
    )

def pin_build(pin, repo_ctx):
    """Generate the BUILD file for a pin directory, pointing to version-free spoke targets.

    Args:
        pin: Per-pin specification from `pin_spec`.
        repo_ctx: Repo-wide context from `pin_repo_context`.

    Returns:
        `struct(build, actual_build)` with BUILD file contents for `<pkg>/` and
        `__actual/<pkg>/`.
    """
    target_name = pin.target_name
    base_plan = pin.base_plan
    extra_plans = pin.extra_plans
    maybe_available_keys = pin.maybe_available_keys
    extras_maybe_keys = pin.extras_maybe_keys
    testonly = pin.testonly
    sdist_slots = pin.sdist_slots

    workspace_name = repo_ctx.workspace_name
    target_platform = repo_ctx.target_platform
    transition_bzl = repo_ctx.transition_bzl
    packages = repo_ctx.packages
    env_target = getattr(repo_ctx, "env_target", None)

    pkg_label_fn = lambda skey: spoke_slot_label(workspace_name, skey, "pkg")
    wheel_label_fn = lambda skey: spoke_slot_label(workspace_name, skey, "wheel")
    dist_info_label_fn = lambda skey: spoke_slot_label(workspace_name, skey, "dist_info")
    sdist_label_fn = lambda skey: spoke_slot_label(workspace_name, skey, "sdist")

    actual_lines = []
    used_main = {}
    used_actual = {}
    actual_pkg_ref = "//__actual/{}".format(target_name)

    if transition_bzl or target_platform:
        lib_rule = "pycross_transitioning_library_proxy"
        file_rule = "pycross_transitioning_file_proxy"
    else:
        lib_rule = "pycross_thin_library_proxy"
        file_rule = "pycross_file_proxy"

    lines = []
    has_transition = bool(transition_bzl or target_platform)

    def _emit_proxy(rule_name, name, actual_expr, is_testonly = False):
        if rule_name == "pycross_thin_library_proxy":
            used_main["thin_library_proxy"] = True
        elif rule_name == "pycross_file_proxy":
            used_main["file_proxy"] = True
        lines.extend([
            rule_name + "(",
            "    name = {},".format(json.encode(name)),
            "    actual = {},".format(actual_expr),
        ])
        if is_testonly:
            lines.append("    testonly = True,")
        if target_platform:
            lines.append("    platform = {},".format(json.encode(target_platform)))
        lines.extend([")", ""])

    def _emit_maybe_target(maybe_name, actual_maybe_name, pkg_target, actual_target, plan, available_keys, helper_prefix):
        if plan == None:
            return
        if (plan.unconditional != None or plan.fallback) and not available_keys:
            return
        out_lines = actual_lines if has_transition else lines
        alias_name = actual_maybe_name if has_transition else maybe_name
        alias_target = actual_target if has_transition else pkg_target
        emit_maybe_alias(
            out_lines,
            alias_name,
            alias_target,
            plan,
            available_keys,
            workspace_name,
            helper_prefix = helper_prefix,
            packages = packages,
        )
        if has_transition:
            _emit_proxy(lib_rule, maybe_name, json.encode("{}:{}".format(actual_pkg_ref, actual_maybe_name)), is_testonly = testonly)

    def _emit_env_library_proxy(name, actual_name, plan):
        out_lines = actual_lines if has_transition else lines
        out_used = used_actual if has_transition else used_main
        sel = target_select(plan, pkg_label_fn, omitted_target = EMPTY_LIBRARY_TARGET)
        _emit_library_proxy_with_deps(
            out_lines,
            out_used,
            actual_name if has_transition else name,
            sel.expr,
            [env_target],
            {},
            is_testonly = testonly,
        )
        if has_transition:
            actual_label = "{}:{}".format(actual_pkg_ref, actual_name)
            _emit_proxy(lib_rule, name, json.encode(actual_label), is_testonly = testonly)
            return actual_label
        return None

    actual_pkg_label = None
    if base_plan != None:
        pkg_target_name = safe_name(target_name, "pkg")
        lines.extend(alias(target_name, ":" + pkg_target_name))

        has_pkg_extras = False
        pkg_emitted = False
        if extra_plans and len(base_plan.slots) == 1:
            out_lines = actual_lines if has_transition else lines
            out_used = used_actual if has_transition else used_main
            static_deps, conditional_by_cond = _extra_deps_for_base_slot(
                base_plan.slots[0],
                extra_plans,
                workspace_name,
            )
            has_pkg_extras = bool(static_deps or conditional_by_cond)
            proxy_static_deps = ([env_target] + static_deps) if env_target else static_deps
            if proxy_static_deps or conditional_by_cond:
                pkg_emitted = True
                base_sel = target_select(base_plan, pkg_label_fn, omitted_target = EMPTY_LIBRARY_TARGET)
                _emit_library_proxy_with_deps(
                    out_lines,
                    out_used,
                    "pkg" if has_transition else pkg_target_name,
                    base_sel.expr,
                    proxy_static_deps,
                    conditional_by_cond,
                    is_testonly = testonly,
                )
                if has_transition:
                    actual_pkg_label = "{}:pkg".format(actual_pkg_ref)
                    _emit_proxy(lib_rule, pkg_target_name, json.encode(actual_pkg_label), is_testonly = testonly)
        elif extra_plans:
            out_lines = actual_lines if has_transition else lines
            out_used = used_actual if has_transition else used_main
            slot_labels = {}
            for base_slot in base_plan.slots:
                static_deps, conditional_by_cond = _extra_deps_for_base_slot(
                    base_slot,
                    extra_plans,
                    workspace_name,
                )
                if static_deps or conditional_by_cond:
                    has_pkg_extras = True
                proxy_static_deps = ([env_target] + static_deps) if env_target else static_deps
                if not proxy_static_deps and not conditional_by_cond:
                    slot_labels[base_slot] = pkg_label_fn(base_slot)
                    continue
                helper_name = "_pkg_" + slot_key_id(base_slot)
                _emit_library_proxy_with_deps(
                    out_lines,
                    out_used,
                    helper_name,
                    json.encode(pkg_label_fn(base_slot)),
                    proxy_static_deps,
                    conditional_by_cond,
                    is_testonly = testonly,
                )
                slot_labels[base_slot] = ":" + helper_name

            if has_pkg_extras or env_target:
                pkg_emitted = True
                pkg_sel = target_select(
                    base_plan,
                    lambda skey: slot_labels[skey],
                    omitted_target = EMPTY_LIBRARY_TARGET,
                )
                if has_transition:
                    actual_lines.extend(alias("pkg", pkg_sel.expr, actual_is_expr = True))
                    actual_pkg_label = "{}:pkg".format(actual_pkg_ref)
                    _emit_proxy(lib_rule, pkg_target_name, json.encode(actual_pkg_label), is_testonly = testonly)
                else:
                    _emit_proxy(lib_rule, pkg_target_name, pkg_sel.expr, is_testonly = testonly)
                    actual_pkg_label = pkg_sel.label

        if not pkg_emitted:
            if env_target:
                actual_pkg_label = _emit_env_library_proxy(pkg_target_name, "pkg", base_plan)
            else:
                actual_pkg = proxy_actual(
                    actual_lines,
                    base_plan,
                    pkg_label_fn,
                    "pkg",
                    actual_pkg_ref,
                    has_transition = has_transition,
                    omitted_target = EMPTY_LIBRARY_TARGET,
                )
                _emit_proxy(lib_rule, pkg_target_name, actual_pkg.expr, is_testonly = testonly)
                actual_pkg_label = actual_pkg.label

        actual_wheel = proxy_actual(
            actual_lines,
            base_plan,
            wheel_label_fn,
            "wheel",
            actual_pkg_ref,
            has_transition = has_transition,
        )
        _emit_proxy(file_rule, safe_name(target_name, "wheel"), actual_wheel.expr)

        actual_dist_info = proxy_actual(
            actual_lines,
            base_plan,
            dist_info_label_fn,
            "dist_info",
            actual_pkg_ref,
            has_transition = has_transition,
        )
        _emit_proxy(file_rule, safe_name(target_name, "dist_info"), actual_dist_info.expr)
        lines.extend(alias(safe_name(target_name, "data"), ":" + pkg_target_name, trailing_blank = False))

        if extra_plans:
            if has_pkg_extras:
                if env_target:
                    _emit_env_library_proxy("[]", "base", base_plan)
                else:
                    actual_base = proxy_actual(
                        actual_lines,
                        base_plan,
                        pkg_label_fn,
                        "base",
                        actual_pkg_ref,
                        has_transition = has_transition,
                        omitted_target = EMPTY_LIBRARY_TARGET,
                    )
                    _emit_proxy(lib_rule, "[]", actual_base.expr, is_testonly = testonly)
            else:
                lines.extend(alias("[]", ":" + pkg_target_name))

        if sdist_slots:
            actual_sdist = proxy_actual(
                actual_lines,
                base_plan,
                sdist_label_fn,
                "sdist",
                actual_pkg_ref,
                has_transition = has_transition,
                slot_filter = sdist_slots,
            )
            _emit_proxy(file_rule, safe_name(target_name, "sdist"), actual_sdist.expr)

    for extra_name, extra_plan in sorted(extra_plans.items()):
        extra_target_name = "[{}]".format(extra_name)
        actual_extra_name = "extra_{}".format(extra_name)
        if env_target:
            extra_actual_label = _emit_env_library_proxy(extra_target_name, actual_extra_name, extra_plan)
        else:
            actual_extra = proxy_actual(
                actual_lines,
                extra_plan,
                pkg_label_fn,
                actual_extra_name,
                actual_pkg_ref,
                has_transition = has_transition,
                omitted_target = EMPTY_LIBRARY_TARGET,
            )
            _emit_proxy(lib_rule, extra_target_name, actual_extra.expr, is_testonly = testonly)
            extra_actual_label = actual_extra.label
        _emit_maybe_target(
            maybe_name = "[{}]_maybe".format(extra_name),
            actual_maybe_name = "extra_{}_maybe".format(extra_name),
            pkg_target = ":" + extra_target_name,
            actual_target = extra_actual_label,
            plan = extra_plan,
            available_keys = extras_maybe_keys.get(extra_name),
            helper_prefix = "_maybe_extra_{}".format(extra_name),
        )

    if base_plan != None:
        _emit_maybe_target(
            maybe_name = safe_name(target_name, "maybe"),
            actual_maybe_name = "maybe",
            pkg_target = ":{}".format(safe_name(target_name, "pkg")),
            actual_target = actual_pkg_label,
            plan = base_plan,
            available_keys = maybe_available_keys,
            helper_prefix = "_maybe",
        )

    header_lines = []
    if transition_bzl:
        header_lines.append('load({}, "pycross_transitioning_file_proxy", "pycross_transitioning_library_proxy")'.format(json.encode(transition_bzl)))
    elif target_platform:
        header_lines.append('load("@rules_pycross//pycross/private:proxy.bzl", "pycross_transitioning_file_proxy", "pycross_transitioning_library_proxy")')
    else:
        proxy_symbols = []
        if used_main.get("file_proxy"):
            proxy_symbols.append("pycross_file_proxy")
        if used_main.get("library_proxy"):
            proxy_symbols.append("pycross_library_proxy")
        if used_main.get("thin_library_proxy"):
            proxy_symbols.append("pycross_thin_library_proxy")
        if proxy_symbols:
            header_lines.append('load("@rules_pycross//pycross/private:proxy.bzl", {})'.format(
                ", ".join([json.encode(sym) for sym in proxy_symbols]),
            ))
    header_lines.extend([
        "",
        'package(default_visibility = ["//visibility:public"])',
        "",
    ])

    actual_build = None
    if actual_lines:
        actual_header = []
        if used_actual.get("library_proxy"):
            actual_header.append('load("@rules_pycross//pycross/private:proxy.bzl", "pycross_library_proxy")')
            actual_header.append("")
        actual_header.extend([
            'package(default_visibility = ["//{}:__pkg__"])'.format(target_name),
            "",
        ])
        actual_build = "\n".join(actual_header + actual_lines) + "\n"

    return struct(
        build = "\n".join(header_lines + lines) + "\n",
        actual_build = actual_build,
    )

def render_env_bundle_lines(env_packages, workspace_name):
    """Render the repo-local `//:_env` `pycross_library_proxy` bundle target lines.

    Args:
        env_packages: Dict mapping slot key to its PEP 508 environment marker (or `""`).
        workspace_name: Workspace name used to reference spoke repos.

    Returns:
        List of BUILD file lines defining `//:_env`, or an empty list when
        `env_packages` is empty.
    """
    if not env_packages:
        return []

    static_deps = []
    conditional_by_cond = {}
    for slot_key, marker in sorted(env_packages.items()):
        dep_label = spoke_slot_label(workspace_name, slot_key, "pkg")
        if marker:
            cond = member_marker_match_label(marker_evaluator_name(marker, ""))
            conditional_by_cond.setdefault(cond, []).append(dep_label)
        else:
            static_deps.append(dep_label)

    lines = [
        "# Flat environment bundle for graphless locks.",
        "pycross_library_proxy(",
        '    name = "_env",',
    ]
    lines.extend(deps_plus_selects(
        "deps",
        static_deps,
        conditional_by_cond,
        indent = 1,
        inline_values = False,
        trailing_comma = True,
    ))
    lines.extend([
        '    visibility = ["//:__subpackages__"],',
        ")",
        "",
    ])
    return lines

def append_root_aliases(root_build_lines, grouped_pins):
    """Append top-level `//:pkg`, `//:pkg[]`, and `//:pkg[extra]` aliases to root BUILD lines.

    Args:
        root_build_lines: Mutable list of BUILD lines for the thin repo's root BUILD file.
        grouped_pins: Dict mapping base pin name to `{"base_target", "extras"}`.
    """
    for base_pin_name in sorted(grouped_pins.keys()):
        group = grouped_pins[base_pin_name]
        us_name = underscore_name(base_pin_name)
        base_target = group["base_target"]

        if base_target != None:
            root_build_lines.extend(alias(base_pin_name, "//{}:pkg".format(us_name), trailing_blank = False))
            if group["extras"]:
                root_build_lines.extend(alias("{}[]".format(base_pin_name), "//{}:[]".format(us_name)))
        elif group["extras"]:
            root_build_lines.extend(alias(base_pin_name, "//{}:pkg".format(us_name)))

        for extra_name in sorted(group["extras"].keys()):
            root_build_lines.extend(alias("{}[{}]".format(base_pin_name, extra_name), "//{}:[{}]".format(us_name, extra_name)))

def emit_pin_directories(
        rctx,
        grouped_pins,
        base_plans,
        extra_plans_by_base,
        packages,
        workspace_name,
        target_platform,
        has_flags,
        testonly_pins_set,
        env_target = None):
    """Generate `<pkg>/BUILD.bazel` and optional `__actual/<pkg>/BUILD.bazel` for each pinned package.

    Args:
        rctx: Repository context used to write generated BUILD files.
        grouped_pins: Dict mapping base pin name to `{"base_target", "extras"}`.
        base_plans: Dict mapping base pin name to its compiled `pin_plan`.
        extra_plans_by_base: Dict mapping base pin name to `{extra_name: pin_plan}`.
        packages: Slimmed member packages dict keyed by slot key.
        workspace_name: Workspace name used to derive spoke repo names.
        target_platform: Optional platform label for transitioning proxies.
        has_flags: Whether this repo uses a generated `_transition.bzl`.
        testonly_pins_set: Dict `{pin_name: True}` of testonly pins.
        env_target: Optional flat-environment bundle target label (such as `"//:_env"`).
    """
    repo_ctx = pin_repo_context(
        workspace_name = workspace_name,
        target_platform = target_platform,
        transition_bzl = "//:_transition.bzl" if has_flags else None,
        packages = packages,
        env_target = env_target,
    )
    for base_pin_name in sorted(grouped_pins.keys()):
        base_plan = base_plans.get(base_pin_name)
        extra_plans = extra_plans_by_base.get(base_pin_name, {})
        us_name = underscore_name(base_pin_name)

        maybe_available_keys = []
        sdist_slots = {}
        if base_plan != None:
            for slot_key in base_plan.slots:
                pkg = packages.get(slot_key, {})
                if is_wheel_platform_specific(pkg):
                    maybe_available_keys.append(slot_key)
                if pkg.get("sdist_file"):
                    sdist_slots[slot_key] = True

        extras_maybe_keys = {}
        for extra_name, extra_plan in extra_plans.items():
            extra_avail = [
                slot_key
                for slot_key in extra_plan.slots
                if is_key_wheel_platform_specific(packages, slot_key)
            ]
            if extra_avail:
                extras_maybe_keys[extra_name] = extra_avail

        result = pin_build(
            pin_spec(
                target_name = us_name,
                base_plan = base_plan,
                extra_plans = extra_plans,
                maybe_available_keys = maybe_available_keys,
                extras_maybe_keys = extras_maybe_keys,
                testonly = (base_pin_name in testonly_pins_set),
                sdist_slots = sdist_slots,
            ),
            repo_ctx,
        )
        rctx.file("{}/BUILD.bazel".format(us_name), result.build)
        if result.actual_build:
            rctx.file("__actual/{}/BUILD.bazel".format(us_name), result.actual_build)
