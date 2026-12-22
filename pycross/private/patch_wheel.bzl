"""Action-time wheel patching rule for sdist-built and custom `build_target` wheels."""

load(":providers.bzl", "PycrossPackageInfo", "PycrossUnsupportedWheelInfo")

def _pycross_patch_wheel_impl(ctx):
    if PycrossUnsupportedWheelInfo in ctx.attr.wheel:
        providers = [
            ctx.attr.wheel[DefaultInfo],
            ctx.attr.wheel[PycrossUnsupportedWheelInfo],
        ]
        if PycrossPackageInfo in ctx.attr.wheel:
            providers.append(ctx.attr.wheel[PycrossPackageInfo])
        return providers

    patch_indices = ctx.attr.patch_indices
    if patch_indices:
        if len(ctx.attr.match_patterns) != len(patch_indices):
            fail("pycross_patch_wheel requires `match_patterns` and `patch_indices` to have equal length.")
    else:
        if len(ctx.attr.match_patterns) != len(ctx.attr.patches):
            fail("pycross_patch_wheel requires `match_patterns` and `patches` to have equal length.")
        patch_indices = range(len(ctx.attr.patches))

    if not ctx.files.wheel:
        fail("Expected at least one wheel file or directory in 'wheel' attribute of {}".format(ctx.label))
    wheel_input = ctx.files.wheel[0]

    out = ctx.actions.declare_directory(ctx.attr.whldir_name)
    args = ctx.actions.args().set_param_file_format("multiline").use_param_file("--params-file=%s")
    if wheel_input.is_directory:
        args.add_all([wheel_input], before_each = "--wheel-dir", expand_directories = False)
    else:
        args.add("--wheel", wheel_input)
    args.add_all([out], before_each = "--output-dir", expand_directories = False)

    patch_files = []
    num_patches = len(ctx.attr.patches)
    for pat, idx in zip(ctx.attr.match_patterns, patch_indices):
        if idx < 0 or idx >= num_patches:
            fail("pycross_patch_wheel `patch_indices` entry {} out of range [0, {})".format(idx, num_patches))
        patch_target = ctx.attr.patches[idx]
        for pf in patch_target[DefaultInfo].files.to_list():
            args.add("--match-patch", pat)
            args.add(pf)
            patch_files.append(pf)

    ctx.actions.run(
        inputs = depset([wheel_input] + patch_files),
        outputs = [out],
        executable = ctx.executable._tool,
        mnemonic = "PycrossPatchWheel",
        execution_requirements = {"supports-path-mapping": "1"},
        arguments = [args],
        progress_message = "Patching wheel %s" % ctx.attr.whldir_name,
    )

    providers = [DefaultInfo(files = depset([out]))]

    wheel_pkg_info = ctx.attr.wheel[PycrossPackageInfo] if PycrossPackageInfo in ctx.attr.wheel else None
    has_override = bool(ctx.attr.site_paths or ctx.attr.bin_paths or ctx.attr.data_paths or ctx.attr.include_paths)
    if wheel_pkg_info or has_override:
        site_paths = ctx.attr.site_paths or (wheel_pkg_info.site_paths if wheel_pkg_info else [])
        site_paths_exact = bool(ctx.attr.site_paths) or (getattr(wheel_pkg_info, "site_paths_exact", True) if wheel_pkg_info else False)
        providers.append(PycrossPackageInfo(
            package_name = wheel_pkg_info.package_name if wheel_pkg_info else "",
            package_version = wheel_pkg_info.package_version if wheel_pkg_info else "",
            site_paths = site_paths,
            site_paths_exact = site_paths_exact,
            installed_site_paths = None,
            bin_paths = ctx.attr.bin_paths or (wheel_pkg_info.bin_paths if wheel_pkg_info else []),
            data_paths = ctx.attr.data_paths or (wheel_pkg_info.data_paths if wheel_pkg_info else []),
            include_paths = ctx.attr.include_paths or (wheel_pkg_info.include_paths if wheel_pkg_info else []),
        ))

    return providers

pycross_patch_wheel = rule(
    implementation = _pycross_patch_wheel_impl,
    doc = "Applies fnmatch-scoped unified diff patches to a wheel file or wheel directory without invalidating upstream sdist compilation.",
    attrs = {
        "wheel": attr.label(
            doc = "The upstream .whl file or TreeArtifact wheel directory target.",
            allow_files = True,
            mandatory = True,
        ),
        "whldir_name": attr.string(
            doc = "Output TreeArtifact directory name (distinct from any sibling pycross_wheel_dir output).",
            mandatory = True,
        ),
        "match_patterns": attr.string_list(
            doc = "List of fnmatchcase globs corresponding to `patches` (or indexed by `patch_indices`).",
            mandatory = True,
        ),
        "patches": attr.label_list(
            doc = "Unique unified diff patch labels applied when their corresponding `match_patterns` match.",
            allow_files = True,
            mandatory = True,
        ),
        "patch_indices": attr.int_list(
            doc = "Optional index into `patches` for each entry in `match_patterns` (used when one patch applies to multiple globs). Defaults to `range(len(patches))`.",
        ),
        "site_paths": attr.string_list(doc = "Optional override for site-packages paths."),
        "bin_paths": attr.string_list(doc = "Optional override for bin paths."),
        "data_paths": attr.string_list(doc = "Optional override for data paths."),
        "include_paths": attr.string_list(doc = "Optional override for include paths."),
        "_tool": attr.label(
            default = Label("//pycross/private/tools:patch_wheel"),
            cfg = "exec",
            executable = True,
        ),
    },
)
