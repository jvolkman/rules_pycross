"""rules_py provider and flag adapter for rules_pycross.

Loaded via `@rules_pycross_internal_config//:provider_adapters.bzl` when
`rules_pycross_py` is present in the Bzlmod dependency graph.
"""

load(
    "@rules_py//py:defs.bzl",
    "ImportDirsInfo",
    "PyWheelsInfo",
    "make_wheel_record",
    RulesPyInfo = "PyInfo",
)
load("//private:wheel_layout.bzl", "filter_wheel_layout", "underscore_name")

def _empty_providers():
    return [
        RulesPyInfo(
            imports = depset(),
            pyi_imports = depset(),
            transitive_sources = depset(),
            transitive_pyi_files = depset(),
            virtual_dependencies = depset(),
            virtual_resolutions = depset(),
        ),
        PyWheelsInfo(
            wheels = depset(order = "postorder"),
        ),
        ImportDirsInfo(
            import_dirs = depset(),
            pyi_import_dirs = depset(),
        ),
    ]

def _wheel_providers(
        *,
        ctx,
        out,
        imp,
        dist_info_dir,
        package_name,
        package_version,
        adapter_metadata,
        install_exclude_globs,
        site_paths_exact,
        deps,
        is_unsupported):
    _ = ctx
    if is_unsupported:
        return _empty_providers()

    wheel_layout = filter_wheel_layout(
        adapter_metadata,
        dist_info_dir = dist_info_dir,
        package_name = package_name,
        package_version = package_version,
        exclude_globs = install_exclude_globs,
    )

    use_layout = bool(site_paths_exact and wheel_layout and wheel_layout.get("top_levels"))
    record = make_wheel_record(
        site_packages_rfpath = imp,
        site_packages_subdir = "site-packages",
        data_subdir = "data",
        package_name = underscore_name(package_name),
        install_tree = out,
        top_levels = wheel_layout.get("top_levels", ()) if use_layout else (),
        top_level_dirs = wheel_layout.get("top_level_dirs", ()) if use_layout else (),
        namespace_top_levels = wheel_layout.get("namespace_top_levels", ()) if use_layout else (),
        namespace_entries = wheel_layout.get("namespace_entries", ()) if use_layout else (),
        namespace_dirs = wheel_layout.get("namespace_dirs", ()) if use_layout else (),
        regular_roots = wheel_layout.get("regular_roots", ()) if use_layout else (),
        native_roots = wheel_layout.get("native_roots", ()) if use_layout else (),
        console_scripts = wheel_layout.get("console_scripts", ()),
        data_files = wheel_layout.get("data_files", ()) if use_layout else (),
    )

    dep_wheels = [d[PyWheelsInfo].wheels for d in deps if PyWheelsInfo in d]
    dep_imports = [d[RulesPyInfo].imports for d in deps if RulesPyInfo in d]
    dep_pyi_imports = [getattr(d[RulesPyInfo], "pyi_imports", depset()) for d in deps if RulesPyInfo in d]
    dep_sources = [d[RulesPyInfo].transitive_sources for d in deps if RulesPyInfo in d]
    dep_pyi_files = [d[RulesPyInfo].transitive_pyi_files for d in deps if RulesPyInfo in d]
    dep_virtual_deps = [d[RulesPyInfo].virtual_dependencies for d in deps if RulesPyInfo in d]
    dep_virtual_resolutions = [d[RulesPyInfo].virtual_resolutions for d in deps if RulesPyInfo in d]
    dep_import_dirs = [d[ImportDirsInfo].import_dirs for d in deps if ImportDirsInfo in d]
    dep_pyi_import_dirs = [d[ImportDirsInfo].pyi_import_dirs for d in deps if ImportDirsInfo in d]

    return [
        RulesPyInfo(
            imports = depset([imp], transitive = dep_imports),
            pyi_imports = depset(transitive = dep_pyi_imports),
            transitive_sources = depset([out], transitive = dep_sources),
            transitive_pyi_files = depset(transitive = dep_pyi_files),
            virtual_dependencies = depset(transitive = dep_virtual_deps),
            virtual_resolutions = depset(transitive = dep_virtual_resolutions),
        ),
        PyWheelsInfo(
            wheels = depset([record], transitive = dep_wheels, order = "postorder"),
            own_wheel = record,
        ),
        ImportDirsInfo(
            import_dirs = depset([out.path + "/site-packages"], transitive = dep_import_dirs),
            pyi_import_dirs = depset(transitive = dep_pyi_import_dirs),
        ),
    ]

def _proxy_providers(*, ctx, actual, deps, is_unsupported):
    _ = ctx
    if is_unsupported:
        return _empty_providers()

    targets = ([actual] if actual != None else []) + list(deps)
    if not targets:
        return _empty_providers()

    if len(targets) == 1:
        t = targets[0]
        providers = []
        if RulesPyInfo in t:
            providers.append(t[RulesPyInfo])
        if PyWheelsInfo in t:
            # Strip `own_wheel` so forwarding proxies are never treated as wheel
            # leaves by py_image_layer.
            providers.append(PyWheelsInfo(wheels = t[PyWheelsInfo].wheels))
        if ImportDirsInfo in t:
            providers.append(t[ImportDirsInfo])
        return providers

    return [
        RulesPyInfo(
            imports = depset(transitive = [t[RulesPyInfo].imports for t in targets if RulesPyInfo in t]),
            pyi_imports = depset(transitive = [getattr(t[RulesPyInfo], "pyi_imports", depset()) for t in targets if RulesPyInfo in t]),
            transitive_sources = depset(transitive = [t[RulesPyInfo].transitive_sources for t in targets if RulesPyInfo in t]),
            transitive_pyi_files = depset(transitive = [t[RulesPyInfo].transitive_pyi_files for t in targets if RulesPyInfo in t]),
            virtual_dependencies = depset(transitive = [t[RulesPyInfo].virtual_dependencies for t in targets if RulesPyInfo in t]),
            virtual_resolutions = depset(transitive = [t[RulesPyInfo].virtual_resolutions for t in targets if RulesPyInfo in t]),
        ),
        PyWheelsInfo(
            wheels = depset(
                order = "postorder",
                transitive = [t[PyWheelsInfo].wheels for t in targets if PyWheelsInfo in t],
            ),
        ),
        ImportDirsInfo(
            import_dirs = depset(transitive = [t[ImportDirsInfo].import_dirs for t in targets if ImportDirsInfo in t]),
            pyi_import_dirs = depset(transitive = [t[ImportDirsInfo].pyi_import_dirs for t in targets if ImportDirsInfo in t]),
        ),
    ]

ADAPTER = struct(
    wheel_providers = _wheel_providers,
    proxy_providers = _proxy_providers,
    extra_py_info_providers = [RulesPyInfo],
    exec_transition_cross_reset = {
        str(Label("@rules_py//uv/private/constraints/platform:platform_libc")): "glibc",
    },
    internal_tool_config_settings = {
        str(Label("@rules_py//py/private/interpreter:python_version")): "",
        str(Label("@rules_py//py/private/interpreter:freethreaded")): False,
        str(Label("@rules_py//uv/private/constraints/platform:platform_libc")): "glibc",
    },
    extra_libc_flags = [
        Label("@rules_py//uv/private/constraints/platform:platform_libc"),
    ],
    extra_precompile_flags = [
        Label("@rules_py//py:precompile"),
    ],
)
