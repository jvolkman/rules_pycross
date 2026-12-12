"""Metadata, requirements, backend forwarding, and hook-subdir files for thin package repos."""

load("//pycross/private:build_text.bzl", "alias")
load("//pycross/private:lock_contract.bzl", "spoke_slot_label")
load("//pycross/private:util.bzl", "base_package_key", "parse_package_key", "underscore_name")
load(":common.bzl", "is_key_wheel_platform_specific", "safe_name")
load(":selects.bzl", "direct_pin_plan", "target_select")

_requirement_func = """\
load("@pypackaging.bzl", "pypackaging")

def requirement(pkg):
    extra = None
    if "[" in pkg:
        pkg, extra = pkg.split("[", 1)
        extra = pypackaging.utils.canonicalize_name(extra.rstrip("]"))

    pkg = pypackaging.utils.canonicalize_name(pkg)
    pkg_dir = pkg.replace("-", "_")

    if extra:
        return "@@{repo_name}//%s:[%s]" % (pkg_dir, extra)
    return "@@{repo_name}//%s" % (pkg_dir)
"""

def requirements_bzl(rctx, pin_plans, packages, testonly_pins = {}, base_plans = None):
    """Render `requirements.bzl` exporting `requirement()`, `all_requirements`, and `all_testonly_requirements`.

    Args:
        rctx: Repository context (uses `rctx.name`).
        pin_plans: Dict `{pin_name: pin_plan}` compiled by `compile_pin_plan`.
        packages: Slimmed member packages dict.
        testonly_pins: Set/dict of pin names marked testonly.
        base_plans: Optional dict `{base_pin_name: effective_base_pin_plan}` so
            base pins match the exact `:maybe` emission logic in `emit_pin_directories`.

    Returns:
        Generated `requirements.bzl` file content.
    """
    entries = {False: [], True: []}  # testonly -> requirement labels
    for pin in sorted(pin_plans.keys()):
        pin_parts = parse_package_key(pin)
        if base_plans != None and not pin_parts.extra and pin_parts.name in base_plans:
            plan = base_plans[pin_parts.name]
        else:
            plan = pin_plans[pin]

        # Route through :maybe when any slot of this pin has platform-specific
        # wheels OR when the pin is conditional without a fallback, so inactive
        # variants/markers become _empty_library instead of no_match_error.
        is_conditional = (plan.unconditional == None and not plan.fallback) or any([
            is_key_wheel_platform_specific(packages, slot_key)
            for slot_key in plan.slots
        ])

        us_pin = underscore_name(pin_parts.name)
        if pin_parts.extra:
            if is_conditional:
                label = "@@{repo_name}//{pin}:[{extra}]_maybe".format(repo_name = rctx.name, pin = us_pin, extra = pin_parts.extra)
            else:
                label = "@@{repo_name}//{pin}:[{extra}]".format(repo_name = rctx.name, pin = us_pin, extra = pin_parts.extra)
        elif is_conditional:
            label = "@@{repo_name}//{pin}:{maybe}".format(repo_name = rctx.name, pin = us_pin, maybe = safe_name(us_pin, "maybe"))
        else:
            label = "@@{repo_name}//{pin}".format(repo_name = rctx.name, pin = us_pin)
        entries[pin in testonly_pins or pin_parts.name in testonly_pins].append(label)

    lines = [
        _requirement_func.format(repo_name = rctx.name),
        "",
        "# All pinned requirements, excluding testonly ones",
        "all_requirements = [",
    ]
    lines.extend(['    "{}",'.format(label) for label in entries[False]])
    lines.extend([
        "]",
        "",
        "# All testonly pinned requirements",
        "all_testonly_requirements = [",
    ])
    lines.extend(['    "{}",'.format(label) for label in entries[True]])
    lines.append("]")
    return "\n".join(lines) + "\n"

def emit_backend_files(rctx, backend_names, state_repo):
    """Generate `_backend/BUILD.bazel` and forwarding macro `.bzl` files.

    Args:
        rctx: Repository context used to write generated files.
        backend_names: Iterable of backend macro names to forward.
        state_repo: Apparent name of the workspace's `@<ws>__state` repo.
    """
    if not backend_names:
        return
    rctx.file(
        "_backend/BUILD.bazel",
        "exports_files(glob(['*.bzl']))\n",
    )
    for macro_name in sorted(backend_names):
        lines = [
            '"""Backend macro alias for this thin repo."""',
            "",
            'load("@{}//_backend:{}.bzl", _{} = "{}")'.format(state_repo, macro_name, macro_name, macro_name),
            "",
            "{} = _{}".format(macro_name, macro_name),
            "",
        ]
        rctx.file("_backend/{}.bzl".format(macro_name), "\n".join(lines))

def hook_subdir_build(base_plans, packages, workspace_name, subdir = "_cargo"):
    """Render `<subdir>/BUILD.bazel` aliases for packages with matching spoke hook subdirs.

    Args:
        base_plans: Dict mapping base pin name to its compiled `pin_plan`.
        packages: Slimmed member packages dict keyed by slot key.
        workspace_name: Workspace name used to reference spoke repos.
        subdir: Hook subdirectory name (such as `"_cargo"`).

    Returns:
        Generated BUILD file content as a string, or None when no packages match.
    """
    lines = [
        'package(default_visibility = ["//visibility:public"])',
        "",
    ]
    has_targets = False
    hook_label_fn = lambda skey: spoke_slot_label(workspace_name, base_package_key(skey), "hook", subdir = subdir)
    for base_pin_name in sorted(base_plans.keys()):
        plan = base_plans[base_pin_name]
        if plan == None:
            continue
        matched_slots = {
            slot_key: True
            for slot_key in plan.slots
            if subdir in packages.get(base_package_key(slot_key), {}).get("hook_subdirs", [])
        }
        if not matched_slots:
            continue

        sel = target_select(direct_pin_plan(plan), hook_label_fn, slot_filter = matched_slots)
        lines.extend(alias(underscore_name(base_pin_name), sel.expr, actual_is_expr = True))
        has_targets = True

    if not has_targets:
        return None
    return "\n".join(lines)
