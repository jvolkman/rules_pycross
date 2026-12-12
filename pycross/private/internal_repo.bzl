"""Internal repo"""

load(":lock_attrs.bzl", "CONFIGURE_TOOLCHAINS_ATTRS")

INTERNAL_REPO_NAME = "rules_pycross_internal"

_python_bzl = """\
load("@rules_pycross_internal_config//:provider_adapters.bzl", "EXTRA_INTERNAL_TOOL_CONFIG_SETTINGS")
load("@rules_python//python:defs.bzl", _py_library = "py_library")
load("{python_defs}", _py_binary = "py_binary", _py_test = "py_test")

_GLIBC = {{"@rules_python//python/config_settings:py_linux_libc": "glibc"}}

def _reset_settings_impl(settings, attr):
    _ = (settings, attr)
    return dict(EXTRA_INTERNAL_TOOL_CONFIG_SETTINGS)

_reset_settings_transition = transition(
    implementation = _reset_settings_impl,
    inputs = [],
    outputs = sorted(EXTRA_INTERNAL_TOOL_CONFIG_SETTINGS.keys()),
) if EXTRA_INTERNAL_TOOL_CONFIG_SETTINGS else None

def _internal_tool_wrapper_impl(ctx):
    actual = ctx.attr.actual
    src_exe = actual[DefaultInfo].files_to_run.executable
    out = ctx.actions.declare_file(ctx.attr.name + (".exe" if src_exe.extension == "exe" else ""))
    ctx.actions.symlink(
        output = out,
        target_file = src_exe,
        is_executable = True,
    )
    runfiles = ctx.runfiles().merge(actual[DefaultInfo].default_runfiles)
    return [
        DefaultInfo(
            executable = out,
            files = depset([out], transitive = [actual[DefaultInfo].files]),
            runfiles = runfiles,
        ),
    ]

_internal_tool_wrapper = rule(
    implementation = _internal_tool_wrapper_impl,
    attrs = {{
        "actual": attr.label(
            executable = True,
            cfg = "target",
            mandatory = True,
        ),
    }},
    cfg = _reset_settings_transition,
    executable = True,
) if EXTRA_INTERNAL_TOOL_CONFIG_SETTINGS else None

def py_binary(name, config_settings = None, legacy_create_init = 0, **kwargs):
    # Internal tools run on the (glibc) exec host, even for musl targets,
    # and disable implicit __init__.py generation (rules_python 2.2+ warns
    # when legacy_create_init is left at -1).
    settings = dict(_GLIBC)
    settings.update(config_settings or {{}})
    if _internal_tool_wrapper:
        raw_name = name + "_pycross_raw"
        visibility = kwargs.pop("visibility", None)
        if "main" not in kwargs:
            kwargs["main"] = name + ".py"
        _py_binary(
            name = raw_name,
            config_settings = settings,
            legacy_create_init = legacy_create_init,
            visibility = ["//visibility:private"],
            **kwargs
        )
        _internal_tool_wrapper(
            name = name,
            actual = ":" + raw_name,
            visibility = visibility,
        )
        return
    _py_binary(
        name = name,
        config_settings = settings,
        legacy_create_init = legacy_create_init,
        **kwargs
    )

py_library = _py_library
py_test = _py_test
"""

def exec_internal_tool(rctx, tool, args, *, quiet = False, include_patch_module = False):
    """
    Execute a script under //pycross/private/tools.

    Args:
      rctx: repository context
      tool: the script to execute
      args: a list of args to pass to the script
      quiet: The quiet value to pass to rctx.execute.
      include_patch_module: Whether to add //pycross/private/patching to sys.path
        and watch pycross_patch.py as a repo input.

    Returns:
      exec_result
    """

    # interpreter_path.txt holds host-specific paths, so recording it as an
    # input would make every caller's repo contents cache entry specific to
    # one machine and output base. Record the machine-independent
    # interpreter_identity.txt instead, so that callers still re-run when
    # the interpreter changes. rctx.path(Label) records the file it resolves,
    # so reach interpreter_path.txt as a sibling instead.
    interpreter_identity_file = rctx.path(Label("@{}//:interpreter_identity.txt".format(INTERNAL_REPO_NAME)))
    rctx.read(interpreter_identity_file)
    interpreter_path_file = interpreter_identity_file.dirname.get_child("interpreter_path.txt")
    python_exe = rctx.read(interpreter_path_file, watch = "no").strip()

    # rctx.path() doesn't record its file as an input, so changes to the tool (or to the patch
    # module when needed) wouldn't re-run the calling repo rule, and the repo contents cache
    # would keep serving stale results. Watch them explicitly.
    if hasattr(rctx, "watch"):
        rctx.watch(tool)

    tool_path = str(rctx.path(tool))
    if include_patch_module:
        patch_module = Label("//pycross/private/patching:pycross_patch.py")
        patch_module_dir = rctx.path(patch_module).dirname
        if hasattr(rctx, "watch"):
            rctx.watch(patch_module)
        cmd = [
            python_exe,
            "-I",
            "-c",
            "import runpy, sys; sys.path.insert(0, sys.argv.pop(1)); sys.argv.pop(0); runpy.run_path(sys.argv[0], run_name='__main__')",
            str(patch_module_dir),
            tool_path,
        ] + args
    else:
        cmd = [python_exe, "-I", tool_path] + args

    result = rctx.execute(cmd, quiet = quiet)

    if result.return_code != 0:
        fail("Failed to execute internal tool: {}\n{}".format(tool, result.stderr))

    return result

def _resolve_python_interpreter(rctx):
    """Resolve the configured python_interpreter_target path."""
    python_interpreter = rctx.path(rctx.attr.python_interpreter_target)
    if hasattr(rctx, "watch"):
        rctx.watch(python_interpreter)

    # Keep the logical external-repository path. Resolving it can embed a
    # transient repository contents-cache UUID in generated files.
    return python_interpreter

def _interpreter_identity(rctx, python_executable):
    """Describes the interpreter without referring to a host-specific path."""
    location = str(rctx.attr.python_interpreter_target)

    # The label does not change across patch releases, so include the version.
    result = rctx.execute([
        python_executable,
        "-I",
        "-c",
        "import sys; print(sys.implementation.name, *sys.version_info)",
    ])
    if result.return_code != 0:
        fail("Failed to query python interpreter {}: {}".format(python_executable, result.stderr))

    return "{}\n{}\n".format(location, result.stdout.strip())

def _defaults_bzl(rctx):
    lines = []
    for key in CONFIGURE_TOOLCHAINS_ATTRS:
        val = getattr(rctx.attr, key)

        lines.append("{} = {}".format(key, repr(val)))

    return "\n".join(lines) + "\n"

def _pycross_internal_repo_impl(rctx):
    python_executable = _resolve_python_interpreter(rctx)
    rctx.file("interpreter_path.txt", str(python_executable))
    rctx.file("interpreter_identity.txt", _interpreter_identity(rctx, python_executable))

    # python.bzl
    if rctx.attr.python_defs_file:
        python_defs = rctx.attr.python_defs_file
    else:
        python_defs = Label("@rules_python//python:defs.bzl")
    rctx.file("python.bzl", _python_bzl.format(python_defs = python_defs))

    # Root BUILD.bazel
    rctx.file("BUILD.bazel", """\
package(default_visibility = ["//visibility:public"])

exports_files([
    "python.bzl",
    "interpreter_identity.txt",
    "interpreter_path.txt",
])
""")

pycross_internal_repo = repository_rule(
    implementation = _pycross_internal_repo_impl,
    attrs = {
        "python_interpreter_target": attr.label(
            allow_single_file = True,
        ),
        "python_defs_file": attr.label(
            allow_single_file = True,
        ),
    },
)

def _provider_adapters_bzl(provider_adapters):
    if not provider_adapters:
        return """\
\"\"\"Generated provider adapter registry (none registered).\"\"\"

PROVIDER_ADAPTERS = {}
EXTRA_WHEEL_ATTRS = {}
EXTRA_PROXY_ATTRS = {}
EXTRA_EXEC_TRANSITION_CROSS_RESET = {}
EXTRA_INTERNAL_TOOL_CONFIG_SETTINGS = {}
EXTRA_LIBC_FLAGS = []
EXTRA_PRECOMPILE_FLAGS = []
EXTRA_PY_INFO_PROVIDERS = []
"""
    lines = ['"""Generated provider adapter registry."""', ""]
    entries = []
    for name in sorted(provider_adapters.keys()):
        alias = "_adapter_" + name.replace("-", "_")
        lines.append('load("{}", {} = "ADAPTER")'.format(provider_adapters[name], alias))
        entries.append("{}: {}".format(json.encode(name), alias))
    lines.extend([
        "",
        "PROVIDER_ADAPTERS = {{{}}}".format(", ".join(entries)),
        "",
        "def _merge_dict(field):",
        "    out = {}",
        "    for a in PROVIDER_ADAPTERS.values():",
        "        out.update(getattr(a, field, {}))",
        "    return out",
        "",
        "def _merge_list(field):",
        "    out = []",
        "    for a in PROVIDER_ADAPTERS.values():",
        "        out.extend(getattr(a, field, []))",
        "    return out",
        "",
        'EXTRA_WHEEL_ATTRS = _merge_dict("extra_wheel_attrs")',
        'EXTRA_PROXY_ATTRS = _merge_dict("extra_proxy_attrs")',
        'EXTRA_EXEC_TRANSITION_CROSS_RESET = _merge_dict("exec_transition_cross_reset")',
        'EXTRA_INTERNAL_TOOL_CONFIG_SETTINGS = _merge_dict("internal_tool_config_settings")',
        'EXTRA_LIBC_FLAGS = _merge_list("extra_libc_flags")',
        'EXTRA_PRECOMPILE_FLAGS = _merge_list("extra_precompile_flags")',
        'EXTRA_PY_INFO_PROVIDERS = _merge_list("extra_py_info_providers")',
        "",
    ])
    return "\n".join(lines)

def _wheel_hooks_bzl(wheel_metadata_hooks):
    if not wheel_metadata_hooks:
        return """\
\"\"\"Generated repo-time wheel metadata hook registry (none registered).\"\"\"

WHEEL_METADATA_HOOKS = {}
"""
    lines = ['"""Generated repo-time wheel metadata hook registry."""', ""]
    entries = []
    for name in sorted(wheel_metadata_hooks.keys()):
        alias = "_hook_" + name.replace("-", "_")
        lines.append('load("{}", {} = "derive_wheel_metadata")'.format(wheel_metadata_hooks[name], alias))
        entries.append("{}: {}".format(json.encode(name), alias))
    lines.extend([
        "",
        "WHEEL_METADATA_HOOKS = {{{}}}".format(", ".join(entries)),
        "",
    ])
    return "\n".join(lines)

def _pycross_internal_config_repo_impl(rctx):
    rctx.file("BUILD.bazel", """\
load("@bazel_skylib//:bzl_library.bzl", "bzl_library")

exports_files(["defaults.bzl", "provider_adapters.bzl", "wheel_hooks.bzl"])

bzl_library(
    name = "defaults",
    srcs = ["defaults.bzl"],
    visibility = ["//visibility:public"],
)

bzl_library(
    name = "provider_adapters",
    srcs = ["provider_adapters.bzl"],
    visibility = ["//visibility:public"],
)

bzl_library(
    name = "wheel_hooks",
    srcs = ["wheel_hooks.bzl"],
    visibility = ["//visibility:public"],
)
""")
    rctx.file("defaults.bzl", _defaults_bzl(rctx))
    rctx.file("provider_adapters.bzl", _provider_adapters_bzl(rctx.attr.provider_adapters))
    rctx.file("wheel_hooks.bzl", _wheel_hooks_bzl(rctx.attr.wheel_metadata_hooks))
    if hasattr(rctx, "repo_metadata"):
        return rctx.repo_metadata(reproducible = True)
    return None

pycross_internal_config_repo = repository_rule(
    implementation = _pycross_internal_config_repo_impl,
    attrs = dict(
        CONFIGURE_TOOLCHAINS_ATTRS,
        provider_adapters = attr.string_dict(default = {}),
        wheel_metadata_hooks = attr.string_dict(default = {}),
    ),
)

def create_internal_repo(toolchains_attrs, provider_adapters = {}, wheel_metadata_hooks = {}, **kwargs):
    pycross_internal_repo(
        name = INTERNAL_REPO_NAME,
        **kwargs
    )
    pycross_internal_config_repo(
        name = "rules_pycross_internal_config",
        provider_adapters = provider_adapters,
        wheel_metadata_hooks = wheel_metadata_hooks,
        **toolchains_attrs
    )
