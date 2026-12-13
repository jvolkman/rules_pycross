"""Starlark pylock (PEP 751) translator.

Replaces the Python pylock_translator.py with a pure-Starlark implementation.
Parses pylock.toml files and produces the raw_lock.json structure consumed by
lock_resolver.bzl.
"""

load("@pypackaging.bzl", "pypackaging")
load(
    ":translator_graph.bzl",
    "find_package_marker_forks",
    "fork_markers_by_key",
)
load(
    ":translator_project.bzl",
    "collect_pep621_requirements",
    "compute_requested_groups_for_model",
    "read_project_and_lock",
)
load(
    ":translator_util.bzl",
    "canonicalize_name",
    "combine_markers",
    "format_raw_lock",
    "make_archive_file_entry",
    "make_file_entry",
    "make_git_file_entry",
    "parse_pep508_requirement",
    "record_root_marker",
    "strip_sha256_prefix",
)
load(":util.bzl", "canonicalize_group_key", "format_package_key", "parse_package_key", "url_filename")

_INVERT_OP = {
    "==": "!=",
    "!=": "==",
    "<": ">=",
    ">=": "<",
    ">": "<=",
    "<=": ">",
    "in": "not in",
    "not in": "in",
}

# Only PEP 440 version variables have total ordering where `<` <-> `>=` and
# `>` <-> `<=` are complements (string comparisons `<`/`>` are always False).
_VERSION_VARS = {
    "implementation_version": True,
    "platform_release": True,
    "python_full_version": True,
    "python_version": True,
}

_EMPTY_SELECTION_ENV = {"dependency_groups": [], "extras": []}

def _collect_selection_names(parsed):
    """Collect string values compared with `in` against `dependency_groups` or `extras`."""
    groups = {}
    extras = {}
    stack = [parsed]
    for _ in range(1 << 16):
        if not stack:
            break
        node = stack.pop()
        for item in node:
            if type(item) == "list":
                stack.append(item)
            elif type(item) == "tuple":
                lhs, op, rhs = item
                if op != "in":
                    continue
                if rhs.type == "variable" and lhs.type == "string":
                    if rhs.value == "dependency_groups":
                        groups[lhs.value] = True
                    elif rhs.value == "extras":
                        extras[lhs.value] = True
    return sorted(groups.keys()), sorted(extras.keys())

def _selection_env(requested_groups):
    dep_groups = []
    req_extras = []
    seen_groups = {}
    seen_extras = {}
    for g in requested_groups:
        if g == "default":
            if "default" not in seen_groups:
                seen_groups["default"] = True
                dep_groups.append("default")
        elif g.startswith("group:"):
            raw = g[len("group:"):]
            for name in (raw, canonicalize_name(raw)):
                if name not in seen_groups:
                    seen_groups[name] = True
                    dep_groups.append(name)
        elif g.startswith("optional:"):
            raw = g[len("optional:"):]
            for name in (raw, canonicalize_name(raw)):
                if name not in seen_extras:
                    seen_extras[name] = True
                    req_extras.append(name)
    return {"dependency_groups": dep_groups, "extras": req_extras}

def _strip_selection_markers(marker, requested_groups = None):
    """Prune PEP 751 selection markers (`dependency_groups`, `extras`) using pypackaging.markers.

    Args:
        marker: A marker string, e.g. 'python_version < "3.10" and "default" in dependency_groups'.
        requested_groups: Optional iterable/dict of requested group specs ("default", "group:<g>",
            "optional:<e>"). When provided, selection terms are partially evaluated against them
            and False is returned as None (marker cannot match any requested group).

    Returns:
        An environment-only marker string ("" if unconditional), or None if excluded by
        `requested_groups`.
    """
    if not marker:
        return ""
    if "dependency_groups" not in marker and "extras" not in marker:
        return marker
    parsed = pypackaging.markers.parse(marker)
    if requested_groups != None:
        env = _selection_env(requested_groups)
    else:
        # Standalone lockfile with no pyproject.toml: assume all positively
        # referenced selection names are active so selection terms drop out.
        dep_groups, req_extras = _collect_selection_names(parsed)
        env = {"dependency_groups": dep_groups, "extras": req_extras}
    res = pypackaging.markers.evaluate_partial(parsed, env)
    if res == False:
        return None if requested_groups != None else ""
    if res == True:
        return ""
    return pypackaging.markers.to_string(res)

def _selects_requested_group(marker, requested_groups):
    """Whether a marker's selection terms positively match at least one requested group."""
    if not marker or ("dependency_groups" not in marker and "extras" not in marker):
        return False
    parsed = pypackaging.markers.parse(marker)
    req_res = pypackaging.markers.evaluate_partial(parsed, _selection_env(requested_groups))
    if req_res == False:
        return False
    empty_res = pypackaging.markers.evaluate_partial(parsed, _EMPTY_SELECTION_ENV)
    return req_res != empty_res

def _invert_marker_ast(marker):
    """Negate a PEP 508 marker via De Morgan's laws into a marker AST node, or return None."""
    if not marker:
        return None
    parsed = pypackaging.markers.parse(marker)
    if not parsed:
        return None

    stack = [("visit", parsed)]
    results = []
    for _ in range(1 << 16):
        if not stack:
            break
        kind, payload = stack.pop()
        if kind == "visit":
            if type(payload) == "tuple":
                lhs, op, rhs = payload
                inv = _INVERT_OP.get(op)
                if not inv:
                    return None
                if op in ("<", "<=", ">", ">="):
                    is_ver = (
                        (lhs.type == "variable" and lhs.value in _VERSION_VARS) or
                        (rhs.type == "variable" and rhs.value in _VERSION_VARS)
                    )
                    if not is_ver:
                        return None
                results.append((lhs, inv, rhs))
            elif type(payload) == "list":
                or_terms = []
                cur = []
                for elem in payload:
                    if elem == "or":
                        or_terms.append(cur)
                        cur = []
                    elif elem != "and":
                        cur.append(elem)
                if cur:
                    or_terms.append(cur)
                if not or_terms:
                    return None
                stack.append(("combine_or", len(or_terms)))
                for term in reversed(or_terms):
                    if not term:
                        return None
                    stack.append(("combine_and", len(term)))
                    for atom in reversed(term):
                        stack.append(("visit", atom))
            else:
                return None
        elif kind in ("combine_and", "combine_or"):
            # De Morgan: NOT (A and B) = (NOT A) or (NOT B); NOT (A or B) = (NOT A) and (NOT B).
            join_op = "or" if kind == "combine_and" else "and"
            parts = list(reversed([results.pop() for _ in range(payload)]))
            if len(parts) == 1:
                results.append(parts[0])
            else:
                node = [parts[0]]
                for p in parts[1:]:
                    node.append(join_op)
                    node.append(p)
                results.append(node)

    if len(results) != 1:
        return None
    return results[0]

def _has_lock_declared_groups(lock_dict):
    return bool(
        lock_dict.get("extras") or
        lock_dict.get("dependency-groups") or
        lock_dict.get("default-groups"),
    )

def _has_project_dep_metadata(project_dict):
    return bool(project_dict and ("project" in project_dict or "dependency-groups" in project_dict))

def _compute_pylock_requested_groups(project_dict, lock_dict, lock_model):
    if not _has_project_dep_metadata(project_dict) and not _has_lock_declared_groups(lock_dict):
        return None
    proj = project_dict or {}
    project_section = proj.get("project", {})
    optional_deps = project_section.get("optional-dependencies", {})
    dev_deps = proj.get("dependency-groups", {})
    available_groups = ["default"]
    seen = {"default": True}

    def _add_group(key):
        canon = canonicalize_group_key(key)
        if canon not in seen:
            seen[canon] = True
            available_groups.append(key)

    for g in optional_deps.keys():
        _add_group("optional:" + g)
    for g in dev_deps.keys():
        _add_group("group:" + g)
    for g in lock_dict.get("extras", []):
        _add_group("optional:" + g)
    for g in lock_dict.get("dependency-groups", []):
        if canonicalize_name(g) != "default":
            _add_group("group:" + g)
    for g in lock_dict.get("default-groups", []):
        if canonicalize_name(g) != "default":
            _add_group("group:" + g)

    return compute_requested_groups_for_model(
        lock_model,
        available_groups = available_groups,
        project_name = project_section.get("name"),
    )

def _resolve_pylock_project_pins(project_dict, requested_groups_dict, lock_packages, deps_by_name, pkg_markers, versions_all, has_graph):
    """Filter lock_packages and compute pins, testonly_pins, root_dependency_markers, and flat-env flag."""
    if requested_groups_dict == None:
        # Standalone lockfile without group metadata: include all active packages.
        pins = {}
        for pkg_key, pkg in lock_packages.items():
            pins.setdefault(pkg["name"], pkg_key)
        return lock_packages, pins, [], {}, (not has_graph and len(lock_packages) > 1)

    proj = project_dict or {}
    root_package_names = {}
    testonly_root_names = {}
    root_dependency_markers = {}
    for req, is_testonly in collect_pep621_requirements(proj, requested_groups_dict):
        pin_names = [req.name] + [format_package_key(req.name, extra = canonicalize_name(e)) for e in req.extras]
        for pin_name in pin_names:
            (testonly_root_names if is_testonly else root_package_names)[pin_name] = True
            record_root_marker(root_dependency_markers, pin_name, req.marker)

    # Seed roots for lock-declared groups absent from pyproject.toml (for example,
    # pipenv's `dependency-groups = ["dev"]` exported from a Pipfile, or a standalone
    # pylock.toml declaring top-level groups without a `[project]` table).
    has_project_table = "project" in proj
    project_section = proj.get("project", {})
    project_optionals = {canonicalize_name(g): True for g in project_section.get("optional-dependencies", {}).keys()}
    project_dep_groups = {canonicalize_name(g): True for g in proj.get("dependency-groups", {}).keys()}
    lock_only_groups = {}
    project_requested = {}
    for group_key, is_testonly in requested_groups_dict.items():
        if group_key == "default":
            if has_project_table:
                project_requested[group_key] = is_testonly
            else:
                lock_only_groups[group_key] = is_testonly
        elif group_key.startswith("group:"):
            if canonicalize_name(group_key[len("group:"):]) in project_dep_groups:
                project_requested[group_key] = is_testonly
            else:
                lock_only_groups[group_key] = is_testonly
        elif group_key.startswith("optional:"):
            if canonicalize_name(group_key[len("optional:"):]) in project_optionals:
                project_requested[group_key] = is_testonly
            else:
                lock_only_groups[group_key] = is_testonly

    if lock_only_groups:
        non_testonly_groups = {g: False for g, is_to in requested_groups_dict.items() if not is_to}
        seeded_names = {}
        for pkg_key, pkg in sorted(lock_packages.items()):
            raw_marker = pkg_markers[pkg_key]
            should_seed = False
            if "default" in lock_only_groups and _strip_selection_markers(raw_marker, {"default": False}) != None:
                should_seed = True
            elif _selects_requested_group(raw_marker, lock_only_groups):
                should_seed = True
            elif (
                project_requested and
                ("dependency_groups" in raw_marker or "extras" in raw_marker) and
                _strip_selection_markers(raw_marker, project_requested) != _strip_selection_markers(raw_marker, requested_groups_dict)
            ):
                should_seed = True
            if should_seed:
                seeded_names[pkg["name"]] = True

        for pkg_name in sorted(seeded_names.keys()):
            active_keys = [k for k in deps_by_name.get(pkg_name, []) if k in lock_packages]
            is_non_testonly = bool(non_testonly_groups) and any([
                _strip_selection_markers(pkg_markers[k], non_testonly_groups) != None
                for k in active_keys
            ])
            (root_package_names if is_non_testonly else testonly_root_names)[pkg_name] = True
            pkg_versions = versions_all.get(pkg_name, {})
            if len(pkg_versions) == 1:
                record_root_marker(root_dependency_markers, pkg_name, pkg_versions.values()[0])

    testonly_package_names = {n: True for n in testonly_root_names if n not in root_package_names}

    all_roots = dict(root_package_names)
    all_roots.update(testonly_package_names)
    root_base_names = {parse_package_key(n).name: True for n in all_roots.keys()}

    is_flat_env = False
    if not has_graph:
        # Graphless locks (pip lock, uv export, pipenv) describe one environment:
        # keep all selection-filtered packages whenever at least one root is present
        # and bundle them per-repo in `//:_env` rather than adding synthetic cycles.
        if not any([n in deps_by_name for n in root_base_names]):
            return {}, {}, [], {}, False
        is_flat_env = len(lock_packages) > 1
    else:
        # BFS from all root base package names to find reachable packages.
        visited_names = {}
        queue = sorted(root_base_names.keys())
        enqueued = dict(root_base_names)
        head = 0

        # Starlark has no while loop, simulate with for+range.
        # Each unique package name is enqueued at most once; upper bound is initial roots + edges.
        total_edges = 0
        for pkg_key in lock_packages:
            total_edges += len(lock_packages[pkg_key].get("dependencies", []))
        max_iter = total_edges + len(queue) + 1
        for _ in range(max_iter):
            if head >= len(queue):
                break
            curr = queue[head]
            head += 1
            visited_names[curr] = True

            for pkg_key in deps_by_name.get(curr, []):
                if pkg_key not in lock_packages:
                    continue
                for dep in lock_packages[pkg_key].get("dependencies", []):
                    dep_name = parse_package_key(dep["name"]).name
                    if dep_name not in enqueued:
                        enqueued[dep_name] = True
                        queue.append(dep_name)

        if head < len(queue):
            fail("BFS traversal exceeded max iterations; this is a bug in pycross")

        # PDM's export drops extras edges (requests[socks] -> pysocks), leaving
        # locked packages unreachable from the roots. If any such orphan's PDM
        # selection marker names a requested group, bundle this repo's surviving
        # packages via `//:_env` instead. Other unreachable packages are pruned as before.
        orphans = {
            k: True
            for k, pkg in lock_packages.items()
            if pkg["name"] not in visited_names and _selects_requested_group(pkg_markers[k], requested_groups_dict)
        }
        if orphans:
            lock_packages = {
                k: pkg
                for k, pkg in lock_packages.items()
                if k in orphans or pkg["name"] in visited_names
            }
            is_flat_env = len(lock_packages) > 1
        else:
            lock_packages = {
                pkg_key: pkg
                for pkg_key, pkg in lock_packages.items()
                if pkg["name"] in visited_names
            }

    pins = {}
    for root_name in sorted(all_roots.keys()):
        base_name = parse_package_key(root_name).name
        keys = deps_by_name.get(base_name, [])
        if keys:
            if "[" in root_name:
                pins[root_name] = format_package_key(root_name, parse_package_key(keys[0]).version)
            else:
                pins[root_name] = keys[0]

    return lock_packages, pins, sorted(testonly_package_names.keys()), root_dependency_markers, is_flat_env

def translate_pylock(lock_dict, project_dict, lock_model):
    """Translates pylock data to raw_lock_data dict.

    This is a pure function with no I/O, suitable for direct testing.

    Args:
        lock_dict: Parsed pylock.toml as a dict.
        project_dict: Parsed pyproject.toml as a dict (may be None).
        lock_model: A struct containing the lock model attributes.

    Returns:
        A dict in raw_lock.json format.
    """
    lock_version = lock_dict.get("lock-version", "")
    if str(lock_version) != "1.0":
        fail("Unsupported pylock lock-version: {}. Expected 1.0".format(lock_version))

    packages_list = lock_dict.get("package", lock_dict.get("packages", []))

    # Directory entries are local source trees (e.g. workspace members). Like
    # the other translators' local packages they have no downloadable
    # artifact, and uv omits their version.
    packages_list = [pkg for pkg in packages_list if "directory" not in pkg]
    for pkg in packages_list:
        if "version" not in pkg:
            fail("pylock package '{}' has no version, which rules_pycross requires".format(pkg["name"]))

    # pip lock, uv export, and pipenv write no dependency graph; their packages
    # are bundled per-repo via `env_packages` (`//:_env` in thin_package_repo).
    has_graph = bool([
        True
        for pkg in packages_list
        if "dependencies" in pkg or "dependencies" in pkg.get("tool", {}).get("pdm", {})
    ])

    requested_groups_dict = _compute_pylock_requested_groups(project_dict, lock_dict, lock_model)

    # Track all versions per name to support multi-target forks.
    versions_all = {}  # {name: {version: marker}} - all active versions with env markers
    all_lock_versions = {}  # {name: {version: True}} - all versions before selection pruning
    pkg_markers = {}  # {pkg_key: raw marker}
    active_packages_list = []
    for pkg in packages_list:
        name = canonicalize_name(pkg["name"])
        version = pkg["version"]
        all_lock_versions.setdefault(name, {})[version] = True
        marker = pkg.get("marker", "")

        # Prune dependency_groups/extras selection markers via pypackaging.markers.
        env_marker = _strip_selection_markers(marker, requested_groups_dict)
        if env_marker == None:
            continue
        active_packages_list.append(pkg)
        pkg_markers[format_package_key(name, version)] = marker
        versions_all.setdefault(name, {})[version] = env_marker

    # If a multi-version fork has a single unmarked fallback branch alongside
    # marked branches whose markers can be negated into a PEP 508 expression,
    # synthesize the complementary marker so both fork edges and pins stay
    # mutually exclusive. Otherwise keep "" as the fallback branch in pins.
    for version_markers in versions_all.values():
        if len(version_markers) <= 1:
            continue
        unmarked = [v for v, m in version_markers.items() if not m]
        marked = [m for m in version_markers.values() if m]
        if len(unmarked) == 1 and marked:
            inverted_asts = [_invert_marker_ast(m) for m in marked]
            if all(inverted_asts):
                combined = [inverted_asts[0]]
                for ast in inverted_asts[1:]:
                    combined.append("and")
                    combined.append(ast)
                version_markers[unmarked[0]] = pypackaging.markers.to_string(combined)

    lock_packages = {}
    for pkg in active_packages_list:
        name = canonicalize_name(pkg["name"])
        version = pkg["version"]
        pkg_key = format_package_key(name, version)

        raw_deps = pkg.get("dependencies")
        if raw_deps == None:
            # PDM's exporter records the graph as PEP 508 strings under tool.pdm.
            raw_deps = []
            for req_str in pkg.get("tool", {}).get("pdm", {}).get("dependencies", []):
                req = parse_pep508_requirement(req_str)
                for extra in req.extras or [""]:
                    raw_deps.append({
                        "name": format_package_key(req.name, extra = extra),
                        "marker": req.marker,
                    })

        dependencies = []
        for dep in raw_deps:
            dep_name_raw = dep["name"]
            if "[" in dep_name_raw:
                base_raw, extra_raw = dep_name_raw.split("[", 1)
                dep_name = canonicalize_name(base_raw)
                dep_extra = canonicalize_name(extra_raw.rstrip("]").strip())
            else:
                dep_name = canonicalize_name(dep_name_raw)
                dep_extra = ""
            dep_display = format_package_key(dep_name, extra = dep_extra)

            dep_versions = versions_all.get(dep_name)
            if not dep_versions:
                # buildifier: disable=print
                print("WARNING: dependency '{}' of '{}' not found in lockfile, skipping".format(
                    dep_display,
                    name,
                ))
                continue

            dep_marker = dep.get("marker", "")
            explicit_ver = dep.get("version")
            if explicit_ver:
                if explicit_ver not in dep_versions:
                    if explicit_ver not in all_lock_versions.get(dep_name, {}):
                        # buildifier: disable=print
                        print("WARNING: dependency '{}=={}' of '{}' not found in lockfile, skipping".format(
                            dep_display,
                            explicit_ver,
                            name,
                        ))
                    continue
                target_versions = [(explicit_ver, dep_versions[explicit_ver])]
            else:
                target_versions = sorted(dep_versions.items())

            for cand_ver, cand_marker in target_versions:
                dependencies.append({
                    "name": dep_display,
                    "version": cand_ver,
                    "marker": combine_markers(dep_marker, cand_marker),
                })

        files = []
        pkg_index = pkg.get("index", "")

        # Wheels and sdists
        sdist_list = pkg.get("sdists", pkg.get("sdist", []))
        if type(sdist_list) == "dict":
            sdist_list = [sdist_list]
        for artifact in list(pkg.get("wheels", pkg.get("wheel", []))) + list(sdist_list):
            if type(artifact) != "dict":
                continue
            url = artifact.get("url", "")
            filename = artifact.get("name", artifact.get("file", "")) or (url_filename(url) if url else "")
            hash_val = strip_sha256_prefix(artifact.get("hash", ""), required = False) or artifact.get("hashes", {}).get("sha256", "")
            files.append(make_file_entry(
                filename,
                hash_val,
                name,
                version,
                urls = [url] if url else None,
                index = "" if url else pkg_index,
            ))

        # Direct references: a VCS checkout or a source archive URL.
        source_dir = ""
        vcs = pkg.get("vcs")
        archive = pkg.get("archive")
        if vcs:
            commit = vcs.get("commit-id", "")
            if vcs.get("type") != "git" or not vcs.get("url") or not commit:
                fail("pylock package '{}': only git vcs entries with a url and commit-id are supported".format(name))
            files.append(make_git_file_entry(name, version, vcs["url"], commit))
            source_dir = vcs.get("subdirectory", "")
        elif archive:
            if not archive.get("url"):
                fail("pylock package '{}': local archive entries are not supported".format(name))
            files.append(make_archive_file_entry(name, version, archive["url"], archive.get("hashes", {}).get("sha256", "")))
            source_dir = archive.get("subdirectory", "")
        elif not files:
            fail("pylock package '{}' has no wheels, sdist, vcs, or archive entry".format(name))

        raw_package = {
            "name": name,
            "version": version,
            "dependencies": sorted(dependencies, key = lambda d: (d["name"], d["version"])),
            "files": sorted(files, key = lambda f: f["name"]),
        }
        if source_dir:
            raw_package["source_dir"] = source_dir

        lock_packages[pkg_key] = raw_package

    deps_by_name = {}  # {name: [pkg_key, ...]}
    for pkg_key, pkg in lock_packages.items():
        deps_by_name.setdefault(pkg["name"], []).append(pkg_key)

    lock_packages, pins, testonly_pins, root_dependency_markers, is_flat_env = _resolve_pylock_project_pins(
        project_dict,
        requested_groups_dict,
        lock_packages,
        deps_by_name,
        pkg_markers,
        versions_all,
        has_graph,
    )

    env_packages = None
    if is_flat_env:
        env_packages = {
            pkg_key: versions_all[pkg["name"]][pkg["version"]]
            for pkg_key, pkg in sorted(lock_packages.items())
        }

    forks_by_name = find_package_marker_forks(
        lock_packages.values(),
        markers_by_pkg = versions_all,
        allow_unmarked_fallback = True,
    )
    pin_rules = {}
    for pin_name, pkg_key in pins.items():
        base_name = pin_name.split("[")[0]
        edge_markers = root_dependency_markers.get(pin_name)
        fork_versions = forks_by_name.get(base_name)
        if fork_versions:
            rules = []
            for fver, fork_marker in sorted(fork_versions.items()):
                target = format_package_key(pin_name, fver)
                for m in (edge_markers or [""]):
                    rule = {"target": target}
                    combined = combine_markers(m, fork_marker)
                    if combined:
                        rule["marker"] = combined
                    if not fork_marker:
                        rule["fallback"] = True
                    rules.append(rule)
            pin_rules[pin_name] = rules
        elif edge_markers:
            pin_rules[pin_name] = [{"target": pkg_key, "marker": m} for m in edge_markers]
        else:
            pin_rules[pin_name] = pkg_key

    return format_raw_lock(
        lock_packages,
        pin_rules,
        testonly_pins = testonly_pins,
        fork_markers = fork_markers_by_key(forks_by_name),
        env_packages = env_packages,
    )

# buildifier: disable=unused-variable
def repo_create_pylock_model(rctx, extra_project_files, lock_file, lock_model, toml_cache = None, workspace_cache = None):
    """Run the pylock translator in pure Starlark."""
    project_dict, lock_dict = read_project_and_lock(rctx, extra_project_files, lock_file, lock_model, "the pylock file", toml_cache)
    return translate_pylock(lock_dict, project_dict, lock_model)
