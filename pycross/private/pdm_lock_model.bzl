"""Starlark PDM translator.

Replaces the Python pdm_translator.py with a pure-Starlark implementation.
Parses pdm.lock and pyproject.toml files, then produces the raw_lock.json
structure consumed by lock_resolver.bzl.
"""

load("@pypackaging.bzl", "pypackaging")
load(":lock_common.bzl", "read_toml_cached")
load(
    ":translator_graph.bzl",
    "apply_package_marker_forks",
    "build_lock_graph",
    "find_package_marker_forks",
    "fork_constraints_by_key",
    "resolve_lock_graph",
)
load(
    ":translator_project.bzl",
    "collect_pep621_requirements",
    "compute_requested_groups_for_model",
    "read_projects_and_lock",
    "validate_multi_project_groups",
)
load(
    ":translator_util.bzl",
    "canonicalize_name",
    "is_external_member_path",
    "make_file_entry",
    "make_git_file_entry",
    "parse_pep508_requirement",
    "record_root_marker",
    "strip_sha256_prefix",
)
load(":util.bzl", "url_filename")

def _parse_file_info(file_info, package_name, package_version):
    """Parse a PDM lock file entry into a file dict."""
    if "file" in file_info:
        filename = file_info["file"]
        urls = None
    elif "url" in file_info:
        url = file_info["url"]
        filename = url_filename(url)
        urls = [url]
    else:
        fail("PDM file entry has no 'file' or 'url' member")

    raw_hash = file_info.get("hash", "")
    return make_file_entry(
        filename,
        strip_sha256_prefix(raw_hash) if raw_hash else "",
        package_name,
        package_version,
        urls = urls,
    )

def _merge_pin_spec(existing_spec, new_spec, existing_marked, new_marked):
    """Merge two root pin specifiers for the same package."""
    if existing_marked or new_marked:
        if not existing_spec or not new_spec:
            return ""
        if existing_spec == new_spec:
            return new_spec
        return existing_spec + " || " + new_spec
    if not new_spec:
        return existing_spec
    if not existing_spec or existing_spec == new_spec:
        return new_spec
    return existing_spec + "," + new_spec

def _eval_pdm_extra_marker(dep_marker, extra_name, parsed_cache = None):
    """Evaluate `extra` conditions in `dep_marker` against `extra_name`.

    Returns:
        An environment-only marker string ("" if unconditional), or None if
        the dependency does not apply to `extra_name`.
    """
    if not dep_marker or "extra" not in dep_marker:
        return dep_marker
    if parsed_cache != None and dep_marker in parsed_cache:
        parsed = parsed_cache[dep_marker]
    else:
        parsed = pypackaging.markers.parse(dep_marker)
        if parsed_cache != None:
            parsed_cache[dep_marker] = parsed
    if "extra" not in pypackaging.markers.variables(parsed):
        return dep_marker
    res = pypackaging.markers.evaluate_partial(parsed, {"extra": extra_name})
    if res == False:
        return None
    if res == True:
        return ""
    return pypackaging.markers.to_string(res)

def _build_pdm_workspace_base(lock_dict):
    """Parse workspace-invariant PDM lock packages, marker forks, and lock graph once."""

    # Version check
    lock_version = lock_dict.get("metadata", {}).get("lock_version", "")
    if not lock_version:
        fail("PDM lock file has no version")

    # Check ~=4.0 compatibility: major must be 4
    v_parts = lock_version.split(".")
    if len(v_parts) < 1 or v_parts[0] != "4":
        fail("PDM lock file version {} not in supported range ~=4.0".format(lock_version))

    raw_packages = lock_dict.get("package", [])
    has_base_entry = {}
    for lock_pkg in raw_packages:
        if lock_pkg.get("extras"):
            continue
        pname = canonicalize_name(lock_pkg["name"])
        is_local = "path" in lock_pkg and "files" not in lock_pkg
        pver = lock_pkg.get("version") or ("0.0.0" if is_local else "")
        if pver:
            has_base_entry[(pname, pver)] = True

    base_packages = []
    extra_base_stubs = []
    extra_packages = []
    marker_parse_cache = {}
    for lock_pkg in raw_packages:
        name = canonicalize_name(lock_pkg["name"])
        is_local = "path" in lock_pkg and "files" not in lock_pkg
        version = lock_pkg.get("version")
        if not version:
            if is_local:
                version = "0.0.0"
            else:
                fail("Package '{}' in pdm.lock is missing a 'version' field".format(lock_pkg.get("name", "<unknown>")))
        pkg_extras = lock_pkg.get("extras", [])

        # Read package-level markers (PDM multi-target lock files)
        package_markers = lock_pkg.get("marker", "")
        source_dir = lock_pkg.get("subdirectory", "")

        files = [_parse_file_info(f, name, version) for f in lock_pkg.get("files", [])]

        # Git dependencies have no files; fetch the pinned revision instead.
        if "git" in lock_pkg and not files:
            revision = lock_pkg.get("revision")
            if not revision:
                fail("PDM git package {}=={} has no revision".format(name, version))
            files.append(make_git_file_entry(name, version, lock_pkg["git"], revision))

        norm_extras = list({canonicalize_name(e): True for e in pkg_extras}.keys())
        parsed_deps = [parse_pep508_requirement(s) for s in lock_pkg.get("dependencies", [])]

        if not norm_extras:
            deps = [
                {
                    "name": parsed.name,
                    "specifier": parsed.specifier,
                    "marker": parsed.marker,
                    "extras": parsed.extras if parsed.extras else [None],
                }
                for parsed in parsed_deps
            ]
            pkg = {
                "name": name,
                "version": version,
                "dependencies": deps,
                "files": files,
                "is_local": is_local,
                "extras": [],
                "markers": package_markers,
            }
            if source_dir:
                pkg["source_dir"] = source_dir
            base_packages.append(pkg)
            continue

        # PDM models extra combinations as separate [[package]] entries with
        # `extras = [...]` that list a self-edge to the base package plus the
        # optional dependencies. Starting with PDM lock 4.6.0 (pdm#2638), each
        # dependency retains its original `extra` marker so we can split
        # `foo[bar,qux]` into per-extra `foo[bar]` and `foo[qux]` packages by
        # partially evaluating `extra` against each extra name. Legacy <4.6.0
        # entries without `extra` markers keep all remaining deps on each extra.
        base_stub = {
            "name": name,
            "version": version,
            "dependencies": [],
            "files": files,
            "is_local": is_local,
            "extras": norm_extras,
            "markers": "" if (name, version) in has_base_entry else package_markers,
        }
        if source_dir:
            base_stub["source_dir"] = source_dir
        extra_base_stubs.append(base_stub)

        for extra in norm_extras:
            extra_deps = [{
                "name": name,
                "specifier": "==={}".format(version),
                "marker": "",
                "extras": [None],
            }]
            for parsed in parsed_deps:
                if parsed.name == name and not parsed.extras:
                    continue
                eval_marker = _eval_pdm_extra_marker(
                    parsed.marker,
                    extra,
                    parsed_cache = marker_parse_cache,
                )
                if eval_marker == None:
                    continue
                if parsed.name == name:
                    dep_extras = [e for e in parsed.extras if canonicalize_name(e) != extra]
                    if not dep_extras:
                        continue
                    dep_specifier = "==={}".format(version)
                else:
                    dep_extras = parsed.extras if parsed.extras else [None]
                    dep_specifier = parsed.specifier
                extra_deps.append({
                    "name": parsed.name,
                    "specifier": dep_specifier,
                    "marker": eval_marker,
                    "extras": dep_extras,
                })
            extra_pkg = {
                "name": "{}[{}]".format(name, extra),
                "version": version,
                "dependencies": extra_deps,
                "files": [],
                "is_local": is_local,
                "markers": package_markers,
            }
            if source_dir:
                extra_pkg["source_dir"] = source_dir
            extra_packages.append(extra_pkg)

    packages = base_packages + extra_base_stubs + extra_packages

    resolution_marker_exprs, forks_by_name = find_package_marker_forks(packages)
    graph = build_lock_graph(
        packages,
        resolution_marker_exprs = resolution_marker_exprs,
        fork_constraints = fork_constraints_by_key(forks_by_name),
        strict_dependencies = False,
    )
    return struct(
        packages = packages,
        resolution_marker_exprs = resolution_marker_exprs,
        forks_by_name = forks_by_name,
        graph = graph,
    )

def translate_pdm(project_dict, lock_dict, lock_model, workspace_cache = None):
    """Translates PDM project and lock data to raw_lock_data dict.

    This is a pure function with no I/O, suitable for direct testing.

    Args:
        project_dict: Parsed pyproject.toml dict, or list of parsed pyproject.toml dicts
            when translating multiple workspace projects.
        lock_dict: Parsed pdm.lock as a dict.
        lock_model: A struct containing the lock model attributes.
        workspace_cache: Optional dict shared across repos in the same workspace
            to reuse parsed lock packages, marker forks, and the lock graph.

    Returns:
        A dict in raw_lock.json format.
    """
    if workspace_cache != None:
        base = workspace_cache.get("pdm_base")
        if base == None:
            base = _build_pdm_workspace_base(lock_dict)
            workspace_cache["pdm_base"] = base
            workspace_cache["shared_packages"] = True
    else:
        base = _build_pdm_workspace_base(lock_dict)

    project_dicts = project_dict if type(project_dict) == "list" else [project_dict]
    multi_project = len(project_dicts) > 1
    dependency_groups = getattr(lock_model, "dependency_groups", ["default"])

    # Collect requirements based on group selection across all selected projects.
    requirements = []
    groups_seen = {}
    project_names = []

    for p_dict in project_dicts:
        project_section = p_dict.get("project", {})
        project_name = project_section.get("name")
        if project_name:
            project_names.append(project_name)

        optional_deps = project_section.get("optional-dependencies", {})

        # Development dependencies: dependency-groups + legacy tool.pdm.dev-dependencies
        dev_deps = dict(p_dict.get("dependency-groups", {}))
        legacy_dev_deps = p_dict.get("tool", {}).get("pdm", {}).get("dev-dependencies", {})
        if legacy_dev_deps:
            for group_name, deps in legacy_dev_deps.items():
                if group_name in dev_deps:
                    fail("PDM error: group '{}' cannot appear in both [dependency-groups] and [tool.pdm.dev-dependencies]".format(group_name))
                dev_deps[group_name] = deps

        # Enforce PDM PEP 735 rule
        for group_name in dev_deps:
            if group_name in optional_deps:
                fail("PDM error: the same group name '{}' MUST NOT appear in both development groups and [project.optional-dependencies]".format(group_name))

        available_groups = (
            ["default"] +
            ["optional:" + g for g in optional_deps.keys()] +
            ["group:" + g for g in dev_deps.keys()]
        )
        for g in available_groups:
            groups_seen[g] = True

        requested_groups_dict = compute_requested_groups_for_model(
            lock_model,
            available_groups,
            project_name = project_name,
            allow_missing = multi_project,
        )
        requirements.extend(collect_pep621_requirements(p_dict, requested_groups_dict, dev_deps = dev_deps))

    if multi_project:
        validate_multi_project_groups(dependency_groups, groups_seen, project_names)

    # Build pinned specs from requirements
    pinned_package_specs = {}
    pinned_has_marker = {}
    testonly_reqs = {}
    non_testonly_reqs = {}
    root_dependency_markers = {}
    for req, is_testonly in requirements:
        # name[extra] pins resolve to the emitted extra package (falling back
        # to lock_resolver synthesis if a lock puts extra markers on the base).
        for pin_name in [req.name] + ["{}[{}]".format(req.name, canonicalize_name(e)) for e in req.extras]:
            if pin_name not in pinned_package_specs:
                pinned_package_specs[pin_name] = {"": req.specifier}
            else:
                existing_spec = pinned_package_specs[pin_name].get("", "")
                merged_spec = _merge_pin_spec(
                    existing_spec,
                    req.specifier,
                    pinned_has_marker.get(pin_name, False),
                    bool(req.marker),
                )
                pinned_package_specs[pin_name] = {"": merged_spec}
            if req.marker:
                pinned_has_marker[pin_name] = True
            record_root_marker(root_dependency_markers, pin_name, req.marker)
            if is_testonly:
                testonly_reqs[pin_name] = True
            else:
                non_testonly_reqs[pin_name] = True

    testonly_pin_names = [name for name in testonly_reqs if name not in non_testonly_reqs]
    apply_package_marker_forks(pinned_package_specs, base.forks_by_name)

    return resolve_lock_graph(
        packages = base.packages,
        pinned_package_specs = pinned_package_specs,
        strict_dependencies = False,
        resolution_marker_exprs = base.resolution_marker_exprs,
        testonly_pins = testonly_pin_names,
        root_dependency_markers = root_dependency_markers,
        graph = base.graph,
    )

def discover_pdm_all_members(mctx, lock_file_label, toml_cache = None):
    """Parse pdm.lock and return workspace members (editable local packages).

    Args:
        mctx: The module_ctx object.
        lock_file_label: Label of the pdm.lock file.
        toml_cache: Optional dict caching decoded TOML files by label.

    Returns:
        A list of structs with 'name' and 'path' fields.
    """
    lock_data = read_toml_cached(mctx, lock_file_label, toml_cache)
    if lock_data == None:
        fail("Lock file not found: {}".format(lock_file_label))

    members = []
    seen = {}
    for pkg in lock_data.get("package", []):
        # PDM marks workspace members with editable = true and a path.
        path = pkg.get("path")
        if not pkg.get("editable") or type(path) != "string":
            continue
        if is_external_member_path(path):
            continue
        canon = canonicalize_name(pkg["name"])
        if canon in seen:
            continue
        seen[canon] = True
        members.append(struct(
            name = pkg["name"],
            path = path,
        ))

    return members or [struct(name = "root", path = "")]

def repo_create_pdm_model(rctx, extra_project_files, lock_file, lock_model, toml_cache = None, workspace_cache = None):
    """Run the PDM translator in pure Starlark."""
    project_dicts, lock_dict = read_projects_and_lock(rctx, extra_project_files, lock_file, lock_model, "pdm.lock", toml_cache)
    return translate_pdm(project_dicts, lock_dict, lock_model, workspace_cache = workspace_cache)
