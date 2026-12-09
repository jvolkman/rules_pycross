"""Internal repo"""

load("@rules_python//python:features.bzl", "features")
load(":lock_attrs.bzl", "CONFIGURE_TOOLCHAINS_ATTRS")

INTERNAL_REPO_NAME = "rules_pycross_internal"

_python_bzl = """\
load("@rules_python//python:defs.bzl", _py_library = "py_library")
load("{python_defs}", _py_binary = "py_binary", _py_test = "py_test")

_GLIBC = {{"@rules_python//python/config_settings:py_linux_libc": "glibc"}}

def py_binary(name, config_settings = None, legacy_create_init = 0, **kwargs):
    # Internal tools run on the (glibc) exec host, even for musl targets,
    # and disable implicit __init__.py generation (rules_python 2.2+ warns
    # when legacy_create_init is left at -1).
    settings = dict(_GLIBC)
    settings.update(config_settings or {{}})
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

def _executable_backend_compat_bzl(has_executable_backend):
    if has_executable_backend:
        return """\
load(
    "@rules_python//python:py_executable_backend_info.bzl",
    _PyExecutableBackendInfo = "PyExecutableBackendInfo",
    _PyExecutableBackendResult = "PyExecutableBackendResult",
)

HAS_EXECUTABLE_BACKEND = True
PyExecutableBackendInfo = _PyExecutableBackendInfo
PyExecutableBackendResult = _PyExecutableBackendResult
EXECUTABLE_BACKEND_TOOLCHAIN_TYPE = Label("@rules_python//python:executable_backend_toolchain_type")
"""
    return """\
HAS_EXECUTABLE_BACKEND = False
PyExecutableBackendInfo = None
PyExecutableBackendResult = None
EXECUTABLE_BACKEND_TOOLCHAIN_TYPE = None
"""

def _pycross_internal_config_repo_impl(rctx):
    backend_symbols = getattr(features, "loadable_symbols", {}).get(
        "//python:py_executable_backend_info.bzl",
        (),
    )
    has_executable_backend = bool(
        getattr(features, "executable_backend", False) and
        "PyExecutableBackendResult" in backend_symbols,
    )
    compat_deps = '["@rules_python//python:py_executable_backend_info"]' if has_executable_backend else "[]"
    rctx.file("BUILD.bazel", """\
load("@bazel_skylib//:bzl_library.bzl", "bzl_library")

exports_files([
    "defaults.bzl",
    "executable_backend_compat.bzl",
])

bzl_library(
    name = "defaults",
    srcs = ["defaults.bzl"],
    visibility = ["//visibility:public"],
)

bzl_library(
    name = "executable_backend_compat",
    srcs = ["executable_backend_compat.bzl"],
    visibility = ["//visibility:public"],
    deps = {compat_deps},
)
""".format(compat_deps = compat_deps))
    rctx.file("defaults.bzl", _defaults_bzl(rctx))
    rctx.file("executable_backend_compat.bzl", _executable_backend_compat_bzl(has_executable_backend))
    if hasattr(rctx, "repo_metadata"):
        return rctx.repo_metadata(reproducible = True)
    return None

pycross_internal_config_repo = repository_rule(
    implementation = _pycross_internal_config_repo_impl,
    attrs = CONFIGURE_TOOLCHAINS_ATTRS,
)

def create_internal_repo(toolchains_attrs, **kwargs):
    pycross_internal_repo(
        name = INTERNAL_REPO_NAME,
        **kwargs
    )
    pycross_internal_config_repo(
        name = "rules_pycross_internal_config",
        **toolchains_attrs
    )
