"""Repository rule that downloads (or links) a wheel, inspects it, and defines dep-free install targets."""

load("@bazel_tools//tools/build_defs/repo:utils.bzl", "read_user_netrc", "use_netrc")
load("@pypackaging.bzl", "pypackaging")
load("@rules_pycross_internal_config//:wheel_hooks.bzl", "WHEEL_METADATA_HOOKS")
load("//pycross/private:internal_repo.bzl", "exec_internal_tool")
load("//pycross/private:pypi_file.bzl", "DEFAULT_INDEX", "resolve_pypi_file", "warn_unverified_download")

_INSTALL_VARIANTS = (
    ("install", None),
    ("install_precompile", "enabled"),
    ("install_no_precompile", "disabled"),
)

def _render_wheel_file_build(
        filename,
        inspection_data,
        wheel_target = None,
        install_exclude_globs = None,
        site_paths = None,
        bin_paths = None,
        data_paths = None,
        include_paths = None,
        wheel_metadata_hooks = None):
    eff_wheel_target = wheel_target or filename
    eff_site_paths = site_paths if site_paths else inspection_data.get("site_paths", [])
    eff_bin_paths = bin_paths if bin_paths else inspection_data.get("bin_paths", [])
    eff_data_paths = data_paths if data_paths else inspection_data.get("data_paths", [])
    eff_include_paths = include_paths if include_paths else inspection_data.get("include_paths", [])
    parsed = pypackaging.utils.parse_wheel_filename(filename)
    package_name = parsed.name
    package_version = parsed.version.version_str

    hooks = WHEEL_METADATA_HOOKS if wheel_metadata_hooks == None else wheel_metadata_hooks
    adapter_metadata = {}
    for hook_name in sorted(hooks.keys()):
        hook_data = hooks[hook_name](
            inspection_data,
            install_exclude_globs = install_exclude_globs or [],
            package_name = package_name,
            package_version = package_version,
        )
        if hook_data:
            adapter_metadata[hook_name] = hook_data

    lines = [
        'load("@rules_pycross//pycross/private:wheel_library.bzl", "pycross_wheel_library", "pycross_wheel_metadata")',
        "",
        'package(default_visibility = ["//visibility:public"])',
        "",
        'exports_files(["inspection.json"])',
        "",
        "pycross_wheel_metadata(",
        '    name = "wheel",',
        "    wheel = {},".format(json.encode(eff_wheel_target)),
        "    site_paths = {},".format(json.encode(eff_site_paths)),
        "    bin_paths = {},".format(json.encode(eff_bin_paths)),
        "    data_paths = {},".format(json.encode(eff_data_paths)),
        "    include_paths = {},".format(json.encode(eff_include_paths)),
    ]
    if adapter_metadata:
        lines.append("    adapter_metadata_json = {},".format(json.encode(json.encode(adapter_metadata))))
    lines.append(")")

    for target_name, precompile_mode in _INSTALL_VARIANTS:
        lines.extend([
            "",
            "pycross_wheel_library(",
            "    name = {},".format(json.encode(target_name)),
            '    wheel = ":wheel",',
            "    package_name = {},".format(json.encode(package_name)),
            "    package_version = {},".format(json.encode(package_version)),
        ])
        if install_exclude_globs:
            lines.append("    install_exclude_globs = {},".format(json.encode(install_exclude_globs)))
        if precompile_mode:
            lines.append("    precompile = {},".format(json.encode(precompile_mode)))
        lines.append(")")

    lines.append("")
    return "\n".join(lines)

def _pycross_wheel_file_impl(rctx):
    if rctx.attr.wheel_file:
        if hasattr(rctx, "watch"):
            rctx.watch(rctx.attr.wheel_file)

        # Reference the local wheel directly by canonical label in BUILD.bazel
        # when unpatched instead of creating an absolute host-path symlink,
        # keeping this repo portable across --repo_contents_cache output bases
        # and Windows. When patches are set, patch_wheel.py writes the patched
        # wheel to `rctx.attr.filename` inside this repo so the source file is
        # never mutated.
        src_wheel_arg = str(rctx.path(rctx.attr.wheel_file))
        wheel_target = str(rctx.attr.wheel_file)
        is_reproducible = True
    else:
        if not rctx.attr.urls and not rctx.attr.package_name:
            fail("pycross_wheel_file requires 'wheel_file', 'urls', or 'package_name' to be set.")

        netrc = read_user_netrc(rctx)

        urls = rctx.attr.urls
        download_sha256 = rctx.attr.sha256
        if not urls:
            resolved = resolve_pypi_file(
                rctx,
                netrc,
                rctx.attr.indexes,
                rctx.attr.package_name,
                rctx.attr.filename,
                rctx.attr.sha256,
            )
            urls = [resolved.url]
            download_sha256 = rctx.attr.sha256 or resolved.sha256

        # Download the wheel file directly
        download_info = rctx.download(
            urls,
            rctx.attr.filename,
            download_sha256,
            auth = use_netrc(netrc, urls, {}),
        )
        if not rctx.attr.sha256:
            warn_unverified_download(
                rctx.attr.filename,
                download_info,
                verified_by_index = bool(download_sha256),
            )
        src_wheel_arg = rctx.attr.filename
        wheel_target = rctx.attr.filename
        is_reproducible = bool(rctx.attr.sha256)

    if rctx.attr.patches:
        patch_args = [
            "--wheel",
            src_wheel_arg,
            "--output",
            rctx.attr.filename,
        ]
        for patch_label in rctx.attr.patches:
            if hasattr(rctx, "watch"):
                rctx.watch(patch_label)
            patch_args.extend(["--patch", str(rctx.path(patch_label))])
        exec_internal_tool(
            rctx,
            rctx.attr._patch_wheel_tool,
            patch_args,
            include_patch_module = True,
        )
        inspect_wheel_arg = rctx.attr.filename
        wheel_target = rctx.attr.filename
    else:
        inspect_wheel_arg = src_wheel_arg

    # Inspect the wheel for site_paths, bin_paths, data_paths, and include_paths
    inspect_args = [
        "--wheel",
        inspect_wheel_arg,
        "--output",
        "inspection.json",
    ]
    if WHEEL_METADATA_HOOKS:
        inspect_args.append("--include-raw-files")
    exec_internal_tool(
        rctx,
        rctx.attr._inspect_tool,
        inspect_args,
    )
    inspection_data = json.decode(rctx.read("inspection.json"))

    rctx.file("BUILD.bazel", _render_wheel_file_build(
        filename = rctx.attr.filename,
        wheel_target = wheel_target,
        inspection_data = inspection_data,
        install_exclude_globs = rctx.attr.install_exclude_globs,
        site_paths = rctx.attr.site_paths,
        bin_paths = rctx.attr.bin_paths,
        data_paths = rctx.attr.data_paths,
        include_paths = rctx.attr.include_paths,
    ))

    if not hasattr(rctx, "repo_metadata"):
        return None

    # Everything this repo contains is determined by the recorded inputs when
    # the wheel is pinned by a sha256 or backed by a watched local file:
    # inspection.json and BUILD.bazel are derived from the wheel bytes and the
    # rule's attrs, and inspect_package.py sorts every list it emits. Without a
    # sha256 on a remote download, remote bytes can change, so the repo must not
    # be marked reproducible.
    return rctx.repo_metadata(reproducible = is_reproducible)

pycross_wheel_file = repository_rule(
    implementation = _pycross_wheel_file_impl,
    attrs = {
        "urls": attr.string_list(doc = "Direct download URLs. If empty, the file is looked up in `indexes`."),
        "wheel_file": attr.label(allow_single_file = True, doc = "Optional local .whl file to use instead of downloading."),
        "sha256": attr.string(default = "", doc = "Optional expected SHA-256 digest of the wheel."),
        "filename": attr.string(mandatory = True, doc = "The wheel filename."),
        "package_name": attr.string(doc = "Package name (required for index lookup)."),
        "indexes": attr.string_list(default = [DEFAULT_INDEX], doc = "Simple Repository API index URLs, tried in order."),
        "patches": attr.label_list(allow_files = True, doc = "Optional unified diff patches applied to the wheel archive before inspection."),
        "install_exclude_globs": attr.string_list(doc = "Optional globs of files to exclude during wheel installation."),
        "site_paths": attr.string_list(doc = "Optional override for auto-detected site-packages paths."),
        "bin_paths": attr.string_list(doc = "Optional override for auto-detected bin paths."),
        "data_paths": attr.string_list(doc = "Optional override for auto-detected data paths."),
        "include_paths": attr.string_list(doc = "Optional override for auto-detected include paths."),
        "_inspect_tool": attr.label(default = "//pycross/private/tools:inspect_package.py"),
        "_patch_wheel_tool": attr.label(default = "//pycross/private/tools:patch_wheel.py"),
    },
)

# Visible for testing
render_wheel_file_build_for_testing = _render_wheel_file_build
