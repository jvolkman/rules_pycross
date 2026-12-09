"""Implementation of `pycross_py_binary` and `pycross_py_test`.

These macros wrap stock `@rules_python` `py_binary` targets with rules_pycross's
own build-time venv planner (`PycrossMakeVenvPlan` / lazy `PycrossMakeVenvTar`)
and pure-Python stage-1 launcher (`venv_launcher.py`), without requiring any
patches to upstream `rules_python` or any C/Rust launcher toolchains.
"""

load("@bazel_skylib//lib:paths.bzl", "paths")
load("@bazel_skylib//rules:common_settings.bzl", "BuildSettingInfo")
load("@rules_cc//cc/common:cc_common.bzl", "cc_common")
load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")
load("@rules_python//python:py_binary.bzl", "py_binary")
load("@rules_python//python:py_executable_info.bzl", "PyExecutableInfo")
load("@rules_python//python:py_info.bzl", "PyInfo")
load("@rules_python//python:py_runtime_info.bzl", "PyRuntimeInfo")
load("@rules_python//python/api:api.bzl", "py_common")
load(":providers.bzl", "PycrossExtractedWheelInfo", "PycrossPackageInfo")
load(":py_executable_attrs.bzl", "py_binary_attr_schema", "py_test_attr_schema_test")
load(
    ":py_executable_common.bzl",
    "AUTODETECTING_SENTINEL",
    "BACKEND_DATA_KIND",
    "build_launch_info_lines",
    "build_unix_wrapper_script",
    "encode_target_suffix",
    "is_pycross_wheel_symlink",
    "register_venv_plan_actions",
    "runfiles_root_path",
)
load(":py_providers.bzl", "PY_COMMON_ATTRS", "merge_py_providers")

_PYTHON_TOOLCHAIN_TYPE = Label("@rules_python//python:toolchain_type")
_BOOTSTRAP_IMPL_LABEL = Label("@rules_python//python/config_settings:bootstrap_impl")
_VENVS_USE_DECLARE_SYMLINK_LABEL = Label("@rules_python//python/config_settings:venvs_use_declare_symlink")

_PycrossVenvManifestsInfo = provider(
    doc = "Transitive per-wheel venv manifests collected across a target's dependency graph.",
    fields = {
        "entries": "depset[struct]: Structs with (manifest, root, package, version).",
    },
)

def _collect_venv_manifests_aspect_impl(target, ctx):
    # If this target is already a `_pycross_strip_wheel_imports` barrier,
    # it already provides `_PycrossVenvManifestsInfo` directly (an aspect must
    # not re-return a provider already on the target).
    if _PycrossVenvManifestsInfo in target:
        return []

    direct = []
    transitive = []
    actual_has_extracted = False

    if hasattr(ctx.rule.attr, "actual") and ctx.rule.attr.actual:
        actuals = (
            ctx.rule.attr.actual if type(ctx.rule.attr.actual) == "list" else [ctx.rule.attr.actual]
        )
        for act in actuals:
            if type(act) != "Target":
                continue
            if _PycrossVenvManifestsInfo in act:
                transitive.append(act[_PycrossVenvManifestsInfo].entries)
            if PycrossExtractedWheelInfo in act:
                actual_has_extracted = True

    if hasattr(ctx.rule.attr, "deps") and ctx.rule.attr.deps:
        deps = (
            ctx.rule.attr.deps if type(ctx.rule.attr.deps) == "list" else [ctx.rule.attr.deps]
        )
        for dep in deps:
            if type(dep) != "Target":
                continue
            if _PycrossVenvManifestsInfo in dep:
                transitive.append(dep[_PycrossVenvManifestsInfo].entries)

    if not actual_has_extracted and PycrossExtractedWheelInfo in target:
        extracted = target[PycrossExtractedWheelInfo]
        manifest = getattr(extracted, "venv_manifest", None)
        if manifest != None:
            pkg_info = target[PycrossPackageInfo] if PycrossPackageInfo in target else None
            direct.append(struct(
                manifest = manifest,
                root = runfiles_root_path(ctx.workspace_name, extracted.site_packages.short_path),
                package = pkg_info.package_name if pkg_info else "",
                version = pkg_info.package_version if pkg_info else "",
            ))

    return [
        _PycrossVenvManifestsInfo(
            entries = depset(direct, transitive = transitive, order = "preorder"),
        ),
    ]

_collect_venv_manifests_aspect = aspect(
    implementation = _collect_venv_manifests_aspect_impl,
    attr_aspects = ["deps", "actual"],
)

def _pycross_strip_wheel_imports_impl(ctx):
    """Strips pycross wheel `imports` and `venv_symlinks` from `PyInfo` without a transition.

    This keeps all transitive `py_library`, `pycross_wheel_library`, and
    `py_library.data` targets in the standard target configuration (preserving
    cache sharing with stock `py_binary` and preventing any transition pollution
    of helper `py_binary` targets in transitive `data` attributes) while giving
    the inner `py_binary` a clean skeleton venv free of per-wheel `sys.path`
    entries and analysis-time wheel symlink conflicts.
    """
    manifests_depsets = [
        dep[_PycrossVenvManifestsInfo].entries
        for dep in ctx.attr.deps
        if _PycrossVenvManifestsInfo in dep
    ]
    manifests = depset(transitive = manifests_depsets, order = "preorder")
    manifest_list = manifests.to_list()

    merged = merge_py_providers(
        ctx,
        ctx.attr.deps,
        uses_shared_libraries = False,
    )
    raw_py = merged.py_info

    # Also merge any pycross manifest entries carried via PyInfo.backend_data
    # (for example, when forwarded by a custom Starlark rule whose dependency
    # attribute is not traversed by `_collect_venv_manifests_aspect`).
    raw_backend_data = getattr(raw_py, "backend_data", None)
    backend_manifests = []
    if raw_backend_data != None:
        seen_keys = {(e.root, e.manifest.path): True for e in manifest_list}
        for entry in raw_backend_data.to_list():
            if entry.kind == BACKEND_DATA_KIND:
                key = (entry.data.root, entry.data.manifest.path)
                if key not in seen_keys:
                    seen_keys[key] = True
                    backend_manifests.append(entry.data)
    if backend_manifests:
        manifests = depset(direct = backend_manifests, transitive = [manifests], order = "preorder")
        manifest_list = manifests.to_list()

    if manifest_list:
        wheel_roots = {e.root: True for e in manifest_list}
        wheel_site_packages = {paths.join(e.root, "site-packages"): True for e in manifest_list}

        kept_imports = [
            imp
            for imp in raw_py.imports.to_list()
            if imp not in wheel_site_packages
        ]
        kept_symlinks = [
            sym
            for sym in getattr(raw_py, "venv_symlinks", depset()).to_list()
            if not is_pycross_wheel_symlink(sym, wheel_roots)
        ]

        api = py_common.get(ctx)
        builder = api.PyInfoBuilder()
        builder.transitive_sources.add(raw_py.transitive_sources)
        for field_name in (
            "transitive_original_sources",
            "transitive_pyc_files",
            "transitive_pyi_files",
            "transitive_implicit_pyc_files",
            "transitive_implicit_pyc_source_files",
        ):
            val = getattr(raw_py, field_name, None)
            if val != None:
                getattr(builder, field_name).add(val)
        builder.imports.add(kept_imports)
        if kept_symlinks:
            builder.venv_symlinks.add(kept_symlinks)

        # Preserve any non-pycross backend_data entries while dropping rules_pycross
        # manifest entries so the inner py_binary never double-runs the executable
        # backend hook when both pycross_py_binary and the backend toolchain are used.
        if raw_backend_data != None and hasattr(builder, "backend_data"):
            kept_backend_data = [
                entry
                for entry in raw_backend_data.to_list()
                if entry.kind != BACKEND_DATA_KIND
            ]
            if kept_backend_data:
                builder.backend_data.add(kept_backend_data)
        builder.set_has_py2_only_sources(raw_py.has_py2_only_sources)
        builder.set_has_py3_only_sources(raw_py.has_py3_only_sources)
        builder.set_uses_shared_libraries(raw_py.uses_shared_libraries)
        py_info = builder.build()
    else:
        py_info = raw_py

    providers = [
        DefaultInfo(runfiles = merged.runfiles),
        py_info,
        _PycrossVenvManifestsInfo(entries = manifests),
        coverage_common.instrumented_files_info(
            ctx,
            dependency_attributes = ["deps"],
        ),
    ]
    cc_infos = [dep[CcInfo] for dep in ctx.attr.deps if CcInfo in dep]
    if cc_infos:
        providers.append(cc_common.merge_cc_infos(cc_infos = cc_infos))
    return providers

_pycross_strip_wheel_imports = rule(
    implementation = _pycross_strip_wheel_imports_impl,
    attrs = dict({
        "deps": attr.label_list(
            providers = [[PyInfo], [CcInfo]],
            aspects = [_collect_venv_manifests_aspect],
        ),
    }, **PY_COMMON_ATTRS),
    provides = [DefaultInfo, PyInfo, _PycrossVenvManifestsInfo],
)

def _resolve_venv_paths(ctx, actual, runtime, is_windows):
    """Determines site-packages rel, bin/include dirs, stage2, and venv paths."""
    exec_info = actual[PyExecutableInfo]

    # On Windows, CPython's `site.py` always looks for `Lib/site-packages`
    # relative to `pyvenv.cfg`; planning `Lib/site-packages` unconditionally on
    # Windows (and rewriting `VENV_SITE_PACKAGES` in `venv_launcher.py`) keeps
    # `rules_python` 1.7-2.x uniform.
    if is_windows:
        site_packages_rel = "Lib/site-packages"
        bin_dir = "Scripts"
        include_dir = "Include"
    else:
        version_info = getattr(runtime, "interpreter_version_info", None) if runtime else None
        if version_info:
            py_ver = "{}.{}".format(version_info.major, version_info.minor)
        else:
            py_ver = ctx.attr._python_version_major_minor[config_common.FeatureFlagInfo].value
        if runtime and "t" in getattr(runtime, "abi_flags", ""):
            py_ver += "t"
        site_packages_rel = "lib/python{}/site-packages".format(py_ver)
        bin_dir = "bin"
        include_dir = "include"

    stage2_file = getattr(exec_info, "stage2_bootstrap", None)
    if stage2_file != None:
        stage2_rf = runfiles_root_path(ctx.workspace_name, stage2_file.short_path)
    else:
        inner_exe = actual[DefaultInfo].files_to_run.executable
        inner_exe_rf = runfiles_root_path(ctx.workspace_name, inner_exe.short_path)
        inner_base = (
            inner_exe.basename[:-4] if (is_windows and inner_exe.basename.endswith(".exe")) else inner_exe.basename
        )
        stage2_rf = paths.join(
            paths.dirname(inner_exe_rf),
            "_{}_stage2_bootstrap.py".format(inner_base),
        )

    interpreter_is_runfile = False
    if runtime and runtime.interpreter:
        python_binary_actual = runfiles_root_path(
            ctx.workspace_name,
            runtime.interpreter.short_path,
        )
        interpreter_is_runfile = True
    elif (
        runtime and
        runtime.interpreter_path and
        runtime.interpreter_path != AUTODETECTING_SENTINEL
    ):
        python_binary_actual = runtime.interpreter_path
    else:
        python_binary_actual = exec_info.interpreter_path or "python3"
        interpreter_is_runfile = (
            not python_binary_actual.startswith("/") and
            "/" in python_binary_actual and
            not (len(python_binary_actual) >= 2 and python_binary_actual[1] == ":")
        )

    venv_py_file = getattr(exec_info, "venv_python_exe", None)
    if venv_py_file != None:
        python_binary_rf = runfiles_root_path(ctx.workspace_name, venv_py_file.short_path)
        venv_root_rf = paths.dirname(paths.dirname(python_binary_rf))
    else:
        inner_repo = actual.label.workspace_name or ctx.workspace_name
        venv_dir_name = "_{}.venv".format(actual.label.name.lstrip("_"))
        venv_root_rf = paths.join(inner_repo, actual.label.package, venv_dir_name)
        py_basename = paths.basename(python_binary_actual)
        python_binary_rf = paths.join(venv_root_rf, bin_dir, py_basename)

    return struct(
        site_packages_rel = site_packages_rel,
        bin_dir = bin_dir,
        include_dir = include_dir,
        stage2_rf = stage2_rf,
        venv_root_rf = venv_root_rf,
        python_binary_rf = python_binary_rf,
        python_binary_actual = python_binary_actual,
        interpreter_is_runfile = interpreter_is_runfile,
    )

def _pycross_py_executable_impl(ctx):
    actual = ctx.attr.actual
    is_windows = ctx.target_platform_has_constraint(
        ctx.attr._windows_constraint[platform_common.ConstraintValueInfo],
    )
    if PyRuntimeInfo in actual:
        runtime = actual[PyRuntimeInfo]
    elif ctx.toolchains[_PYTHON_TOOLCHAIN_TYPE]:
        runtime = ctx.toolchains[_PYTHON_TOOLCHAIN_TYPE].py3_runtime
    else:
        runtime = None

    vp = _resolve_venv_paths(ctx, actual, runtime, is_windows)

    supports_build_time_venv = getattr(runtime, "supports_build_time_venv", True) if runtime else False
    venvs_use_declare_symlink = (
        ctx.attr._venvs_use_declare_symlink[BuildSettingInfo].value == "yes"
    )
    exec_info = actual[PyExecutableInfo]
    interp_symlinks = getattr(exec_info, "venv_interpreter_symlinks", None)
    has_runtime_interp_symlinks = bool(interp_symlinks and interp_symlinks.to_list())
    venv_interp_rf = getattr(exec_info, "venv_interpreter_runfiles", None)
    missing_venv_interp_rf = (
        venv_interp_rf != None and
        not venv_interp_rf.files.to_list() and
        not venv_interp_rf.symlinks.to_list() and
        not venv_interp_rf.root_symlinks.to_list()
    )
    venv_py_file = getattr(exec_info, "venv_python_exe", None)
    venv_py_is_stub = venv_py_file != None and not getattr(venv_py_file, "is_symlink", True)
    recreate_venv_at_runtime = (
        is_windows or
        not supports_build_time_venv or
        not venvs_use_declare_symlink or
        ctx.attr.force_recreate_venv or
        has_runtime_interp_symlinks or
        missing_venv_interp_rf or
        venv_py_is_stub
    )

    manifest_entries = (
        actual[_PycrossVenvManifestsInfo].entries.to_list() if _PycrossVenvManifestsInfo in actual else []
    )

    venv_plan = None
    venv_symlinks_tar = None
    if manifest_entries:
        suffix = encode_target_suffix(ctx.label.name)
        venv_plan = ctx.actions.declare_file("_pycross_plan_{}.venv_plan.txt".format(suffix))
        venv_symlinks_tar = ctx.actions.declare_file("_pycross_plan_{}.venv_symlinks.tar".format(suffix))

        split_mode = (
            ctx.attr.split_mode if ctx.attr.split_mode != "auto" else ctx.attr._venv_split_mode[BuildSettingInfo].value
        )
        register_venv_plan_actions(
            ctx,
            manifest_entries = manifest_entries,
            vp = vp,
            split_mode = split_mode,
            venv_plan = venv_plan,
            venv_symlinks_tar = venv_symlinks_tar,
            planner_executable = ctx.executable._planner,
        )

    venv_plan_rf = (
        runfiles_root_path(ctx.workspace_name, venv_plan.short_path) if venv_plan else ""
    )

    app_symlinks = getattr(exec_info, "venv_app_symlinks", None)
    launch_lines = build_launch_info_lines(
        ctx,
        vp = vp,
        venv_plan_rf = venv_plan_rf,
        recreate_venv_at_runtime = recreate_venv_at_runtime,
        interpreter_args = ctx.attr.interpreter_args,
        runtime_venv_symlinks = app_symlinks.to_list() if app_symlinks != None else (),
    )

    extra_files = [venv_plan] if venv_plan else []
    if is_windows:
        exe = ctx.actions.declare_file(ctx.label.name + ".bat")
        launch_info_file = ctx.actions.declare_file(
            exe.basename + ".launch_info",
            sibling = exe,
        )
        ctx.actions.write(launch_info_file, "\n".join(launch_lines) + "\n")
        launcher_py = ctx.files._launcher[0]
        launcher_py_rf = runfiles_root_path(ctx.workspace_name, launcher_py.short_path)
        launcher_py_win = launcher_py_rf.replace("/", "\\")

        bat_lines = [
            "@echo off",
            "setlocal",
            'set "RF=%RUNFILES_DIR%"',
            'set "MF=%RUNFILES_MANIFEST_FILE%"',
            'set "LAUNCHER="',
            'if not "%RF%"=="" if exist "%RF%\\{}" set "LAUNCHER=%RF%\\{}"'.format(
                launcher_py_win,
                launcher_py_win,
            ),
            'if "%LAUNCHER%"=="" if not "%MF%"=="" for /f "usebackq tokens=1,* delims= " %%a in (`findstr /b /c:"{} " "%MF%"`) do set "LAUNCHER=%%b"'.format(
                launcher_py_rf,
            ),
            'if "%LAUNCHER%"=="" if exist "%~f0.runfiles\\{}" ('.format(launcher_py_win),
            '  set "RF=%~f0.runfiles"',
            '  set "MF="',
            '  set "RUNFILES_DIR=%~f0.runfiles"',
            '  set "RUNFILES_MANIFEST_FILE="',
            '  set "LAUNCHER=%~f0.runfiles\\{}"'.format(launcher_py_win),
            ")",
            'if "%LAUNCHER%"=="" if exist "%~f0.runfiles_manifest" (',
            '  set "RF="',
            '  set "MF=%~f0.runfiles_manifest"',
            '  set "RUNFILES_DIR="',
            '  set "RUNFILES_MANIFEST_FILE=%~f0.runfiles_manifest"',
            ")",
            'if "%LAUNCHER%"=="" if not exist "%~f0.runfiles_manifest" if exist "%~f0.runfiles\\MANIFEST" (',
            '  set "RF="',
            '  set "MF=%~f0.runfiles\\MANIFEST"',
            '  set "RUNFILES_DIR="',
            '  set "RUNFILES_MANIFEST_FILE=%~f0.runfiles\\MANIFEST"',
            ")",
            'if "%LAUNCHER%"=="" if not "%MF%"=="" for /f "usebackq tokens=1,* delims= " %%a in (`findstr /b /c:"{} " "%MF%"`) do set "LAUNCHER=%%b"'.format(
                launcher_py_rf,
            ),
        ]
        if vp.interpreter_is_runfile:
            py_win = vp.python_binary_actual.replace("/", "\\")
            bat_lines.extend([
                'set "PY_EXE="',
                'if not "%RF%"=="" if exist "%RF%\\{}" set "PY_EXE=%RF%\\{}"'.format(
                    py_win,
                    py_win,
                ),
                'if "%PY_EXE%"=="" if not "%MF%"=="" for /f "usebackq tokens=1,* delims= " %%a in (`findstr /b /c:"{} " "%MF%"`) do set "PY_EXE=%%b"'.format(
                    vp.python_binary_actual,
                ),
            ])
        else:
            bat_lines.append('set "PY_EXE={}"'.format(vp.python_binary_actual))

        bat_lines.extend([
            '"%PY_EXE%" -I -S "%LAUNCHER%" "%~f0.launch_info" %*',
            "exit /b %ERRORLEVEL%",
            "",
        ])
        ctx.actions.write(exe, "\r\n".join(bat_lines), is_executable = True)
        extra_runfiles = ctx.runfiles(
            files = [exe, launch_info_file, launcher_py] + extra_files,
        )
    else:
        exe = ctx.actions.declare_file(ctx.label.name)
        launch_info_file = ctx.actions.declare_file(
            exe.basename + ".launch_info",
            sibling = exe,
        )
        ctx.actions.write(launch_info_file, "\n".join(launch_lines) + "\n")
        launcher_py = ctx.files._launcher[0]
        launcher_py_rf = runfiles_root_path(ctx.workspace_name, launcher_py.short_path)
        launch_info_rf = runfiles_root_path(ctx.workspace_name, launch_info_file.short_path)
        sh_content = build_unix_wrapper_script(
            vp = vp,
            venv_plan_rf = venv_plan_rf,
            recreate_venv_at_runtime = recreate_venv_at_runtime,
            launcher_py_rf = launcher_py_rf,
            launch_info_rf = launch_info_rf,
            interpreter_args = ctx.attr.interpreter_args,
        )
        ctx.actions.write(exe, sh_content, is_executable = True)
        extra_runfiles = ctx.runfiles(
            files = [exe, launch_info_file, launcher_py] + extra_files,
        )

    data_runfiles = ctx.runfiles(
        transitive_files = depset(
            transitive = [d[DefaultInfo].files for d in ctx.attr.data],
        ),
    ).merge_all([d[DefaultInfo].default_runfiles for d in ctx.attr.data])

    runfiles = extra_runfiles.merge_all([
        actual[DefaultInfo].default_runfiles,
        data_runfiles,
    ])

    merged_env = {}
    merged_inherit = []
    if RunEnvironmentInfo in actual:
        merged_env.update(actual[RunEnvironmentInfo].environment)
        merged_inherit.extend(actual[RunEnvironmentInfo].inherited_environment)
    for k, v in ctx.attr.env.items():
        expanded = ctx.expand_location(v, targets = ctx.attr.data)
        merged_env[k] = ctx.expand_make_variables("env", expanded, {})
    for env_var in ctx.attr.env_inherit:
        if env_var not in merged_inherit:
            merged_inherit.append(env_var)

    output_groups = {}
    if OutputGroupInfo in actual:
        actual_og = actual[OutputGroupInfo]
        for group_name in dir(actual_og):
            group_val = getattr(actual_og, group_name)
            if type(group_val) == "depset":
                output_groups[group_name] = group_val
    if venv_plan != None:
        output_groups["python_venv_plan"] = depset([venv_plan])
    if venv_symlinks_tar != None:
        output_groups["python_venv_symlinks_tar"] = depset([venv_symlinks_tar])

    providers = [
        DefaultInfo(
            executable = exe,
            files = depset([exe, launch_info_file]),
            runfiles = runfiles,
        ),
        actual[PyInfo],
        actual[PyExecutableInfo],
        RunEnvironmentInfo(
            environment = merged_env,
            inherited_environment = merged_inherit,
        ),
        coverage_common.instrumented_files_info(
            ctx,
            dependency_attributes = ["actual"],
        ),
        OutputGroupInfo(**output_groups),
    ]
    if PyRuntimeInfo in actual:
        providers.append(actual[PyRuntimeInfo])
    return providers

# buildifier: disable=attr-licenses
_COMMON_WRAPPER_ATTRS = {
    "actual": attr.label(
        mandatory = True,
        providers = [PyInfo, PyExecutableInfo],
        aspects = [_collect_venv_manifests_aspect],
    ),
    "data": attr.label_list(
        allow_files = True,
        doc = "Runtime data files for this target.",
    ),
    "distribs": attr.string_list(),
    "env": attr.string_dict(
        doc = "Environment variables set when running the target (supports `$(rootpath)` / `$(execpath)` and Make variables).",
    ),
    "env_inherit": attr.string_list(
        doc = "Additional environment variable names inherited from the outer environment.",
    ),
    "force_recreate_venv": attr.bool(
        default = False,
        doc = "Internal: set when per-target config_settings disable build-time venv symlinks.",
    ),
    "interpreter_args": attr.string_list(
        doc = "Interpreter flags forwarded to Python before the stage-2 bootstrap.",
    ),
    # buildifier: disable=attr-license
    "licenses": attr.license() if hasattr(attr, "license") else attr.string_list(),
    "split_mode": attr.string(
        default = "auto",
        values = ["auto", "coarse", "all_so"],
        doc = "Override `--@rules_pycross//pycross/settings:venv_split_mode` for this target.",
    ),
    "_launcher": attr.label(
        default = Label("//pycross/private/tools:venv_launcher"),
        allow_files = True,
        cfg = "target",
    ),
    "_planner": attr.label(
        default = Label("//pycross/private/tools:venv_plan_maker"),
        cfg = "exec",
        executable = True,
    ),
    "_python_version_major_minor": attr.label(
        default = Label("@rules_python//python/config_settings:python_version_major_minor"),
    ),
    "_venv_split_mode": attr.label(
        default = Label("//pycross/settings:venv_split_mode"),
    ),
    "_venvs_use_declare_symlink": attr.label(
        default = Label("@rules_python//python/config_settings:venvs_use_declare_symlink"),
    ),
    "_windows_constraint": attr.label(
        default = Label("@platforms//os:windows"),
    ),
}

_WRAPPER_EXEC_GROUPS = {
    "cpp_link": exec_group(),
    "py_precompile": exec_group(),
}

_pycross_py_binary = rule(
    implementation = _pycross_py_executable_impl,
    attrs = _COMMON_WRAPPER_ATTRS,
    exec_groups = _WRAPPER_EXEC_GROUPS,
    executable = True,
    toolchains = [
        config_common.toolchain_type(_PYTHON_TOOLCHAIN_TYPE, mandatory = False),
    ],
)

_pycross_py_test = rule(
    implementation = _pycross_py_executable_impl,
    attrs = _COMMON_WRAPPER_ATTRS,
    exec_groups = _WRAPPER_EXEC_GROUPS,
    test = True,
    toolchains = [
        config_common.toolchain_type(_PYTHON_TOOLCHAIN_TYPE, mandatory = False),
    ],
)

_OUTER_ONLY_COMMON_ATTRS = (
    "applicable_licenses",
    "args",
    "aspect_hints",
    "data",
    "deprecation",
    "distribs",
    "env",
    "env_inherit",
    "exec_compatible_with",
    "exec_group_compatible_with",
    "expect_failure",
    "licenses",
    "output_licenses",
    "package_metadata",
    "split_mode",
    "tags",
    "testonly",
    "toolchains",
)

_OUTER_ONLY_TEST_ATTRS = (
    "flaky",
    "local",
    "shard_count",
    "size",
    "timeout",
)

_SHARED_ATTRS = (
    "compatible_with",
    "exec_properties",
    "features",
    "interpreter_args",
    "restricted_to",
    "target_compatible_with",
)

def _infer_main(name, srcs):
    """Infers the main source file matching `py_binary`'s `<name>.py` default."""
    default_main = name + ".py"
    if type(srcs) == "list":
        slash_suffix = "/" + default_main
        colon_suffix = ":" + default_main
        for src in srcs:
            if type(src) == "Label":
                if src.name == default_main or src.name.endswith(slash_suffix):
                    return src
            elif type(src) == "string" and (
                src == default_main or
                src.endswith(slash_suffix) or
                src.endswith(colon_suffix)
            ):
                return src
    return default_main

def _merge_bootstrap_script_config(user_config_settings):
    """Ensures `bootstrap_impl=script` so `rules_python` creates the skeleton venv."""
    if user_config_settings == None:
        return {_BOOTSTRAP_IMPL_LABEL: "script"}
    if type(user_config_settings) != "dict":
        fail("config_settings must be a dict, got {}".format(type(user_config_settings)))
    merged = {}
    for k, v in user_config_settings.items():
        k_label = native.package_relative_label(k) if type(k) == "string" else k
        if k_label == _BOOTSTRAP_IMPL_LABEL:
            continue
        merged[k] = v
    merged[_BOOTSTRAP_IMPL_LABEL] = "script"
    return merged

def _pycross_py_executable_macro_impl(name, visibility, *, is_test, **kwargs):
    deps_name = name + "__pycross_deps"
    inner_name = name + "__pycross_inner"

    outer_only = _OUTER_ONLY_COMMON_ATTRS + (_OUTER_ONLY_TEST_ATTRS if is_test else ())
    inner_kwargs = {}
    outer_kwargs = {}

    for k, v in kwargs.items():
        if v == None:
            continue
        if k in outer_only:
            outer_kwargs[k] = v
        elif k in _SHARED_ATTRS:
            inner_kwargs[k] = v
            outer_kwargs[k] = v
        else:
            inner_kwargs[k] = v

    if not inner_kwargs.get("main") and not inner_kwargs.get("main_module"):
        inner_kwargs["main"] = _infer_main(name, inner_kwargs.get("srcs", []))

    merged_config_settings = _merge_bootstrap_script_config(
        inner_kwargs.get("config_settings"),
    )
    inner_kwargs["config_settings"] = merged_config_settings
    for k, v in merged_config_settings.items():
        k_label = native.package_relative_label(k) if type(k) == "string" else k
        if k_label == _VENVS_USE_DECLARE_SYMLINK_LABEL and v == "no":
            outer_kwargs["force_recreate_venv"] = True

    if is_test and "stamp" not in inner_kwargs:
        inner_kwargs["stamp"] = 0

    inner_tags = ["manual"]
    user_tags = outer_kwargs.get("tags")
    if type(user_tags) == "list":
        for tag in user_tags:
            if tag not in inner_tags:
                inner_tags.append(tag)
    inner_kwargs["tags"] = inner_tags

    if "testonly" in outer_kwargs:
        inner_kwargs["testonly"] = outer_kwargs["testonly"]
    elif is_test:
        inner_kwargs["testonly"] = True

    user_deps = inner_kwargs.pop("deps", [])
    deps_kwargs = {
        "deps": user_deps,
        "tags": inner_tags,
    }
    if "testonly" in inner_kwargs:
        deps_kwargs["testonly"] = inner_kwargs["testonly"]
    for attr_name in ("compatible_with", "restricted_to", "target_compatible_with"):
        if attr_name in inner_kwargs:
            deps_kwargs[attr_name] = inner_kwargs[attr_name]

    _pycross_strip_wheel_imports(
        name = deps_name,
        **deps_kwargs
    )

    inner_kwargs["deps"] = [":" + deps_name]

    py_binary(
        name = inner_name,
        **inner_kwargs
    )

    wrapper_rule = _pycross_py_test if is_test else _pycross_py_binary
    wrapper_rule(
        name = name,
        actual = ":" + inner_name,
        visibility = visibility,
        **outer_kwargs
    )

def _pycross_py_binary_macro_impl(name, visibility, **kwargs):
    _pycross_py_executable_macro_impl(name, visibility, is_test = False, **kwargs)

def _pycross_py_test_macro_impl(name, visibility, **kwargs):
    _pycross_py_executable_macro_impl(name, visibility, is_test = True, **kwargs)

_SHARED_MACRO_ATTRS = {
    "config_settings": attr.label_keyed_string_dict(
        configurable = False,
        doc = "Config settings to override for this target.",
    ),
    "env_inherit": attr.string_list(
        doc = "Additional environment variable names inherited from the outer environment.",
    ),
    "split_mode": attr.string(
        default = "auto",
        values = ["auto", "coarse", "all_so"],
        configurable = False,
        doc = "Override `--@rules_pycross//pycross/settings:venv_split_mode` for this target.",
    ),
}

pycross_py_binary = macro(
    doc = """\
Defines a Python executable with build-time planned venv assembly.

Wraps a private `@rules_python` `py_binary` with a build-time venv planner
(`PycrossMakeVenvPlan` / lazy `PycrossMakeVenvTar`) and pure-Python stage-1
launcher. `pycross_wheel_library` dependencies (direct or transitive through
regular `py_library` targets) are collected via their per-wheel manifests
and assembled into a single merged virtual environment at launch time without
analysis-time wheel symlink conflicts or per-wheel `sys.path` entries.

Exposes `OutputGroupInfo` groups `python_venv_plan` and
`python_venv_symlinks_tar` (for pre-baking OCI container layers).
""",
    implementation = _pycross_py_binary_macro_impl,
    inherit_attrs = py_binary_attr_schema,
    attrs = _SHARED_MACRO_ATTRS,
)

pycross_py_test = macro(
    doc = """\
Defines a Python test target with build-time planned venv assembly.

Same build-time venv planning and stage-1 launcher behavior as
`pycross_py_binary`, producing a Bazel test target.
""",
    implementation = _pycross_py_test_macro_impl,
    inherit_attrs = py_test_attr_schema_test,
    attrs = _SHARED_MACRO_ATTRS,
)
