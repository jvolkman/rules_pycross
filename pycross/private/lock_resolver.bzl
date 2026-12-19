"""Starlark implementation of the raw lock resolver."""

load("@pypackaging.bzl", "pypackaging")
load(":fnmatch.bzl", "compile_glob", "match_compiled_glob")
load(":pep508_marker_values.bzl", "build_marker_environment", "prepare_markers", "with_extra")
load(":target_platform.bzl", "compute_supported_tags")
load(
    ":util.bzl",
    "base_package_key",
    "canonicalize_package_key",
    "format_package_key",
    "has_build_fallback",
    "is_universal_py3_wheel",
    "marker_uses_extra",
    "normalize_pin_rules",
    "parse_package_key",
    "pin_target_keys",
)
load(":variant_util.bzl", "fold_variant_marker", "has_variant_token")

# Declarative spec for package() annotation fields passed through to resolved packages:
#   field_name -> (default, mode)
# where `mode` controls tag-to-dict conversion and resolver post-processing:
#   "plain": pass value through unchanged
#   "label": stringify scalar Label during tag conversion
#   "label_list": stringify each Label in a list during tag conversion
#   "dedup": deduplicate list entries while preserving order
# Note: fields consumed by spoke_repo must also be forwarded in
# spoke_repo.bzl:build_spoke_payloads.
PASSTHROUGH_PACKAGE_ATTRS = {
    "build_backend": (None, "plain"),
    "build_target": (None, "label"),
    "build_mode": ("auto", "plain"),
    "build_tools_repo": (None, "plain"),
    "install_exclude_globs": ([], "dedup"),
    "pre_build_patches": ([], "label_list"),
    "site_hooks": ([], "plain"),
    "site_paths": ([], "plain"),
    "bin_paths": ([], "plain"),
    "data_paths": ([], "plain"),
    "include_paths": ([], "plain"),
    "wheel_library_tags": ([], "plain"),
    "precompile": ("", "plain"),
}

_WHEEL_PATH_ATTRS = ("site_paths", "bin_paths", "data_paths", "include_paths")

def _append_unique(dst, items):
    seen = {v: True for v in dst}
    for item in items:
        if item not in seen:
            seen[item] = True
            dst.append(item)

def _default_value(default):
    return list(default) if type(default) == "list" else default

def _file_key(f):
    sha256 = f.get("sha256", "")
    key = "{}/{}".format(f["name"], sha256[:8] if sha256 else "nohash")
    extra = ""
    if f.get("urls"):
        extra += ",".join(f["urls"])
    if f.get("index"):
        extra += "|" + f["index"]
    if extra:
        h = hash(extra)
        key += "/%x" % (h & 0xffffffff)
    return key

def _package_source(raw_pkg):
    """Return the human-readable source identifier for a raw lock package, or ''."""
    if raw_pkg.get("source"):
        return raw_pkg["source"]
    for f in raw_pkg.get("files", []):
        if f.get("index"):
            return f["index"]
    for f in raw_pkg.get("files", []):
        urls = f.get("urls", [])
        if urls:
            url = urls[0]
            return url[4:] if url.startswith("git+") else url
    return ""

def _build_pkg_index(all_package_keys):
    """Build lookup indices over locked package keys for annotation and dependency resolution."""
    versions_by_name = {}
    keys_by_name_version = {}
    canonical_to_key = {}
    source_by_key = {}
    locked_versions_by_simple_name = {}
    for pkg_key, raw_pkg in all_package_keys.items():
        parts = parse_package_key(pkg_key)

        if parts.name not in locked_versions_by_simple_name:
            locked_versions_by_simple_name[parts.name] = []
        if parts.version not in locked_versions_by_simple_name[parts.name]:
            locked_versions_by_simple_name[parts.name].append(parts.version)

        canon = canonicalize_package_key(pkg_key)
        canonical_to_key[canon.canonical] = pkg_key
        dep_name = format_package_key(canon.name, extra = canon.extra)
        dep_nv = format_package_key(canon.name, canon.version, extra = canon.extra)
        versions_by_name.setdefault(dep_name, []).append(pkg_key)
        keys_by_name_version.setdefault(dep_nv, []).append(pkg_key)
        src = _package_source(raw_pkg)
        if src:
            source_by_key[pkg_key] = src

    return struct(
        versions_by_name = versions_by_name,
        keys_by_name_version = keys_by_name_version,
        canonical_to_key = canonical_to_key,
        source_by_key = source_by_key,
        all_package_keys = all_package_keys,
        locked_versions_by_simple_name = locked_versions_by_simple_name,
    )

def _lookup_pkg_keys(pkg_index, spec):
    """Canonicalize `spec` and return `(canonical, matching_keys)` from `pkg_index`."""
    parsed = canonicalize_package_key(spec)
    if parsed.has_tag:
        resolved = pkg_index.canonical_to_key.get(parsed.canonical)
        options = [resolved] if resolved else []
    elif parsed.has_version:
        options = list(pkg_index.keys_by_name_version.get(parsed.canonical, []))
    else:
        options = list(pkg_index.versions_by_name.get(parsed.canonical, []))
    return parsed.canonical, options

def _dep_is_ignored(dep_key, ignore_deps):
    """Return True if `dep_key` matches any canonical entry in `ignore_deps`."""
    if not ignore_deps:
        return False
    canon = canonicalize_package_key(dep_key)
    canon_name = format_package_key(canon.name, extra = canon.extra)
    canon_nv = format_package_key(canon.name, canon.version, extra = canon.extra)
    return canon_name in ignore_deps or canon_nv in ignore_deps or canon.canonical in ignore_deps

def _resolve_matching_keys(name, pkg_index, attr_name, source = "", allow_multiple_sources = False):
    """Resolve a package spec (and optional `source`) to one or more locked package keys."""
    _, options = _lookup_pkg_keys(pkg_index, name)

    if not options:
        fail('{} entry "{}" matches no packages'.format(attr_name, name))

    source_by_key = pkg_index.source_by_key
    if source and source != "*":
        filtered = [k for k in options if source_by_key.get(k, "") == source]
        if not filtered:
            available = sorted({source_by_key[k]: True for k in options if source_by_key.get(k)}.keys())
            fail('{} entry "{}" with source "{}" matches no packages (available sources: {})'.format(
                attr_name,
                name,
                source,
                available,
            ))
        options = filtered

    if len(options) > 1:
        unique_versions = {(parse_package_key(k).name, parse_package_key(k).version): True for k in options}
        if allow_multiple_sources and source == "*" and len(unique_versions) == 1:
            return sorted(options)
        if allow_multiple_sources and len(unique_versions) == 1:
            formatted = []
            for k in sorted(options):
                parts = parse_package_key(k)
                display = format_package_key(parts.name, parts.version, extra = parts.extra)
                if source_by_key.get(k):
                    formatted.append('{} (source = "{}")'.format(display, source_by_key[k]))
                else:
                    formatted.append(k)
            fail('{} entry "{}" matches multiple sources (set `source` to choose one, or `source = "*"` for all): {}'.format(attr_name, name, ", ".join(formatted)))
        if any([parse_package_key(k).tag for k in options]):
            formatted = [
                '{} (source = "{}")'.format(k, source_by_key[k]) if source_by_key.get(k) else k
                for k in sorted(options)
            ]
            fail('{} entry "{}" matches multiple packages (choose one): {}'.format(attr_name, name, ", ".join(formatted)))
        fail('{} entry "{}" matches multiple packages (choose one): {}'.format(attr_name, name, sorted(options)))

    return options

def _resolve_single_version(name, pkg_index, attr_name, source = ""):
    return _resolve_matching_keys(
        name,
        pkg_index,
        attr_name,
        source = source,
    )[0]

def _apply_annotation(ann, pkg_index):
    build_deps = [
        _resolve_single_version(dep, pkg_index, "extra_build_tools")
        for dep in ann.get("extra_build_tools", [])
    ]

    ignore_deps = {}
    for dep in ann.get("ignore_dependencies", []):
        canonical, matches = _lookup_pkg_keys(pkg_index, dep)
        if not matches:
            fail('ignore_dependencies entry "{}" matches no packages'.format(dep))
        ignore_deps[canonical] = True

    extra_deps = [
        _resolve_single_version(dep, pkg_index, "extra_dependencies")
        for dep in ann.get("extra_dependencies", [])
    ]

    passthrough = {}
    for field, (default, mode) in PASSTHROUGH_PACKAGE_ATTRS.items():
        val = ann.get(field)
        if not val:
            passthrough[field] = _default_value(default)
        elif mode == "dedup":
            passthrough[field] = list({g: True for g in val}.keys())
        else:
            passthrough[field] = val

    return struct(
        extra_build_tools = build_deps,
        ignore_dependencies = ignore_deps,
        extra_dependencies = extra_deps,
        passthrough = passthrough,
        explicit_build_mode = ann.get("build_mode") or "",
    )

def _collect_package_annotations(annotations_data, pkg_index):
    annotations = {}

    wildcard_annotation = annotations_data.get("*")
    specific_annotations = {k: v for k, v in annotations_data.items() if k != "*"}

    specific_keys = {}
    for pkg, ann in specific_annotations.items():
        pkg_spec = pkg[0] if type(pkg) == "tuple" else pkg
        pkg_source = pkg[1] if type(pkg) == "tuple" else ann.get("source", "")
        resolved_pkgs = _resolve_matching_keys(
            pkg_spec,
            pkg_index,
            "annotations",
            source = pkg_source,
            allow_multiple_sources = True,
        )
        if wildcard_annotation:
            merged = dict(wildcard_annotation)
            merged.update(ann)
        else:
            merged = ann
        applied = _apply_annotation(merged, pkg_index)
        for resolved_pkg in resolved_pkgs:
            if resolved_pkg in specific_keys:
                fail('Multiple annotations match package "{}"'.format(resolved_pkg))
            annotations[resolved_pkg] = applied
            specific_keys[resolved_pkg] = True

    wildcard_only_keys = {}
    if wildcard_annotation:
        resolved_wildcard = None
        for pkg_key in pkg_index.all_package_keys:
            if pkg_key not in specific_keys:
                if resolved_wildcard == None:
                    resolved_wildcard = _apply_annotation(wildcard_annotation, pkg_index)
                annotations[pkg_key] = resolved_wildcard
                wildcard_only_keys[pkg_key] = True

    return annotations, wildcard_only_keys

def _create_package_resolver(pkg_key, pkg, ann, context):
    parts = parse_package_key(pkg_key)
    pkg_name = parts.name
    pkg_version = parts.version
    pkg_extra = parts.extra

    package_sources = {}
    for f in pkg.get("files", []):
        existing = package_sources.get(f["name"])
        if existing != None and "file" in existing:
            existing_file = existing["file"]

            # Two files sharing a name with different hashes (or two unhashed
            # entries from different sources) cannot be silently collapsed:
            # keeping whichever entry is seen last makes wheel selection
            # non-deterministic and is a supply-chain hazard. This commonly
            # happens when a package is listed under more than one index. Fail
            # and require the user to disambiguate. Multiple sdists with the
            # same name are left unhandled.
            existing_sha = existing_file.get("sha256") or ""
            new_sha = f.get("sha256") or ""
            sources_differ = (
                (existing_file.get("urls") or []) != (f.get("urls") or []) or
                (existing_file.get("index") or "") != (f.get("index") or "")
            )
            if existing_file["name"].endswith(".whl") and (
                existing_sha != new_sha or (not existing_sha and not new_sha and sources_differ)
            ):
                fail(
                    ("package {name}=={version} has multiple distinct files named {filename} " +
                     "(sha256 {existing_sha} vs {new_sha}). This usually means the package is " +
                     "listed under more than one index with different content; pin the package " +
                     "to a single index to resolve the ambiguity.").format(
                        name = pkg_name,
                        version = pkg_version,
                        filename = repr(f["name"]),
                        existing_sha = existing_sha or "<none>",
                        new_sha = new_sha or "<none>",
                    ),
                )
        package_sources[f["name"]] = {"file": f}

    pkg_key_no_extra = base_package_key(pkg_key)
    pkg_name_ver = "{}@{}".format(pkg_name, pkg_version)
    for filename, label in context.local_wheels.get(pkg_name_ver, {}).items():
        package_sources[filename] = {"label": label}

    wheel_candidates = []
    wheel_candidate_files = {}
    for filename, source in sorted(package_sources.items()):
        if not filename.endswith(".whl"):
            continue

        file_ref = None
        if "label" in source:
            file_ref = {"label": source["label"]}
        elif "file" in source:
            f = source["file"]
            fk = _file_key(f)
            file_ref = {"key": fk}
            wheel_candidate_files[fk] = f

        wheel_candidates.append({
            "filename": filename,
            "file_reference": file_ref,
        })

    sdist_file = None
    sdist_file_obj = None
    for f in pkg.get("files", []):
        if not f["name"].endswith(".whl"):
            sdist_file = {"key": _file_key(f)}
            sdist_file_obj = f
            break

    extra_build_tools = []
    all_dependency_keys = []
    ann_build_deps = ann.extra_build_tools if ann else []
    ann_ignore_deps = ann.ignore_dependencies if ann else {}

    normal_deps = {d.get("key") or "{}@{}".format(d["name"], d["version"]): True for d in pkg.get("dependencies", [])}

    for dep_key in ann_build_deps:
        if base_package_key(dep_key) == pkg_key_no_extra:
            continue
        if dep_key not in normal_deps:
            extra_build_tools.append(dep_key)
            all_dependency_keys.append(dep_key)

    marker_dependencies = []
    for dep in pkg.get("dependencies", []):
        dep_key = dep.get("key") or "{}@{}".format(dep["name"], dep["version"])
        if _dep_is_ignored(dep_key, ann_ignore_deps):
            continue
        marker_dependencies.append({
            "key": dep_key,
            "marker": dep.get("marker") or "",
        })
        all_dependency_keys.append(dep_key)

    ann_extra_deps = ann.extra_dependencies if ann else []
    for dep_key in ann_extra_deps:
        if base_package_key(dep_key) == pkg_key_no_extra:
            continue
        if dep_key not in normal_deps:
            marker_dependencies.append({
                "key": dep_key,
                "marker": "",
            })
            all_dependency_keys.append(dep_key)

    passthrough = ann.passthrough if ann else None
    explicit_build_mode = ann.explicit_build_mode if ann else ""
    build_mode = explicit_build_mode or pkg.get("build_mode") or "auto"
    always_build = build_mode == "always"
    build_target = passthrough["build_target"] if passthrough else None

    if not pkg_extra and not wheel_candidates and sdist_file == None and not build_target:
        fail("Package {} has no compatible wheels and no sdist found.".format(pkg_key))

    # When build_mode = "always" or build_target is set, the user explicitly wants the
    # sdist/build_target used rather than pre-built wheels from the registry.
    # Clear wheel_candidates and wheel_candidate_files so the spoke aliases
    # directly to the sdist/build_target and lock_repo_creation does not
    # instantiate unused pycross_wheel_file repos.
    if always_build or build_target:
        wheel_candidates = []
        wheel_candidate_files = {}

    if not pkg_extra and always_build and sdist_file == None and not build_target:
        fail("Package {} has build_mode = \"always\" but no sdist to build from.".format(pkg_key))

    resolved_pkg = {
        "name": pkg_name,
        "version": pkg_version,
        "marker_dependencies": marker_dependencies,
        "sdist_file": sdist_file,
        "extra_build_tools": extra_build_tools,
        "wheel_candidates": wheel_candidates,
    }
    for field, (default, _) in PASSTHROUGH_PACKAGE_ATTRS.items():
        resolved_pkg[field] = passthrough[field] if passthrough else _default_value(default)
    resolved_pkg["build_mode"] = build_mode
    if pkg.get("source_dir"):
        resolved_pkg["source_dir"] = pkg["source_dir"]

    return struct(
        resolved_package = resolved_pkg,
        all_dependency_keys = all_dependency_keys,
        wheel_candidate_files = wheel_candidate_files,
        sdist_file_obj = sdist_file_obj,
        key = pkg_key,
    )

def _synthesize_extra_package(next_package_key, lock_model_packages, synthesized_packages):
    parts = parse_package_key(next_package_key)
    if not parts.extra:
        fail("Missing package {}".format(next_package_key))

    base_key = base_package_key(next_package_key)
    base_package = lock_model_packages.get(base_key) or synthesized_packages.get(base_key)
    if not base_package:
        fail("Missing base package {} for extra {}".format(base_key, next_package_key))

    base_deps = base_package.get("dependencies", [])
    base_self_dep = {
        "name": parts.name,
        "version": parts.version,
        "marker": "",
    }
    if parts.tag:
        base_self_dep["key"] = base_key
    synthesized_deps = list(base_deps) + [base_self_dep]
    raw_pkg = {
        "name": parts.name,
        "version": parts.version,
        "dependencies": synthesized_deps,
        "files": [],
    }
    if base_package.get("source"):
        raw_pkg["source"] = base_package["source"]
    synthesized_packages[next_package_key] = raw_pkg
    return raw_pkg

def _resolve_base_packages(
        lock_model_packages,
        context,
        annotations,
        wildcard_only_keys):
    work_set = {k: True for k in lock_model_packages.keys()}
    enqueued = dict(work_set)
    work = work_set.keys()

    packages_by_package_key = {}
    synthesized_packages = {}

    # Starlark has no while loops, so we simulate one with for+range+break.
    # Because `enqueued` prevents pushing any package key more than once, each
    # iteration pops a distinct key. The total number of distinct keys is
    # bounded by initial keys + all distinct dep keys referenced by lock
    # packages and annotations.
    extra_refs = 0
    for pkg in lock_model_packages.values():
        extra_refs += len(pkg.get("dependencies", []))
    for ann in annotations.values():
        extra_refs += len(ann.extra_dependencies) + len(ann.extra_build_tools)
    max_iters = len(work) + extra_refs + 1

    for _ in range(max_iters):
        if len(work) == 0:
            break
        next_package_key = work.pop()
        if next_package_key in packages_by_package_key:
            continue

        raw_pkg = lock_model_packages.get(next_package_key) or synthesized_packages.get(next_package_key)
        if not raw_pkg:
            raw_pkg = _synthesize_extra_package(
                next_package_key,
                lock_model_packages,
                synthesized_packages,
            )

        ann = annotations.pop(next_package_key, None)
        entry = _create_package_resolver(
            next_package_key,
            raw_pkg,
            ann,
            context,
        )
        packages_by_package_key[next_package_key] = entry
        for dep_key in entry.all_dependency_keys:
            if dep_key not in enqueued:
                enqueued[dep_key] = True
                work.append(dep_key)

    if len(work) > 0:
        fail("Package resolution exceeded max iterations. Remaining work: {}".format(work))

    for key in wildcard_only_keys.keys():
        annotations.pop(key, None)

    if annotations:
        fail("Annotations specified for packages that are not part of the locked set: {}".format(
            ", ".join(sorted(annotations.keys())),
        ))

    return packages_by_package_key

def _compute_cycle_groups(resolved_packages_dict):
    """Detect strongly connected components on resolved marker_dependencies."""
    graph = {}
    for pkg_key, pkg in resolved_packages_dict.items():
        deps = []
        seen = {}
        for md in pkg.get("marker_dependencies", []):
            dep_key = md["key"]
            if dep_key in resolved_packages_dict and dep_key not in seen:
                seen[dep_key] = True
                deps.append(dep_key)
        graph[pkg_key] = deps

    index_counter = 0
    indices = {}
    lowlink = {}
    on_stack = {}
    stack = []
    sccs = []

    # Starlark has no while loops, so we simulate one with for+range+break.
    # Each iteration either advances an edge index or pops a finished node,
    # so the maximum iterations per DFS traversal is V + E.
    num_edges = 0
    for deps in graph.values():
        num_edges += len(deps)
    max_iters = 2 * len(graph) + num_edges

    for root in graph.keys():
        if root in indices:
            continue

        work_stack = [[root, graph.get(root, []), 0]]
        indices[root] = index_counter
        lowlink[root] = index_counter
        index_counter += 1
        stack.append(root)
        on_stack[root] = True

        for _ in range(max_iters):
            if len(work_stack) == 0:
                break
            frame = work_stack[-1]
            v = frame[0]
            neighbors = frame[1]
            idx = frame[2]

            if idx < len(neighbors):
                w = neighbors[idx]
                frame[2] = idx + 1

                if w not in indices:
                    indices[w] = index_counter
                    lowlink[w] = index_counter
                    index_counter += 1
                    stack.append(w)
                    on_stack[w] = True
                    work_stack.append([w, graph.get(w, []), 0])
                elif w in on_stack:
                    lowlink[v] = min(lowlink[v], indices[w])
                continue

            if lowlink[v] == indices[v]:
                scc = []

                # We also need to simulate this while True loop
                # It runs at most len(stack) times.
                for _ in range(len(stack) + 1):
                    w = stack.pop()
                    on_stack.pop(w)
                    scc.append(w)
                    if w == v:
                        break
                sccs.append(scc)

            work_stack.pop()
            if len(work_stack) > 0:
                parent = work_stack[-1][0]
                lowlink[parent] = min(lowlink[parent], lowlink[v])

        if len(work_stack) > 0:
            fail("DFS traversal for SCC exceeded max iterations. Remaining stack: {}".format(work_stack))

    cycle_groups = {}
    for scc in sccs:
        if len(scc) <= 1:
            continue
        members = sorted(scc)
        h = hash("\n".join(members))
        group_name = "group_%x" % (h & 0xffffffff)
        cycle_groups[group_name] = members

    return cycle_groups

def _compute_reachable_keys(pins, packages_by_package_key, extra_roots = None):
    """Compute the set of package keys transitively reachable from pins."""
    work = []
    for pin_val in pins.values():
        work.extend(pin_target_keys(pin_val))
    if extra_roots and work:
        work.extend(extra_roots)

    num_edges = 0
    for entry in packages_by_package_key.values():
        num_edges += len(entry.all_dependency_keys)

    max_iters = len(work) + num_edges + len(packages_by_package_key)

    reachable = {}
    for _ in range(max_iters):
        if not work:
            break
        key = work.pop()
        if key in reachable:
            continue
        reachable[key] = True
        entry = packages_by_package_key.get(key)
        if entry:
            work.extend(entry.all_dependency_keys)

    if len(work) > 0:
        fail("Reachable keys traversal exceeded max iterations. Remaining work: {}".format(work))

    return reachable

def _add_ungated_fallbacks(pins):
    """Add a fallback rule to pins whose rules are all conflict-variant gated.

    The `<ws>__build` repo serves sdist builds from every repo of the workspace, so a tool
    that the lock only pins under one variant (e.g. a direct dependency of one of two
    conflicting projects) must still resolve when another variant, or none, is selected.
    The fallback is the pin's single version, or its highest one.
    """
    for pin_name, pin in pins.items():
        if type(pin) != "list" or not pin:
            continue
        if any([not r.get("variant") and not has_variant_token(r.get("marker", "")) for r in pin]):
            continue
        keys = pin_target_keys(pin)
        if not keys:
            continue
        if len(keys) == 1:
            fallback = keys[0]
        else:
            versioned = [(pypackaging.version.parse(parse_package_key(k).version).key, k) for k in keys]
            fallback = sorted(versioned)[-1][1]
        pins[pin_name] = normalize_pin_rules(pin + [{"target": fallback, "fallback": True}])

def _parse_local_wheels(local_wheels):
    """Parse a `{filename: label}` dict into `{name@version: {filename: label}}`."""
    local_wheels = local_wheels or {}
    if type(local_wheels) != "dict":
        fail("local_wheels must be a dict (filename -> label), got {}".format(type(local_wheels)))
    local_wheels_by_pkg = {}
    for filename, label in local_wheels.items():
        parsed = pypackaging.utils.parse_wheel_filename(filename)
        name = parsed.name
        version = pypackaging.version.to_string(parsed.version)
        pkg_key = "{}@{}".format(name, version)
        if pkg_key not in local_wheels_by_pkg:
            local_wheels_by_pkg[pkg_key] = {}
        local_wheels_by_pkg[pkg_key][filename] = label
    return local_wheels_by_pkg

def _apply_wheel_rules(packages_by_key, pkg_index, wheel_rules, wheel_rule_matches = None):
    """Apply `<fmt>.wheel` rules (and desugared `post_install_patches`) to resolved packages."""
    for rule in wheel_rules or []:
        pkg_spec = rule["package"]
        if parse_package_key(pkg_spec).extra:
            fail("wheel '{}' cannot specify an extra; target the base package instead".format(pkg_spec))

        source = rule.get("source", "")
        match_glob = rule.get("match", "*")
        if not match_glob:
            fail("wheel '{}': 'match' must be non-empty".format(pkg_spec))

        rule_desc = rule.get("origin") or 'wheel "{}"'.format(pkg_spec)
        rule_id = rule.get("id", "")
        allow_missing = rule.get("allow_missing_package", False)
        allow_zero = rule.get("allow_zero_match", False)
        patches = rule.get("patches") or []
        exclude_globs = rule.get("exclude_globs") or []
        path_overrides = {attr: list(rule[attr]) for attr in _WHEEL_PATH_ATTRS if rule.get(attr)}

        if allow_missing:
            _, options = _lookup_pkg_keys(pkg_index, pkg_spec)
            if not options:
                continue
            if source and source != "*":
                options = [k for k in options if pkg_index.source_by_key.get(k, "") == source]
                if not options:
                    continue

        resolved_pkg_keys = _resolve_matching_keys(
            pkg_spec,
            pkg_index,
            rule_desc,
            source = source,
            allow_multiple_sources = True,
        )

        compiled_glob = compile_glob(match_glob)
        matched_any_wheel = False
        matched_any_sdist = False
        available_wheels = []

        for pkg_key in resolved_pkg_keys:
            entry = packages_by_key.get(pkg_key)
            if not entry:
                continue
            resolved_pkg = entry.resolved_package
            candidates = resolved_pkg.get("wheel_candidates", [])
            may_build_from_sdist = bool(
                resolved_pkg.get("build_target") or
                (
                    resolved_pkg.get("sdist_file") and
                    has_build_fallback(resolved_pkg) and
                    not any([is_universal_py3_wheel(c["filename"]) for c in candidates])
                ),
            )

            pkg_matched_wheels = 0
            for cand in candidates:
                fn = cand["filename"]
                available_wheels.append(fn)
                if not match_compiled_glob(fn, compiled_glob):
                    continue
                pkg_matched_wheels += 1
                matched_any_wheel = True
                cand_mods = cand.setdefault("wheel_mods", {})
                if patches:
                    _append_unique(cand_mods.setdefault("patches", []), patches)
                if exclude_globs:
                    _append_unique(cand_mods.setdefault("install_exclude_globs", []), exclude_globs)
                for attr_name, val in path_overrides.items():
                    prev = cand_mods.get(attr_name)
                    if prev != None and prev != val:
                        fail("Conflicting '{}' overrides for wheel '{}' of package '{}': {} vs {}".format(
                            attr_name,
                            fn,
                            pkg_key,
                            prev,
                            val,
                        ))
                    cand_mods[attr_name] = list(val)

            if may_build_from_sdist:
                matched_any_sdist = True
                if match_glob != "*" and path_overrides and pkg_matched_wheels == 0 and not allow_zero:
                    fail(
                        ("{} sets {} with non-wildcard match '{}' and matched no prebuilt wheels; " +
                         "path overrides cannot be evaluated conditionally at analysis time for " +
                         "sdist/build_target wheels (use match = '*' or package() instead)").format(
                            rule_desc,
                            ", ".join(sorted(path_overrides.keys())),
                            match_glob,
                        ),
                    )
                sdist_mods = resolved_pkg.setdefault("sdist_wheel_mods", {})
                if patches:
                    sdist_patches = sdist_mods.setdefault("patches", [])
                    existing_pairs = {(sp["match"], sp["patch"]): True for sp in sdist_patches}
                    for p in patches:
                        if ("*", p) in existing_pairs or (match_glob, p) in existing_pairs:
                            continue
                        existing_pairs[(match_glob, p)] = True
                        sdist_patches.append({"match": match_glob, "patch": p})
                if exclude_globs:
                    if match_glob == "*":
                        _append_unique(sdist_mods.setdefault("exclude_globs", []), exclude_globs)
                    else:
                        _append_unique(
                            sdist_mods.setdefault("match_exclude_globs", {}).setdefault(match_glob, []),
                            exclude_globs,
                        )
                if match_glob == "*":
                    for attr_name, val in path_overrides.items():
                        prev = sdist_mods.get(attr_name)
                        if prev != None and prev != val:
                            fail("Conflicting '{}' overrides for sdist/build_target wheel of package '{}': {} vs {}".format(
                                attr_name,
                                pkg_key,
                                prev,
                                val,
                            ))
                        sdist_mods[attr_name] = list(val)
                if not sdist_mods:
                    resolved_pkg.pop("sdist_wheel_mods", None)

        if wheel_rule_matches != None and rule_id:
            stats = wheel_rule_matches.setdefault(rule_id, {
                "matched_packages": False,
                "matched_wheels": False,
                "matched_sdist": False,
                "available_wheels": [],
            })
            stats["matched_packages"] = True
            if matched_any_wheel:
                stats["matched_wheels"] = True
            if matched_any_sdist:
                stats["matched_sdist"] = True
            _append_unique(stats["available_wheels"], available_wheels)

        if not matched_any_wheel and not matched_any_sdist and not allow_zero:
            avail_desc = ", ".join(sorted({w: True for w in available_wheels}.keys())) if available_wheels else "<none>"
            fail("{} with match = '{}' matched no wheels (available wheels: {})".format(
                rule_desc,
                match_glob,
                avail_desc,
            ))

_UNKNOWN_ENV_MARKER_VARS = {
    "dependency_groups": True,
    "extras": True,
    "platform_release": True,
    "platform_version": True,
}

def _compile_environments(environments):
    """Precompute PEP 425 tag priority maps and PEP 508 marker contexts for workspace environments."""
    if not environments:
        return None
    compiled = []
    for env in environments:
        os_name = env["os"]
        cpu = env["cpu"]
        py_raw = env["python_version"]
        impl = env.get("implementation") or "cpython"
        raw_libc = env.get("libc") or ("glibc" if os_name == "linux" else "")
        libc = "" if raw_libc == "none" else raw_libc
        raw_markers = build_marker_environment(
            os_name,
            cpu,
            py_raw,
            implementation_name = impl,
        )
        py_minor = raw_markers["python_version"]
        version_range = (
            pypackaging.specifiers.to_range(pypackaging.specifiers.parse("~=" + py_minor + ".0")) if py_raw.count(".") == 1 else None
        )
        supported = compute_supported_tags(
            sys_platform = raw_markers["sys_platform"],
            platform_machine = raw_markers["platform_machine"],
            python_version = py_minor,
            implementation_name = impl,
            libc = libc,
            glibc_version = env.get("glibc_version") or "",
            musl_version = env.get("musl_version") or "",
            macos_version = env.get("macos_version") or "",
            freethreaded = bool(env.get("freethreaded", False)),
        )
        compiled.append(struct(
            tag_priority = supported.tag_priority,
            raw_markers = raw_markers,
            prepared = prepare_markers(raw_markers),
            version_range = version_range,
            extra_cache = {},
        ))
    return struct(
        envs = compiled,
        eval_cache = {},
        parse_cache = {},
        extra_flag_cache = {},
    )

def _env_marker_context(ce, eff_extra):
    if not eff_extra:
        return ce.prepared
    cached = ce.extra_cache.get(eff_extra)
    if cached != None:
        return cached
    prepared = prepare_markers(with_extra(ce.raw_markers, eff_extra))
    ce.extra_cache[eff_extra] = prepared
    return prepared

def _marker_matches_any_env(marker, extra, env_ctx):
    """Return True if `marker` is not definitely false across every declared environment."""
    if not marker:
        return True
    eff_extra = extra if (extra and marker_uses_extra(marker, cache = env_ctx.extra_flag_cache)) else ""
    ckey = (marker, eff_extra)
    cached = env_ctx.eval_cache.get(ckey)
    if cached != None:
        return cached
    for ce in env_ctx.envs:
        folded = fold_variant_marker(
            marker,
            parse_cache = env_ctx.parse_cache,
            markers_env = _env_marker_context(ce, eff_extra),
            unknown_vars = _UNKNOWN_ENV_MARKER_VARS,
            version_range = ce.version_range,
        )
        if folded != "F":
            env_ctx.eval_cache[ckey] = True
            return True
    env_ctx.eval_cache[ckey] = False
    return False

def _prune_entry_marker_deps(entry, env_ctx):
    """Drop `marker_dependencies` edges (and corresponding `all_dependency_keys`) false on all envs."""
    resolved_pkg = entry.resolved_package
    marker_deps = resolved_pkg.get("marker_dependencies", [])
    if not marker_deps:
        return entry
    pkg_extra = parse_package_key(entry.key).extra
    kept = [
        md
        for md in marker_deps
        if _marker_matches_any_env(md.get("marker", ""), pkg_extra, env_ctx)
    ]
    if len(kept) == len(marker_deps):
        return entry
    resolved_pkg["marker_dependencies"] = kept
    all_deps = []
    seen = {}
    for dep_key in resolved_pkg.get("extra_build_tools", []):
        if dep_key not in seen:
            seen[dep_key] = True
            all_deps.append(dep_key)
    for md in kept:
        dep_key = md["key"]
        if dep_key not in seen:
            seen[dep_key] = True
            all_deps.append(dep_key)
    return struct(
        resolved_package = resolved_pkg,
        all_dependency_keys = all_deps,
        wheel_candidate_files = entry.wheel_candidate_files,
        sdist_file_obj = entry.sdist_file_obj,
        key = entry.key,
    )

def _prune_workspace_environments(packages_by_key, env_ctx):
    """Prune unreachable marker edges, non-winning wheels, and covered sdist fallbacks in place."""
    for pkg_key in sorted(packages_by_key.keys()):
        entry = _prune_entry_marker_deps(packages_by_key[pkg_key], env_ctx)
        packages_by_key[pkg_key] = entry
        resolved_pkg = entry.resolved_package
        if parse_package_key(pkg_key).extra:
            continue
        if resolved_pkg.get("build_mode") == "always" or resolved_pkg.get("build_target"):
            continue
        candidates = resolved_pkg.get("wheel_candidates", [])
        if not candidates:
            continue

        if len(candidates) == 1 and is_universal_py3_wheel(candidates[0]["filename"]):
            all_covered = True
        else:
            parsed_tags = [
                (c["filename"], pypackaging.utils.parse_wheel_filename(c["filename"]).tags)
                for c in candidates
            ]
            winners = {}
            all_covered = True
            for ce in env_ctx.envs:
                matches = pypackaging.tags.select_compatible(ce.tag_priority, parsed_tags)
                if matches:
                    winners[matches[0]] = True
                else:
                    all_covered = False
            if len(winners) != len(candidates):
                resolved_pkg["wheel_candidates"] = [
                    c
                    for c in candidates
                    if c["filename"] in winners
                ]
            if not winners and not has_build_fallback(resolved_pkg):
                resolved_pkg["wheel_unavailable"] = True

        if all_covered and resolved_pkg.get("build_mode") == "auto":
            resolved_pkg["build_mode"] = "never"

def _prune_pin_rules(pin_val, env_ctx):
    """Drop pin rules whose markers are false on all declared environments.

    When all rules are pruned, returns `[]` so the thin repo emits an omitted
    pin (`//:_empty_library` for library targets) without referencing dead
    spokes. When a variant-bearing rule survives alongside pruned rules, pruned
    rules are retained as target-less (`target = ""`) sentinels so
    `pycross_pin_resolver` preserves `_omitted` vs `_unavailable` semantics.
    """
    if type(pin_val) == "string":
        return pin_val
    kept = []
    pruned = []
    for rule in pin_val:
        if _marker_matches_any_env(rule.get("marker", ""), "", env_ctx):
            kept.append(rule)
        else:
            pruned.append(rule)
    if not pruned:
        return pin_val
    if not kept:
        return []
    has_variant_kept = any([
        bool(r.get("variant")) or has_variant_token(r.get("marker", ""))
        for r in kept
    ])
    if has_variant_kept:
        for rule in pruned:
            sentinel = dict(rule)
            sentinel["target"] = ""
            kept.append(sentinel)
    return normalize_pin_rules(kept)

def _prepare_workspace_base(
        lock_model_packages,
        local_wheels_by_pkg,
        annotations_data,
        wheel_rules = None,
        wheel_rule_matches = None,
        env_ctx = None):
    """Resolve base packages, remote files, annotations, wheel rules, and cycles once per workspace.

    Leaves `lock_model_packages` unmodified so it can be shared across members.
    """
    pkg_index = _build_pkg_index(lock_model_packages)
    locked_versions_by_simple_name = pkg_index.locked_versions_by_simple_name

    # Warn about local wheels that don't match locked packages.
    for pkg_key, filenames in local_wheels_by_pkg.items():
        parts = parse_package_key(pkg_key)
        name = parts.name
        version = parts.version

        if name not in locked_versions_by_simple_name:
            for filename in filenames.keys():
                # buildifier: disable=print
                print("WARNING: Local wheel {} does not match any package in the lock file.".format(filename))
        elif version not in locked_versions_by_simple_name[name]:
            for filename in filenames.keys():
                # buildifier: disable=print
                print("WARNING: Local wheel {} matches package {} but version {} does not match locked versions: {}.".format(
                    filename,
                    name,
                    version,
                    locked_versions_by_simple_name[name],
                ))

    annotations = {}
    wildcard_only_keys = {}
    if annotations_data:
        annotations, wildcard_only_keys = _collect_package_annotations(
            annotations_data,
            pkg_index,
        )

    base_context = struct(
        local_wheels = local_wheels_by_pkg,
    )
    packages_by_key = _resolve_base_packages(
        lock_model_packages,
        base_context,
        annotations,
        wildcard_only_keys,
    )

    if wheel_rules:
        _apply_wheel_rules(
            packages_by_key,
            pkg_index,
            wheel_rules,
            wheel_rule_matches = wheel_rule_matches,
        )

    if env_ctx != None:
        _prune_workspace_environments(packages_by_key, env_ctx)

    resolved_keys = sorted(packages_by_key.keys())
    repos = {}
    for k in resolved_keys:
        entry = packages_by_key[k]
        if env_ctx != None:
            for cand in entry.resolved_package.get("wheel_candidates", []):
                file_ref = cand.get("file_reference")
                if file_ref and "key" in file_ref and file_ref["key"] in entry.wheel_candidate_files:
                    repos[file_ref["key"]] = entry.wheel_candidate_files[file_ref["key"]]
        else:
            repos.update(entry.wheel_candidate_files)
        if entry.resolved_package["sdist_file"] and entry.sdist_file_obj:
            repos[entry.resolved_package["sdist_file"]["key"]] = entry.sdist_file_obj
    base_remote_files = {k: repos[k] for k in sorted(repos.keys())}

    base_resolved_packages = {k: packages_by_key[k].resolved_package for k in resolved_keys}
    base_cycle_groups = _compute_cycle_groups(base_resolved_packages)
    for group_name, scc in base_cycle_groups.items():
        for pkg_key in scc:
            if pkg_key in base_resolved_packages:
                base_resolved_packages[pkg_key]["cycle_group"] = group_name

    return struct(
        lock_model_packages = lock_model_packages,
        local_wheels_by_pkg = local_wheels_by_pkg,
        packages_by_key = packages_by_key,
        resolved_packages = base_resolved_packages,
        remote_files = base_remote_files,
        cycle_groups = base_cycle_groups,
        env_ctx = env_ctx,
    )

def _resolve_member(
        lock_model_data,
        base,
        include_transitive = False,
        transitive_testonly = False,
        ungated_fallback = False):
    """Resolve one member repo on top of a precomputed workspace base without mutating `base`."""
    env_ctx = getattr(base, "env_ctx", None)
    raw_pins = lock_model_data.get("pins", {})
    pins = {}
    for k, v in raw_pins.items():
        parts = parse_package_key(k)
        name = "{}[{}]".format(parts.name, parts.extra) if parts.extra else parts.name
        normalized_pin = normalize_pin_rules(v) if type(v) == "list" else v
        if env_ctx != None:
            normalized_pin = _prune_pin_rules(normalized_pin, env_ctx)
        pins[name] = normalized_pin

    # Synthesize member-only extra packages referenced by pins and absent from base.
    # Synthesized extras have no remote files and in-degree 0, so they cannot
    # affect `base.remote_files` or `base.cycle_groups`.
    member_work = []
    member_enqueued = {}
    for pin_val in pins.values():
        for pkg_key in pin_target_keys(pin_val):
            if pkg_key not in base.packages_by_key and pkg_key not in member_enqueued:
                member_enqueued[pkg_key] = True
                member_work.append(pkg_key)

    member_extra_entries = {}
    if member_work:
        member_context = struct(
            local_wheels = base.local_wheels_by_pkg,
        )
        member_synthesized = {}
        max_iters = max(1000, len(member_work) + len(base.packages_by_key) + 1)
        for _ in range(max_iters):
            if not member_work:
                break
            next_key = member_work.pop()
            if next_key in base.packages_by_key or next_key in member_extra_entries:
                continue
            raw_pkg = _synthesize_extra_package(
                next_key,
                base.lock_model_packages,
                member_synthesized,
            )
            entry = _create_package_resolver(
                next_key,
                raw_pkg,
                None,
                member_context,
            )
            if env_ctx != None:
                entry = _prune_entry_marker_deps(entry, env_ctx)
            member_extra_entries[next_key] = entry
            for dep_key in entry.all_dependency_keys:
                if dep_key not in base.packages_by_key and dep_key not in member_enqueued:
                    member_enqueued[dep_key] = True
                    member_work.append(dep_key)
        if member_work:
            fail("Package resolution exceeded max iterations. Remaining work: {}".format(member_work))

    if not member_extra_entries:
        resolved_packages_dict = base.resolved_packages
    else:
        all_keys = sorted(list(base.resolved_packages.keys()) + list(member_extra_entries.keys()))
        resolved_packages_dict = {
            k: member_extra_entries[k].resolved_package if k in member_extra_entries else base.resolved_packages[k]
            for k in all_keys
        }

    testonly_pin_names = lock_model_data.get("testonly_pins", [])
    testonly_pins_set = {p: True for p in testonly_pin_names}
    env_packages = lock_model_data.get("env_packages", {})
    if env_ctx != None and env_packages:
        env_packages = {
            k: m
            for k, m in env_packages.items()
            if _marker_matches_any_env(m, "", env_ctx)
        }

    if include_transitive:
        if member_extra_entries:
            packages_by_package_key = dict(base.packages_by_key)
            packages_by_package_key.update(member_extra_entries)
        else:
            packages_by_package_key = base.packages_by_key

        env_roots = sorted(env_packages.keys()) if env_packages else None
        reachable_keys = _compute_reachable_keys(pins, packages_by_package_key, extra_roots = env_roots)

        # With transitive_testonly, a transitive pin is testonly only if it is
        # not reachable from any non-testonly root pin.
        non_testonly_reachable_keys = {}
        if transitive_testonly:
            non_testonly_reachable_keys = _compute_reachable_keys(
                {name: v for name, v in pins.items() if parse_package_key(name).name not in testonly_pins_set},
                packages_by_package_key,
                extra_roots = env_roots,
            )
        resolved_keys_by_name = {}
        for pkg_key, resolved_pkg in resolved_packages_dict.items():
            if pkg_key not in reachable_keys:
                continue
            pkg_name = resolved_pkg["name"]
            base_key = base_package_key(pkg_key)
            if base_key in packages_by_package_key:
                resolved_keys_by_name.setdefault(pkg_name, {})[base_key] = True

        fork_markers = lock_model_data.get("fork_markers", {})
        for package_pin_name, keys_dict in resolved_keys_by_name.items():
            if package_pin_name in pins:
                continue
            fork_rules = []
            seen_markers = {}
            for base_key in sorted(keys_dict.keys()):
                marker = fork_markers.get(base_key, "")
                if marker and marker not in seen_markers:
                    seen_markers[marker] = True
                    fork_rules.append({"target": base_key, "marker": marker})
            if fork_rules and len(fork_rules) == len(keys_dict):
                pin_val = normalize_pin_rules(fork_rules)
                if env_ctx != None:
                    pin_val = _prune_pin_rules(pin_val, env_ctx)
                surviving_keys = pin_target_keys(pin_val)
                if not surviving_keys:
                    continue
                pins[package_pin_name] = pin_val
            else:
                if env_ctx != None:
                    keys_dict = {
                        k: True
                        for k in keys_dict
                        if _marker_matches_any_env(fork_markers.get(k, ""), "", env_ctx)
                    }
                    if not keys_dict:
                        continue
                surviving_keys = keys_dict.keys()
                if len(keys_dict) > 1:
                    version_tuples = [
                        (pypackaging.version.parse(parse_package_key(k).version).key, k)
                        for k in keys_dict.keys()
                    ]
                    chosen_key = sorted(version_tuples)[-1][1]

                    # buildifier: disable=print
                    print("WARNING: Multiple versions of {} found in transitive dependencies. Aliasing to latest: {}".format(package_pin_name, chosen_key))
                else:
                    chosen_key = keys_dict.keys()[0]
                pins[package_pin_name] = chosen_key
            is_testonly = transitive_testonly and not [
                k
                for k in surviving_keys
                if k in non_testonly_reachable_keys
            ]
            if is_testonly and package_pin_name in pins:
                testonly_pins_set[package_pin_name] = True

    if ungated_fallback:
        _add_ungated_fallbacks(pins)

    testonly_pin_names = sorted(testonly_pins_set.keys())

    return struct(
        packages = resolved_packages_dict,
        pins = pins,
        remote_files = base.remote_files,
        cycle_groups = base.cycle_groups,
        variants = lock_model_data.get("variants", []),
        testonly_pins = testonly_pin_names,
        env_packages = env_packages,
    )

def resolve(
        lock_model_data,
        local_wheels = None,
        annotations_data = None,
        include_transitive = False,
        transitive_testonly = False,
        ungated_fallback = False,
        wheel_rules = None,
        wheel_rule_matches = None,
        environments = None):
    """Resolves dependencies from lock model data.

    Args:
        lock_model_data: The lock model data.
        local_wheels: Dictionary of local wheels.
        annotations_data: Annotations data.
        include_transitive: Whether to include transitive dependencies.
        transitive_testonly: Whether to perform reachability analysis to assign testonly status.
        ungated_fallback: Give every pin that only has uv conflict-variant branches an
            unconditional fallback (for the workspace's `<ws>__build` repo: sdist builds
            need their tools whichever variant, if any, is selected).
        wheel_rules: Optional list of per-wheel customization rule dicts.
        wheel_rule_matches: Optional mutable dict populated with per-rule match statistics.
        environments: Optional list of concrete target environment dicts (from
            `<fmt>.environment()`) used to prune non-winning wheels, covered sdist
            fallbacks, and unsatisfiable marker edges/pin rules.

    Returns:
        Struct of resolved lock data.
    """
    local_wheels_by_pkg = _parse_local_wheels(local_wheels)
    env_ctx = _compile_environments(environments)
    base = _prepare_workspace_base(
        lock_model_data.get("packages", {}),
        local_wheels_by_pkg,
        annotations_data,
        wheel_rules = wheel_rules,
        wheel_rule_matches = wheel_rule_matches,
        env_ctx = env_ctx,
    )
    return _resolve_member(
        lock_model_data = lock_model_data,
        base = base,
        include_transitive = include_transitive,
        transitive_testonly = transitive_testonly,
        ungated_fallback = ungated_fallback,
    )

def resolve_workspace(
        member_entries,
        local_wheels = None,
        annotations_data = None,
        shared_packages = False,
        wheel_rules = None,
        wheel_rule_matches = None,
        environments = None):
    """Resolve all member lock models for a workspace, hoisting base work when packages are shared.

    Args:
        member_entries: List of structs with `name`, `lock_model_data`, and
            optional `include_transitive`, `transitive_testonly`, and
            `ungated_fallback` booleans.
        local_wheels: Optional dict mapping wheel filename -> label string.
        annotations_data: Optional workspace annotations dict.
        shared_packages: If True, all members share the same base packages dict
            (`lock_model_data["packages"]`), so package indexing, annotation
            collection, base resolution, and cycle detection run once.
        wheel_rules: Optional list of per-wheel customization rule dicts.
        wheel_rule_matches: Optional mutable dict populated with per-rule match statistics.
        environments: Optional list of concrete target environment dicts (from
            `<fmt>.environment()`) used to prune non-winning wheels, covered sdist
            fallbacks, and unsatisfiable marker edges/pin rules.

    Returns:
        Dict mapping each member's `name` to its resolved lock dict.
    """
    if not member_entries:
        return {}

    local_wheels_by_pkg = _parse_local_wheels(local_wheels)
    env_ctx = _compile_environments(environments)
    shared_base = None
    if shared_packages:
        shared_base = _prepare_workspace_base(
            member_entries[0].lock_model_data.get("packages", {}),
            local_wheels_by_pkg,
            annotations_data,
            wheel_rules = wheel_rules,
            wheel_rule_matches = wheel_rule_matches,
            env_ctx = env_ctx,
        )

    defer_member_wheel_validation = not shared_packages and len(member_entries) > 1 and bool(wheel_rules)
    effective_wheel_rules = wheel_rules
    ws_rule_matches = wheel_rule_matches
    deferred_rules = []
    if defer_member_wheel_validation:
        if ws_rule_matches == None:
            ws_rule_matches = {}
        effective_wheel_rules = []
        for idx, rule in enumerate(wheel_rules):
            relaxed = dict(rule)
            rule_id = relaxed.get("id") or "_ws_rule_{}".format(idx)
            relaxed["id"] = rule_id
            if not rule.get("allow_missing_package", False) or not rule.get("allow_zero_match", False):
                deferred_rules.append(struct(
                    id = rule_id,
                    package = rule["package"],
                    source = rule.get("source", ""),
                    match = rule.get("match", "*"),
                    origin = rule.get("origin") or 'wheel "{}"'.format(rule["package"]),
                    allow_missing_package = rule.get("allow_missing_package", False),
                    allow_zero_match = rule.get("allow_zero_match", False),
                    path_override_attrs = [a for a in _WHEEL_PATH_ATTRS if rule.get(a)],
                ))
            relaxed["allow_missing_package"] = True
            relaxed["allow_zero_match"] = True
            effective_wheel_rules.append(relaxed)

    results = {}
    for entry in member_entries:
        base = shared_base
        if base == None:
            base = _prepare_workspace_base(
                entry.lock_model_data.get("packages", {}),
                local_wheels_by_pkg,
                annotations_data,
                wheel_rules = effective_wheel_rules,
                wheel_rule_matches = ws_rule_matches,
                env_ctx = env_ctx,
            )
        resolved = _resolve_member(
            lock_model_data = entry.lock_model_data,
            base = base,
            include_transitive = getattr(entry, "include_transitive", False),
            transitive_testonly = getattr(entry, "transitive_testonly", False),
            ungated_fallback = getattr(entry, "ungated_fallback", False),
        )
        member_result = {
            "packages": resolved.packages,
            "pins": resolved.pins,
            "remote_files": resolved.remote_files,
            "cycle_groups": resolved.cycle_groups,
            "variants": resolved.variants,
            "testonly_pins": resolved.testonly_pins,
        }
        if resolved.env_packages:
            member_result["env_packages"] = resolved.env_packages
        results[entry.name] = member_result

    for meta in deferred_rules:
        stats = ws_rule_matches.get(meta.id)
        if not stats or not stats.get("matched_packages"):
            if not meta.allow_missing_package:
                if meta.source and meta.source != "*":
                    fail('{} entry "{}" with source "{}" matches no packages'.format(meta.origin, meta.package, meta.source))
                fail('{} entry "{}" matches no packages'.format(meta.origin, meta.package))
        elif not stats.get("matched_wheels") and not stats.get("matched_sdist"):
            if not meta.allow_zero_match:
                avail = sorted({w: True for w in stats.get("available_wheels", [])}.keys())
                fail("{} with match = '{}' matched no wheels (available wheels: {})".format(
                    meta.origin,
                    meta.match,
                    ", ".join(avail) if avail else "<none>",
                ))
        elif meta.path_override_attrs and meta.match != "*" and not stats.get("matched_wheels"):
            if not meta.allow_zero_match:
                fail(
                    ("{} sets {} with non-wildcard match '{}' and matched no prebuilt wheels; " +
                     "path overrides cannot be evaluated conditionally at analysis time for " +
                     "sdist/build_target wheels (use match = '*' or package() instead)").format(
                        meta.origin,
                        ", ".join(meta.path_override_attrs),
                        meta.match,
                    ),
                )

    return results
