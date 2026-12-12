"""Pure-Starlark wheel layout derivation for rules_py's PyWheelsInfo contract.

Kept free of `@rules_py` loads so repository rules (`pycross_wheel_file` and
`pycross_sdist_repo`) can run `derive_wheel_metadata` at repo time without
pulling in `@rules_py`'s build-rule definitions.
"""

# buildifier: disable=bzl-visibility
load("@rules_pycross//pycross/private:fnmatch.bzl", "compile_glob", "match_compiled_glob")

_NATIVE_EXTS = (".so", ".pyd", ".dylib", ".dll")

def underscore_name(name):
    """PEP 503-style underscore normalization matching dist-info / @pip//<pkg> keys.

    Args:
        name: Raw Python distribution name.

    Returns:
        Normalized lowercase underscore-separated name.
    """
    if not name:
        return ""
    lowered = name.lower().replace("-", "_").replace(".", "_")
    parts = [p for p in lowered.split("_") if p]
    return "_".join(parts)

def _is_native_library_file(filename):
    for ext in _NATIVE_EXTS:
        if filename.endswith(ext):
            return True
    _, so_sep, so_ver = filename.partition(".so.")
    return bool(so_sep and so_ver and so_ver[0].isdigit())

def _is_excluded_compiled(path, compiled_globs):
    for compiled in compiled_globs:
        if match_compiled_glob(path, compiled):
            return True
        if compiled.ends_with_star and match_compiled_glob(path + "/", compiled):
            return True
    return False

def _data_dir_candidates(package_name, package_version):
    if not (package_name and package_version):
        return []
    normalized = "{}-{}.data".format(underscore_name(package_name), package_version)
    raw_name = package_name.replace("-", "_").replace(".", "_")
    raw = "{}-{}.data".format(raw_name, package_version)
    if raw != normalized:
        return [normalized, raw]
    return [normalized]

def _is_excluded_data_path(rel_path, data_dirs, compiled_globs):
    for data_dir in data_dirs:
        if _is_excluded_compiled("{}/data/{}".format(data_dir, rel_path), compiled_globs):
            return True
    return False

def derive_wheel_layout(site_files, data_files = (), console_scripts = ()):
    """Derive site-packages layout metadata matching rules_py's PyWheelsInfo contract.

    Args:
        site_files: Sequence of site-packages-relative file paths (including `.dist-info/...`).
        data_files: Sequence of PEP 427 `.data/data/` prefix-relative file paths.
        console_scripts: Sequence of `[console_scripts]` entries encoded as `name=module:func`.

    Returns:
        Dict of layout fields ready to pass to `make_wheel_record`.
    """
    record_segments = []
    for path in site_files:
        segments = path.split("/")
        if not segments or not segments[0] or segments[0] in (".", ".."):
            continue
        record_segments.append(segments)

    top_levels_set = {}
    regular_top_levels = {}
    dirs_set = {}
    init_dirs = {}
    native_segments = []

    for segments in record_segments:
        first = segments[0]
        top_levels_set[first] = True
        if len(segments) == 1 or segments[1] == "__init__.py":
            regular_top_levels[first] = True
        if len(segments) >= 2 and _is_native_library_file(segments[-1]):
            native_segments.append(segments)
        for i in range(1, len(segments)):
            dirs_set["/".join(segments[:i])] = True
        if len(segments) >= 2 and segments[-1] == "__init__.py":
            init_dirs["/".join(segments[:-1])] = True

    top_level_dirs = sorted([
        tl
        for tl in top_levels_set
        if tl in dirs_set and not tl.endswith(".dist-info") and not tl.endswith(".egg-info")
    ])
    namespace_top_levels = sorted([
        tl
        for tl in top_levels_set
        if tl not in regular_top_levels and not tl.endswith(".dist-info") and not tl.endswith(".egg-info")
    ])
    namespace_set = {tl: True for tl in namespace_top_levels}

    namespace_entries_set = {}
    for segments in record_segments:
        if segments[0] not in namespace_set:
            continue
        for depth in range(2, len(segments) + 1):
            prefix = "/".join(segments[:depth])
            if depth == len(segments) or prefix in init_dirs:
                namespace_entries_set[prefix] = True
                break

    namespace_dirs = []
    regular_roots = []
    for d in sorted(dirs_set.keys()):
        segments = d.split("/")
        if segments[0] not in namespace_set:
            continue
        boundary = None
        for i in range(len(segments)):
            prefix = "/".join(segments[:i + 1])
            if prefix in init_dirs:
                boundary = prefix
                break
        if boundary == None:
            if len(segments) >= 2:
                namespace_dirs.append(d)
        elif boundary == d:
            regular_roots.append(d)

    collision_roots = namespace_dirs + regular_roots
    native_roots = {}
    for segments in native_segments:
        native_roots[segments[0]] = True
        joined = "/".join(segments)
        for root in collision_roots:
            if joined.startswith(root + "/"):
                native_roots[root] = True

    clean_data_files = sorted({
        p: True
        for p in data_files
        if p and all([seg and seg not in (".", "..") for seg in p.split("/")])
    }.keys())

    return {
        "top_levels": sorted(top_levels_set.keys()),
        "top_level_dirs": top_level_dirs,
        "namespace_top_levels": namespace_top_levels,
        "namespace_entries": sorted(namespace_entries_set.keys()),
        "namespace_dirs": namespace_dirs,
        "regular_roots": regular_roots,
        "native_roots": sorted(native_roots.keys()),
        "console_scripts": sorted(console_scripts),
        "data_files": clean_data_files,
    }

def derive_wheel_metadata(
        inspection_data,
        *,
        install_exclude_globs = [],
        package_name = "",
        package_version = ""):
    """Repo-time hook computing rules_py wheel layout metadata from `inspect_package.py` output.

    Args:
        inspection_data: Decoded JSON dict from `inspect_package.py --include-raw-files`.
        install_exclude_globs: Install-time exclude globs from the wheel repo rule.
        package_name: Normalized package name (empty for sdists).
        package_version: Package version string (empty for sdists).

    Returns:
        Dict stored under `adapter_metadata["rules_py"]`, or `{}` when nothing to record.
    """
    raw_site_files = inspection_data.get("raw_site_files")
    console_scripts = inspection_data.get("console_scripts") or []
    if raw_site_files == None:
        # Sdist repo: exact site layout is unknown until build time, so only
        # console_scripts from [project.scripts] are recorded.
        return {"console_scripts": sorted(console_scripts)} if console_scripts else {}

    raw_data_files = inspection_data.get("raw_data_files") or []
    if install_exclude_globs:
        compiled_globs = [compile_glob(p) for p in install_exclude_globs]
        raw_site_files = [p for p in raw_site_files if not _is_excluded_compiled(p, compiled_globs)]
        data_dirs = _data_dir_candidates(package_name, package_version)
        if data_dirs:
            raw_data_files = [
                p
                for p in raw_data_files
                if not _is_excluded_data_path(p, data_dirs, compiled_globs)
            ]

    return derive_wheel_layout(
        raw_site_files,
        data_files = raw_data_files,
        console_scripts = console_scripts,
    )

def filter_wheel_layout(
        wheel_layout,
        *,
        dist_info_dir = None,
        package_name = "",
        package_version = "",
        exclude_globs = []):
    """Normalize `.dist-info` directory names and apply analysis-time exclude globs.

    Args:
        wheel_layout: Layout dict from `adapter_metadata["rules_py"]`.
        dist_info_dir: Normalized `<pkg>-<ver>.dist-info` dir name written by `wheel_installer`.
        package_name: Package name for `<dist>.data/data/` matching.
        package_version: Package version for `<dist>.data/data/` matching.
        exclude_globs: Analysis-time `install_exclude_globs` from `pycross_wheel_library`.

    Returns:
        Normalized/filtered copy of `wheel_layout`.
    """
    if not wheel_layout:
        return {}

    result = dict(wheel_layout)
    if dist_info_dir and result.get("top_levels"):
        result["top_levels"] = sorted({
            (dist_info_dir if tl.endswith(".dist-info") else tl): True
            for tl in result["top_levels"]
        }.keys())

    if exclude_globs:
        compiled_globs = [compile_glob(p) for p in exclude_globs]
        for field in (
            "top_levels",
            "top_level_dirs",
            "namespace_top_levels",
            "namespace_entries",
            "namespace_dirs",
            "regular_roots",
            "native_roots",
        ):
            if result.get(field):
                result[field] = [
                    p
                    for p in result[field]
                    if not _is_excluded_compiled(p, compiled_globs)
                ]
        data_dirs = _data_dir_candidates(package_name, package_version)
        if data_dirs and result.get("data_files"):
            result["data_files"] = [
                p
                for p in result["data_files"]
                if not _is_excluded_data_path(p, data_dirs, compiled_globs)
            ]

    return result
