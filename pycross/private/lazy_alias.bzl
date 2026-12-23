"""Lazy wheel alias that keeps remote wheel repos invisible to `bazel query`.

`bazel query` does not evaluate `select()`, so referencing remote
`pycross_wheel_file` targets directly as label branches forces `query` to load
and download every platform wheel in a lockfile. `pycross_lazy_wheel_alias`
stores remote wheel targets as canonical label strings (a plain string for a
single universal wheel, or a string-valued `select()` for multiple candidates) and uses an outgoing transition onto
`//pycross/private:lazy_wheel` to materialize only the selected wheel at
analysis time.

The generated `pycross_lazy_wheel_library` and `pycross_lazy_wheel_metadata`
rules immediately reset the flag back to its inert default so install targets
keep the caller's configuration and output paths.
"""

load("@rules_python//python:py_info.bzl", "PyInfo")
load(
    ":providers.bzl",
    "PycrossExtractedWheelInfo",
    "PycrossPackageInfo",
    "PycrossUnsupportedWheelInfo",
)
load(":wheel_library.bzl", "make_wheel_library_rule", "make_wheel_metadata_rule")

_FLAG = "//pycross/private:lazy_wheel"
_UNSET = Label("//pycross/private:lazy_wheel_unset")

def _set_impl(_settings, attr):
    return {_FLAG: Label(attr.wheel) if attr.wheel else _UNSET}

_set = transition(
    implementation = _set_impl,
    inputs = [],
    outputs = [_FLAG],
)

def _reset_impl(_settings, _attr):
    return {_FLAG: _UNSET}

_reset = transition(
    implementation = _reset_impl,
    inputs = [],
    outputs = [_FLAG],
)

# Used in pycross_wheel_file repos so targets return to the caller's
# configuration once resolved through `//pycross/private:lazy_wheel`.
pycross_lazy_wheel_library = make_wheel_library_rule(cfg = _reset)
pycross_lazy_wheel_metadata = make_wheel_metadata_rule(cfg = _reset)

_FORWARDED = (
    PyInfo,
    PycrossExtractedWheelInfo,
    PycrossPackageInfo,
    PycrossUnsupportedWheelInfo,
    OutputGroupInfo,
)

def _lazy_wheel_alias_impl(ctx):
    target = ctx.attr._wheel[0] if ctx.attr.wheel else ctx.attr.fallback
    if target == None:
        fail("pycross_lazy_wheel_alias '{}' requires either a non-empty 'wheel' or 'fallback'.".format(ctx.label))
    providers = [
        DefaultInfo(
            files = target[DefaultInfo].files,
            runfiles = target[DefaultInfo].default_runfiles,
        ),
    ]
    for provider in _FORWARDED:
        if provider in target:
            providers.append(target[provider])
    return providers

_lazy_wheel_alias = rule(
    implementation = _lazy_wheel_alias_impl,
    doc = "Forwards providers from a lazily selected wheel repo target or an eager fallback target.",
    attrs = {
        "wheel": attr.string(
            doc = "Canonical label string of the remote wheel target to resolve via transition, or empty to use `fallback`.",
        ),
        "fallback": attr.label(
            allow_files = True,
            doc = "Query-visible target used when `wheel` is empty (local wheel, sdist fallback, or `no_match_error`).",
        ),
        "patches": attr.label_list(
            allow_files = True,
            doc = "Patch files applied inside the hidden remote wheel repos, retained here so `bazel query` still tracks them.",
        ),
        "_wheel": attr.label(
            default = Label(_FLAG),
            allow_files = True,
            cfg = _set,
        ),
        "_allowlist_function_transition": attr.label(
            default = Label("@bazel_tools//tools/allowlists/function_transition_allowlist"),
        ),
    },
)

def pycross_lazy_wheel_alias(name, wheels, eager = None, fallback = None, patches = None, tags = None):
    """Selects among remote wheel targets without exposing their repos to `bazel query`.

    Args:
        name: Target name.
        wheels: Non-empty dict mapping `select()` condition labels (or
            `"//conditions:default"`) to remote wheel target labels.
        eager: Optional dict mapping condition labels to query-visible targets
            (such as `local_wheels` repos) that remain direct label deps.
        fallback: Optional query-visible default target used when no condition
            in `wheels` or `eager` matches (e.g. an sdist target or `no_match_error`).
        patches: Optional list or `select()` of patch file labels used by the
            hidden remote wheel repos so `bazel query` continues to observe
            patch edits while `bazel build` only analyzes the selected branch.
        tags: Optional list of Bazel tags forwarded to the underlying rule.
    """
    if not wheels:
        fail("pycross_lazy_wheel_alias '{}' requires a non-empty 'wheels' dict.".format(name))
    eager_map = eager or {}
    for cond in eager_map:
        if cond in wheels:
            fail("pycross_lazy_wheel_alias '{}' has condition {} in both 'wheels' and 'eager'.".format(name, repr(cond)))
    if fallback != None and ("//conditions:default" in wheels or "//conditions:default" in eager_map):
        fail("pycross_lazy_wheel_alias '{}' cannot set 'fallback' alongside '//conditions:default'.".format(name))

    if len(wheels) == 1 and "//conditions:default" in wheels and not eager_map and fallback == None:
        wheel_expr = str(native.package_relative_label(wheels["//conditions:default"]))
        fallback_expr = None
    else:
        strings = {cond: str(native.package_relative_label(target)) for cond, target in wheels.items()}
        direct = {cond: None for cond in wheels}
        for cond, target in eager_map.items():
            strings[cond] = ""
            direct[cond] = target
        if fallback != None:
            strings["//conditions:default"] = ""
            direct["//conditions:default"] = fallback
        wheel_expr = select(strings)
        fallback_expr = select(direct) if (eager_map or fallback != None) else None

    kwargs = {}
    if patches != None:
        kwargs["patches"] = patches
    if tags != None:
        kwargs["tags"] = tags
    _lazy_wheel_alias(
        name = name,
        wheel = wheel_expr,
        fallback = fallback_expr,
        **kwargs
    )
