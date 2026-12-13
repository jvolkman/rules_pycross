"""A version-free thin package repo that delegates to workspace state and per-package spokes.

Each user-facing repo is "thin" and 100% version-free: it only contains
version-free pin aliases pointing to `@<ws>__pkg_<name>` spokes, variant
flags referencing `@<ws>__state`, member-local `_markers/` pin resolvers,
`requirements.bzl`, and `modules_mapping`.

The file structure is as follows:
- BUILD.bazel              - Root aliases (`//:package`) and `modules_mapping`.
- requirements.bzl         - Provides `requirement()`, `all_requirements`, and `all_testonly_requirements`.
- <package>/BUILD.bazel    - Pin proxies pointing to `@<ws>__pkg_<name>` targets.
- _markers/BUILD.bazel     - Member-local deduplicated `pycross_pin_resolver` targets (when needed).
- _variants/BUILD.bazel    - This repo's variant flags, `is_<flag>` config_settings, and no-variant errors.
- _backend/<rule>.bzl      - Forwarding aliases to `@<ws>__state//_backend/<rule>.bzl`.
- <subdir>/BUILD.bazel     - Version-free aliases to per-spoke hook targets (e.g. `_cargo/`).
"""

load("//pycross/private/thin_repo:availability.bzl", "render_maybe_build")
load("//pycross/private/thin_repo:common.bzl", "effective_base_pin")
load("//pycross/private/thin_repo:markers.bzl", "render_member_markers_build")
load("//pycross/private/thin_repo:metadata.bzl", "emit_backend_files", "hook_subdir_build", "requirements_bzl")
load("//pycross/private/thin_repo:modules_mapping_deps.bzl", "modules_mapping_deps")
load("//pycross/private/thin_repo:pins.bzl", "append_root_aliases", "emit_pin_directories", "render_env_bundle_lines")
load("//pycross/private/thin_repo:selects.bzl", "compile_pin_plan")
load("//pycross/private/thin_repo:transition.bzl", "render_transition_bzl")
load("//pycross/private/thin_repo:variants.bzl", "collect_variants", "transition_settings", "variants_build")
load(":lock_contract.bzl", "state_flag_label", "state_repo_name")
load(":util.bzl", "parse_package_key")

def _thin_package_repo_impl(rctx):
    workspace_name = rctx.attr.workspace_name
    state_repo = state_repo_name(workspace_name)
    lock = json.decode(rctx.attr.lock_data)
    packages = lock["packages"]
    pins = lock["pins"]
    testonly_pins_set = {p: True for p in lock.get("testonly_pins", [])}

    # This repo's variant flags and conflict sets.
    variant_info = collect_variants(lock.get("variants", []))
    sets_by_qname = {}  # variant_qname -> [conflict set suffixes]
    for set_suffix, vset in sorted(variant_info.sets.items()):
        for qname in vset.qnames:
            sets_by_qname.setdefault(qname, []).append(set_suffix)

    # Compile version-free pin plans and deduplicate `_markers` resolvers once.
    resolvers = {}
    pin_plans = {}
    grouped_pins = {}
    extra_plans_by_base = {}
    for pin_name in sorted(pins.keys()):
        pin_val = pins[pin_name]
        plan = compile_pin_plan(pin_val, sets_by_qname, resolvers, needs_mm = True)
        pin_plans[pin_name] = plan
        parts = parse_package_key(pin_name)
        if parts.name not in grouped_pins:
            grouped_pins[parts.name] = {"base_target": None, "extras": {}}
        if parts.extra:
            grouped_pins[parts.name]["extras"][parts.extra] = pin_val
            extra_plans_by_base.setdefault(parts.name, {})[parts.extra] = plan
        else:
            grouped_pins[parts.name]["base_target"] = pin_val

    base_plans = {}
    for base_name in sorted(grouped_pins.keys()):
        group = grouped_pins[base_name]
        if not group["extras"]:
            base_plans[base_name] = pin_plans[base_name]
            continue
        eff_base = effective_base_pin(group)
        if eff_base != None:
            base_plans[base_name] = compile_pin_plan(eff_base, sets_by_qname, resolvers, needs_mm = False)

    rctx.file("REPO.bazel", "")
    rctx.file(
        "requirements.bzl",
        requirements_bzl(rctx, pin_plans, packages, testonly_pins_set, base_plans = base_plans),
    )

    env_packages = lock.get("env_packages", {})
    markers_content = render_member_markers_build(
        resolvers,
        state_repo,
        has_variants = bool(variant_info.sets),
        env_packages = env_packages,
    )
    if markers_content:
        rctx.file("_markers/BUILD.bazel", markers_content)

    root_build_lines = [
        'load("@rules_pycross//pycross/private:modules_mapping.bzl", "pycross_modules_mapping")',
        'load("@rules_python//python:defs.bzl", "py_library")',
        'package(default_visibility = ["//visibility:public"])',
        "",
        "# Empty library for _maybe_ targets on incompatible platforms.",
        'py_library(name = "_empty_library", visibility = ["//:__subpackages__"])',
        "",
    ]

    # Generate internal platform + transition if needed.
    target_platform = rctx.attr.platform
    settings = transition_settings(
        variant_info,
        rctx.attr.variant_pins,
        rctx.attr.member_name,
        has_other_flags = bool(rctx.attr.flags) or bool(rctx.attr.settings),
    )
    state_overrides = settings.state_overrides
    pins_by_set = settings.pins_by_set
    defaults_by_set = settings.defaults_by_set
    excluded = settings.excluded
    has_flags = bool(rctx.attr.flags) or bool(rctx.attr.settings) or bool(state_overrides)

    if not target_platform and rctx.attr.constraint_values:
        target_platform = "//:_internal_platform"
        root_build_lines.extend([
            "platform(",
            '    name = "_internal_platform",',
            "    constraint_values = [",
        ])
        for cv in rctx.attr.constraint_values:
            root_build_lines.append("        {},".format(json.encode(cv)))
        root_build_lines.extend([
            "    ],",
            ")",
            "",
        ])

    if has_flags:
        rctx.file(
            "_transition.bzl",
            render_transition_bzl(
                rctx.attr.member_name,
                rctx.attr.flags,
                rctx.attr.settings,
                variant_state_label = state_flag_label(state_repo) if state_overrides else "",
                variant_state_overrides = state_overrides,
            ),
        )

    # Collect conditional deps and platform-specific packages for modules_mapping.
    mm = modules_mapping_deps(pin_plans, packages, workspace_name)
    if mm.needs_selects:
        root_build_lines.insert(0, 'load("@bazel_skylib//lib:selects.bzl", "selects")')

    proxy_loads = []
    if env_packages:
        proxy_loads.append("pycross_library_proxy")
    if has_flags or target_platform:
        mapping_name = "_modules_mapping"
        if has_flags:
            root_build_lines.insert(0, 'load("//:_transition.bzl", "pycross_transitioning_file_proxy")')
        else:
            proxy_loads.append("pycross_transitioning_file_proxy")
        root_build_lines.extend([
            "pycross_transitioning_file_proxy(",
            '    name = "modules_mapping",',
            '    actual = ":_modules_mapping",',
        ])
        if target_platform:
            root_build_lines.append("    platform = {},".format(json.encode(target_platform)))
        root_build_lines.extend([")", ""])
    else:
        mapping_name = "modules_mapping"
    if proxy_loads:
        root_build_lines.insert(0, 'load("@rules_pycross//pycross/private:proxy.bzl", {})'.format(
            ", ".join([json.encode(sym) for sym in proxy_loads]),
        ))

    if env_packages:
        root_build_lines.extend(render_env_bundle_lines(env_packages, workspace_name))

    root_build_lines.extend([
        'exports_files(["requirements.bzl"])',
        "",
    ])
    root_build_lines.extend(mm.extra_target_lines)
    root_build_lines.extend([
        "pycross_modules_mapping(",
        "    name = {},".format(json.encode(mapping_name)),
    ])
    root_build_lines.extend(mm.deps_lines)
    root_build_lines.extend([")", ""])

    if mm.maybe_mapping_targets:
        rctx.file("__maybe/BUILD.bazel", render_maybe_build(mm.maybe_mapping_targets, packages, workspace_name))

    append_root_aliases(root_build_lines, grouped_pins)
    rctx.file("BUILD.bazel", "\n".join(root_build_lines))

    emit_pin_directories(
        rctx,
        grouped_pins,
        base_plans,
        extra_plans_by_base,
        packages,
        workspace_name,
        target_platform,
        has_flags,
        testonly_pins_set,
        env_target = "//:_env" if env_packages else None,
    )
    emit_backend_files(rctx, rctx.attr.backend_names, state_repo)

    # Emit <subdir>/BUILD.bazel for any hook subdirs present in this member's pins.
    hook_subdirs = {}
    for pkg in packages.values():
        for subdir in pkg.get("hook_subdirs", []):
            hook_subdirs[subdir] = True
    for subdir in sorted(hook_subdirs.keys()):
        hook_content = hook_subdir_build(base_plans, packages, workspace_name, subdir = subdir)
        if hook_content:
            rctx.file("{}/BUILD.bazel".format(subdir), hook_content)

    variants_content = variants_build(
        variant_info,
        state_repo,
        rctx.attr.member_name,
        pins_by_set = pins_by_set,
        defaults_by_set = defaults_by_set,
        excluded = excluded,
        expose_variant_flags = rctx.attr.expose_variant_flags,
    )
    if variants_content:
        rctx.file("_variants/BUILD.bazel", variants_content)

    if hasattr(rctx, "repo_metadata"):
        return rctx.repo_metadata(reproducible = True)
    return None

thin_package_repo = repository_rule(
    implementation = _thin_package_repo_impl,
    attrs = {
        "lock_data": attr.string(
            doc = "JSON-encoded version-free per-member lock manifest from slim_member_lock().",
            mandatory = True,
        ),
        "workspace_name": attr.string(
            mandatory = True,
            doc = "Workspace name used to derive `@<ws>__state` and `@<ws>__pkg_<name>` repo names.",
        ),
        "member_name": attr.string(
            mandatory = True,
            doc = "User-facing repo name for this member (used in transition rules and diagnostics).",
        ),
        "backend_names": attr.string_list(
            doc = "Registered backend rule names to emit `_backend/<name>.bzl` forwarding aliases for.",
        ),
        "flags": attr.string_list(
            doc = "Normalized `--<label>[=<value>]` flags applied by the repo transition.",
            default = [],
        ),
        "settings": attr.string_dict(
            doc = "Canonical build setting label -> value, applied by the repo transition.",
            default = {},
        ),
        "constraint_values": attr.string_list(
            doc = "List of constraint values to apply to the generated platform.",
            default = [],
        ),
        "platform": attr.string(
            doc = "Existing platform target to use directly.",
        ),
        "variant_pins": attr.string_dict(
            doc = "Conflict set suffix -> qualified name of the variant this repo's flags/settings select. " +
                  "Its transition merges `p:<set>` into `@<ws>__state//:_state`.",
        ),
        "expose_variant_flags": attr.bool(
            doc = "Whether to emit user-facing `_variants` flags in this thin repo.",
            default = True,
        ),
    },
)
