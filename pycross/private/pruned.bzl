"""Analysis-time sentinel rule for wheels and sdists excluded by `pycross.environment()`."""

load("@rules_python//python:py_info.bzl", "PyInfo")
load(":providers.bzl", "PycrossExtractedWheelInfo", "PycrossPackageInfo")
load(":target_platform.bzl", "PycrossTargetPlatformInfo")

def _pycross_pruned_artifact_impl(ctx):
    info = ctx.attr._target_platform[PycrossTargetPlatformInfo]
    active = "{}{} (abis={}, platforms={})".format(
        info.implementation,
        info.version,
        ",".join(info.abis) or "none",
        ",".join(info.platforms) or "none",
    )
    if ctx.attr.is_root:
        remedy = (
            "Add a matching pycross.environment() in MODULE.bazel, include it in workspace " +
            "'{}' (`environments = [...]`), or pass `environments = []` to opt out."
        ).format(ctx.attr.workspace)
    else:
        remedy = (
            "Workspace '{}' belongs to a dependency module and inherits all root-module " +
            "pycross.environment() definitions. Add a matching pycross.environment() in the " +
            "root MODULE.bazel (and narrow other root workspaces by name if they should not " +
            "keep it)."
        ).format(ctx.attr.workspace)

    if ctx.attr.artifact == "sdist":
        if ctx.attr.is_root:
            remedy += " Or set `build_mode = \"always\"` on the package to build it from source."
        fail((
            "Package '{}' in workspace '{}': source distribution build was excluded by " +
            "pycross.environment() because every declared environment for this workspace has a " +
            "matching wheel (active target: {}; workspace environments: {}). {}"
        ).format(ctx.attr.package, ctx.attr.workspace, active, ctx.attr.declared, remedy))

    fail((
        "Package '{}' in workspace '{}': the best-matching wheel was excluded by " +
        "pycross.environment() (active target: {}; workspace environments: {}). {}"
    ).format(ctx.attr.package, ctx.attr.workspace, active, ctx.attr.declared, remedy))

pycross_pruned_artifact = rule(
    implementation = _pycross_pruned_artifact_impl,
    doc = (
        "Sentinel target emitted inside a package spoke repository in place of a wheel or sdist " +
        "build repository excluded by `pycross.environment()`. Succeeds during `bazel query` and " +
        "`bazel fetch --all`, and fails at analysis time if a build selects it."
    ),
    attrs = {
        "artifact": attr.string(
            mandatory = True,
            values = ["wheel", "sdist"],
            doc = "Whether this sentinel stands in for an excluded wheel or an excluded sdist build.",
        ),
        "package": attr.string(
            mandatory = True,
            doc = "Package key (for example, `'greenlet@3.5.3'`) named in the failure message.",
        ),
        "workspace": attr.string(
            mandatory = True,
            doc = "Workspace name that excluded the artifact.",
        ),
        "declared": attr.string(
            mandatory = True,
            doc = "Formatted list of environments active for this workspace.",
        ),
        "is_root": attr.bool(
            default = True,
            doc = "Whether the workspace was declared in the root module.",
        ),
        "_target_platform": attr.label(
            default = Label("//pycross/private:default_target_platform"),
            providers = [PycrossTargetPlatformInfo],
        ),
    },
    provides = [PyInfo, PycrossPackageInfo, PycrossExtractedWheelInfo],
)
