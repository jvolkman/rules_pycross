"""`rules_python` `PyExecutableBackendInfo` toolchain implementation for `rules_pycross`.

Allows unmodified stock `@rules_python//python:defs.bzl` `py_binary` and `py_test`
targets to use `rules_pycross`'s build-time venv planner (`PycrossMakeVenvPlan` /
lazy `PycrossMakeVenvTar`) and pure-Python stage-1 launcher whenever their
transitive dependency graph includes `pycross_wheel_library` targets.

Targets without `rules_pycross` wheels (including `rules_python`'s own internal
tools and the inner `py_binary` of `pycross_py_binary`) receive a no-op fallback
to stock `rules_python`.
"""

load("@bazel_skylib//lib:paths.bzl", "paths")
load("@bazel_skylib//rules:common_settings.bzl", "BuildSettingInfo")
load(
    "@rules_pycross_internal_config//:executable_backend_compat.bzl",
    "EXECUTABLE_BACKEND_TOOLCHAIN_TYPE",
    "HAS_EXECUTABLE_BACKEND",
    "PyExecutableBackendInfo",
)
load(
    ":py_executable_common.bzl",
    "AUTODETECTING_SENTINEL",
    "BACKEND_DATA_KIND",
    "build_launch_info_lines",
    "build_unix_wrapper_script",
    "build_windows_bootstrap_script",
    "encode_target_suffix",
    "is_pycross_wheel_symlink",
    "register_venv_plan_actions",
)

def _resolve_vp_from_exec_ctx(exec_ctx):
    """Builds the shared `vp` path struct directly from `rules_python`'s `exec_ctx`."""
    venv = exec_ctx.venv
    runtime = exec_ctx.runtime
    if exec_ctx.is_windows:
        site_packages_rel = "Lib/site-packages"
        bin_dir = "Scripts"
        include_dir = "Include"
    else:
        site_packages_rel = venv.venv_site_packages
        bin_dir = venv.bin_dir
        include_dir = venv.include_dir

    stage2_rf = exec_ctx.runfiles_root_path(exec_ctx.stage2_bootstrap.short_path)
    venv_root_rf = venv.venv_root

    interpreter_is_runfile = False
    if runtime and runtime.interpreter:
        python_binary_actual = exec_ctx.runfiles_root_path(runtime.interpreter.short_path)
        interpreter_is_runfile = True
    elif (
        runtime and
        runtime.interpreter_path and
        runtime.interpreter_path != AUTODETECTING_SENTINEL
    ):
        python_binary_actual = runtime.interpreter_path
    else:
        python_binary_actual = exec_ctx.interpreter_path or "python3"
        interpreter_is_runfile = (
            not python_binary_actual.startswith("/") and
            "/" in python_binary_actual and
            not (len(python_binary_actual) >= 2 and python_binary_actual[1] == ":")
        )

    if venv.interpreter != None:
        python_binary_rf = exec_ctx.runfiles_root_path(venv.interpreter.short_path)
    else:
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

def _prepare_inputs(ctx, backend, exec_ctx):
    _ = ctx, backend
    if (
        exec_ctx.build_zip_enabled or
        exec_ctx.runtime == None or
        not hasattr(exec_ctx.runtime, "stage2_bootstrap_template")
    ):
        return None

    manifest_entries = [
        entry.data
        for entry in exec_ctx.backend_data.to_list()
        if entry.kind == BACKEND_DATA_KIND
    ]
    if not manifest_entries:
        return None

    wheel_roots = {e.root: True for e in manifest_entries}
    wheel_site_packages = {paths.join(e.root, "site-packages"): True for e in manifest_entries}

    kept_imports = [
        imp
        for imp in exec_ctx.imports.to_list()
        if imp not in wheel_site_packages
    ]
    kept_symlinks = [
        sym
        for sym in exec_ctx.venv_symlinks.to_list()
        if not is_pycross_wheel_symlink(sym, wheel_roots)
    ]

    return struct(
        imports = depset(kept_imports),
        venv_symlinks = depset(kept_symlinks),
        state = struct(
            manifest_entries = manifest_entries,
        ),
    )

def _prepare_venv(ctx, backend, exec_ctx):
    state = exec_ctx.state
    if state == None or exec_ctx.venv == None or exec_ctx.stage2_bootstrap == None:
        return None

    exec_runtime = (
        exec_ctx.exec_tools.exec_runtime if exec_ctx.exec_tools != None else None
    )
    has_exec_interp_path = bool(
        exec_runtime != None and
        exec_runtime.interpreter_path and
        exec_runtime.interpreter_path != AUTODETECTING_SENTINEL,
    )
    if exec_runtime == None or (exec_runtime.interpreter == None and not has_exec_interp_path):
        fail(
            "rules_pycross executable backend requires a rules_python exec_tools " +
            "toolchain with exec_runtime to run venv_plan_maker.py",
        )

    if exec_runtime.interpreter != None:
        planner_executable = exec_runtime.interpreter
        planner_tools = depset([exec_runtime.interpreter], transitive = [exec_runtime.files])
    else:
        planner_executable = exec_runtime.interpreter_path
        planner_tools = depset()

    vp = _resolve_vp_from_exec_ctx(exec_ctx)
    suffix = encode_target_suffix(ctx.label.name)
    venv_plan = ctx.actions.declare_file("_pycross_plan_{}.venv_plan.txt".format(suffix))
    venv_symlinks_tar = ctx.actions.declare_file("_pycross_plan_{}.venv_symlinks.tar".format(suffix))

    register_venv_plan_actions(
        ctx,
        manifest_entries = state.manifest_entries,
        vp = vp,
        split_mode = backend.data.split_mode,
        venv_plan = venv_plan,
        venv_symlinks_tar = venv_symlinks_tar,
        planner_executable = planner_executable,
        planner_script = backend.data.planner_script,
        planner_tools = planner_tools,
        action_toolchain = exec_ctx.exec_tools_toolchain_type,
    )

    return struct(
        extra_runfiles = ctx.runfiles([venv_plan]),
        output_groups = {
            "python_venv_plan": depset([venv_plan]),
            "python_venv_symlinks_tar": depset([venv_symlinks_tar]),
        },
        state = struct(
            manifest_entries = state.manifest_entries,
            vp = vp,
            venv_plan = venv_plan,
        ),
    )

def _create_executable(ctx, backend, exec_ctx):
    state = exec_ctx.state
    if state == None or exec_ctx.venv == None or exec_ctx.stage2_bootstrap == None:
        return None

    vp = state.vp
    venv_plan = state.venv_plan
    venv_plan_rf = exec_ctx.runfiles_root_path(venv_plan.short_path)
    recreate_venv_at_runtime = (
        exec_ctx.is_windows or
        exec_ctx.venv.recreate_venv_at_runtime or
        exec_ctx.venv.interpreter == None
    )

    runtime_venv_symlinks = (
        exec_ctx.venv.lib_symlinks.to_list() if exec_ctx.venv.lib_symlinks != None else ()
    )
    launch_lines = build_launch_info_lines(
        ctx,
        vp = vp,
        venv_plan_rf = venv_plan_rf,
        recreate_venv_at_runtime = recreate_venv_at_runtime,
        interpreter_args = exec_ctx.interpreter_args,
        runtime_venv_symlinks = runtime_venv_symlinks,
    )
    launch_info_file = ctx.actions.declare_file(
        exec_ctx.executable.basename + ".launch_info",
        sibling = exec_ctx.executable,
    )
    ctx.actions.write(launch_info_file, "\n".join(launch_lines) + "\n")

    launcher_py = backend.data.launcher_script
    launcher_py_rf = exec_ctx.runfiles_root_path(launcher_py.short_path)
    launch_info_rf = exec_ctx.runfiles_root_path(launch_info_file.short_path)
    extra_runfiles = ctx.runfiles([launch_info_file, launcher_py])

    if exec_ctx.is_windows:
        bootstrap_output = ctx.actions.declare_file(
            exec_ctx.base_executable_name,
            sibling = exec_ctx.executable,
        )
        ctx.actions.write(
            output = bootstrap_output,
            content = build_windows_bootstrap_script(
                launcher_py_rf = launcher_py_rf,
                launch_info_rf = launch_info_rf,
                launch_info_basename = launch_info_file.basename,
            ),
            is_executable = True,
        )
        return struct(
            handled = True,
            bootstrap_output = bootstrap_output,
            extra_runfiles = extra_runfiles,
            extra_default_outputs = [launch_info_file],
        )

    sh_content = build_unix_wrapper_script(
        vp = vp,
        venv_plan_rf = venv_plan_rf,
        recreate_venv_at_runtime = recreate_venv_at_runtime,
        launcher_py_rf = launcher_py_rf,
        launch_info_rf = launch_info_rf,
        interpreter_args = exec_ctx.interpreter_args,
    )
    ctx.actions.write(
        output = exec_ctx.executable,
        content = sh_content,
        is_executable = True,
    )
    return struct(
        handled = True,
        extra_runfiles = extra_runfiles,
        extra_default_outputs = [launch_info_file],
    )

def _pycross_executable_backend_toolchain_impl(ctx):
    if not HAS_EXECUTABLE_BACKEND:
        fail(
            "pycross_executable_backend_toolchain requires a rules_python version " +
            "with executable_backend support (@rules_python//python:py_executable_backend_info.bzl)",
        )
    split_mode = (
        ctx.attr.split_mode if ctx.attr.split_mode != "auto" else ctx.attr._venv_split_mode[BuildSettingInfo].value
    )
    return [
        platform_common.ToolchainInfo(
            executable_backend = PyExecutableBackendInfo(
                prepare_inputs = _prepare_inputs,
                prepare_venv = _prepare_venv,
                create_executable = _create_executable,
                data = struct(
                    launcher_script = ctx.files._launcher[0],
                    planner_script = ctx.files._planner_script[0],
                    split_mode = split_mode,
                ),
            ),
        ),
    ]

pycross_executable_backend_toolchain = rule(
    doc = """\
Provides a `rules_python` `PyExecutableBackendInfo` toolchain backed by
`rules_pycross`'s build-time venv planner and pure-Python stage-1 launcher.

Register a `toolchain()` wrapping this rule for
`@rules_python//python:executable_backend_toolchain_type` (or register the
built-in `@rules_pycross//pycross/toolchains:executable_backend`) so stock
`py_binary` and `py_test` targets automatically assemble `rules_pycross` wheel
dependencies via `PycrossMakeVenvPlan` and `venv_launcher.py`.
""",
    implementation = _pycross_executable_backend_toolchain_impl,
    attrs = {
        "split_mode": attr.string(
            default = "auto",
            values = ["auto", "coarse", "all_so"],
            doc = "Override `--@rules_pycross//pycross/settings:venv_split_mode` for this toolchain.",
        ),
        "_launcher": attr.label(
            default = Label("//pycross/private/tools:venv_launcher"),
            allow_files = True,
            cfg = "target",
        ),
        "_planner_script": attr.label(
            default = Label("//pycross/private/tools:venv_plan_maker_script"),
            allow_files = True,
        ),
        "_venv_split_mode": attr.label(
            default = Label("//pycross/settings:venv_split_mode"),
        ),
    },
)

def pycross_default_executable_backend_toolchain(name = "executable_backend"):
    """Declares the default `executable_backend` toolchain when supported by `rules_python`.

    Args:
        name: Name of the `toolchain` target to declare.
    """
    if not HAS_EXECUTABLE_BACKEND:
        return
    impl_name = name + "_impl"
    pycross_executable_backend_toolchain(
        name = impl_name,
        visibility = ["//visibility:public"],
    )
    native.toolchain(
        name = name,
        toolchain = ":" + impl_name,
        toolchain_type = EXECUTABLE_BACKEND_TOOLCHAIN_TYPE,
        visibility = ["//visibility:public"],
    )
