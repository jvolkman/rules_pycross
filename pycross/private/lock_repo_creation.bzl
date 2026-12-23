"""Shared repo creation logic for lock extensions.

This module contains the create_repos() function that creates all Bazel repos
(remote files, sdist repos, package repos, thin repos) from resolved lock data.
Used by the per-format lock extensions (uv, pdm, poetry, pylock).
"""

load("@bazel_tools//tools/build_defs/repo:http.bzl", "http_file")
load("@pycross_backends//:package_repo_dispatch.bzl", "PACKAGE_REPO_HOOKS", "PACKAGE_REPO_HOOK_SUBDIRS")
load("@pycross_backends//:registry.bzl", "BACKEND_CONFIGS", "OVERRIDE_FILES")
load("@pypackaging.bzl", "pypackaging")
load("@rules_pycross//pycross/private:override_helpers.bzl", "canonicalize_override_key", "merge_backend_overrides")
load("@rules_pycross//pycross/private:sdist_repo.bzl", "pycross_sdist_repo")
load("//pycross/private:environments.bzl", "env_tag_cache_key", "format_environments")
load(
    "//pycross/private:lock_contract.bzl",
    "PRUNED_SDIST_SENTINEL",
    "PRUNED_WHEEL_SENTINEL",
    "VARIANTS_PACKAGE",
    "VARIANTS_STRING_FLAG_TARGET",
    "build_repo_name",
    "is_extras_proxy",
    "sdist_repo_name",
    "spoke_repo_name",
    "spoke_sdist_deps_target",
    "spoke_sdist_target",
    "state_repo_name",
    "whldir_name",
)
load("//pycross/private:pep508_marker_values.bzl", "resolve_platform_markers")
load("//pycross/private:pypi_file.bzl", "pypi_file")
load("//pycross/private:repo_slots.bzl", "assign_fork_slots")
load("//pycross/private:spoke_hooks.bzl", "is_spoke_hook_backend", "spoke_hook_backend_subdirs")
load("//pycross/private:spoke_repo.bzl", "build_spoke_payloads", "spoke_repo")
load(
    "//pycross/private:state_repo.bzl",
    "merge_workspace_locks",
    "normalize_workspace_variants",
    "slim_member_lock",
    "state_repo",
)
load("//pycross/private:target_platform.bzl", "compute_supported_tags")
load("//pycross/private:thin_package_repo.bzl", "thin_package_repo")
load(
    "//pycross/private:util.bzl",
    "TRUE_FLAG_VALUES",
    "has_resolved_sdist",
    "hex_hash8",
    "parse_flag_arg",
    "parse_package_key",
    "sanitize_name",
    "sdist_builds_disallowed",
    "underscore_name",
)
load("//pycross/private:variant_util.bzl", "split_variant_tokens", "variant_item_qname", "variant_set_suffix")
load("//pycross/private:wheel_file.bzl", "pycross_wheel_file")
load("//pycross/private/lock_render:reset_plan.bzl", "compute_workspace_reset_states", "conflict_pairs")
load(":git_file.bzl", "pycross_git_file")

sdist_builds_disallowed_for_testing = sdist_builds_disallowed

def _normalize_override_name(pkg_name, backend_name, workspace_name):
    """Normalize an override tag name ("*", "name", or "name@version") into its storage key.

    The package name is canonicalized; the version is kept as written and must match
    the locked version string.
    """
    norm = canonicalize_override_key(pkg_name)
    if norm == None:
        fail("{} override '{}' (workspace '{}'): expected a package name, 'name@version', or '*'".format(
            backend_name,
            pkg_name,
            workspace_name,
        ))
    return norm

def _validate_override_packages(override_configs, workspaces, resolved_locks):
    """Fail on backend overrides that name a package (or version) not present in their workspace.

    Workspaces that are not known here are skipped: they may belong to a different
    lock extension (e.g. a pdm workspace when running the uv extension).
    """
    workspace_versions = {}  # workspace_name -> {normalized package name -> {version -> True}}
    for ws_name, ws in workspaces.items():
        names = workspace_versions.setdefault(ws_name, {})
        for repo in ws.repos:
            for key in resolved_locks[repo.name].get("packages", {}):
                parts = parse_package_key(key)
                names.setdefault(pypackaging.utils.canonicalize_name(parts.name), {})[parts.version] = True

    for workspace_name, packages in override_configs.items():
        known_names = workspace_versions.get(workspace_name)
        if known_names == None:
            continue
        for override_key, backends in packages.items():
            if override_key == "*":
                continue
            pkg_name, _, version = override_key.partition("@")
            backend_names = ", ".join(sorted(backends.keys()))
            if pkg_name not in known_names:
                fail("{} override for package '{}' matches no package in workspace '{}'".format(
                    backend_names,
                    override_key,
                    workspace_name,
                ))
            if version and version not in known_names[pkg_name]:
                fail("{} override for '{}' matches no locked version of '{}' in workspace '{}'; available versions: {}".format(
                    backend_names,
                    override_key,
                    pkg_name,
                    workspace_name,
                    ", ".join(sorted(known_names[pkg_name].keys())),
                ))

_ORDERED_WHEEL_MOD_ATTRS = ("patches",)

_SET_WHEEL_MOD_ATTRS = (
    "install_exclude_globs",
    "site_paths",
    "bin_paths",
    "data_paths",
    "include_paths",
)

_WHEEL_MOD_ATTRS = _ORDERED_WHEEL_MOD_ATTRS + _SET_WHEEL_MOD_ATTRS

def _normalize_wheel_mods(wheel_mods):
    """Canonicalize wheel-repo-scoped customizations for deduplication and attr passing.

    Order-sensitive attributes (`patches`) preserve first-occurrence declaration order.
    Set-like attributes (`install_exclude_globs`, `*_paths`) are sorted and deduplicated
    so workspaces specifying identical globs/paths in different orders share one wheel repo.
    """
    if not wheel_mods:
        return None
    normalized = {}
    for attr_name in _ORDERED_WHEEL_MOD_ATTRS:
        val = wheel_mods.get(attr_name)
        if val:
            normalized[attr_name] = list({v: True for v in val}.keys())
    for attr_name in _SET_WHEEL_MOD_ATTRS:
        val = wheel_mods.get(attr_name)
        if val:
            normalized[attr_name] = sorted({v: True for v in val}.keys())
    return normalized if normalized else None

def _effective_wheel_mods(pkg, cand = None):
    """Merge package-level wheel defaults with per-candidate `wheel_mods` from `<fmt>.wheel`."""
    cand_mods = cand.get("wheel_mods") if cand else None
    mods = {}
    if cand_mods and cand_mods.get("patches"):
        mods["patches"] = cand_mods["patches"]

    excludes = list(pkg.get("install_exclude_globs") or [])
    if cand_mods and cand_mods.get("install_exclude_globs"):
        excludes.extend(cand_mods["install_exclude_globs"])
    if excludes:
        mods["install_exclude_globs"] = excludes

    for attr_name in ("site_paths", "bin_paths", "data_paths", "include_paths"):
        val = (cand_mods.get(attr_name) if cand_mods else None) or pkg.get(attr_name)
        if val:
            mods[attr_name] = val

    return _normalize_wheel_mods(mods)

def _wheel_mods_key(wheel_mods):
    """Return a hashable tuple key for `wheel_mods`, or None when empty."""
    norm = _normalize_wheel_mods(wheel_mods)
    if not norm:
        return None
    return tuple([(attr_name, tuple(norm[attr_name])) for attr_name in _WHEEL_MOD_ATTRS if attr_name in norm])

def _wheel_repo_pkg_name(filename):
    """Extract the sanitized canonical package name prefix from a wheel filename."""
    stem = filename[:-4] if filename.endswith(".whl") else filename
    return sanitize_name(underscore_name(stem.split("-")[0]))

def _wheel_repo_name(filename, digest):
    """Return a compact wheel repository name `w_<pkg>_<digest>` (or `w_<digest>`)."""
    pkg = _wheel_repo_pkg_name(filename)
    return "w_{}_{}".format(pkg, digest) if pkg else "w_{}".format(digest)

def _remote_file_dedup_key(key, file, index_tuple, wheel_mods = None):
    """Return the cross-workspace deduplication key for a remote file.

    Filename-only entries (no explicit `urls` and no per-package `index`) resolve
    against the workspace's `pypi_indexes`, so different index lists must not
    deduplicate to the same remote file repository across workspaces. Wheel
    customizations (`install_exclude_globs`, `*_paths`, etc.) are also folded
    into the key so workspaces with identical customizations share one repo
    while differing workspaces remain isolated.
    """
    eff_indexes = () if (file.get("urls") or file.get("index") or not index_tuple) else index_tuple
    mods_key = _wheel_mods_key(wheel_mods)
    if mods_key == None:
        return (key, eff_indexes)
    return (key, eff_indexes, mods_key)

def _remote_file_repo_name(key, file, indexes, wheel_mods = None):
    """Return the Bazel repository name for a remote file.

    Wheel repos host installed `site-packages` on `sys.path`, so keep their names
    compact (`w_<pkg>_<hash8>`) rather than embedding full wheel filenames and
    platform tags, which bloat `PYTHONPATH` and Windows paths.
    """
    if file["name"].endswith(".whl"):
        eff_indexes = () if (file.get("urls") or file.get("index") or not indexes) else tuple(indexes)
        norm_mods = _normalize_wheel_mods(wheel_mods)
        digest = hex_hash8(json.encode({
            "k": key,
            "i": list(eff_indexes),
            "m": norm_mods,
        }))
        return _wheel_repo_name(file["name"], digest)

    base_repo = "pypi_{}".format(sanitize_name(key.replace("/", "_")))
    if not (file.get("urls") or file.get("index") or not indexes):
        idx_hash = "%x" % (hash("|".join(indexes)) & 0xffffffff)
        base_repo = "{}_idx_{}".format(base_repo, idx_hash)
    return base_repo

def _remote_file_dedup_key_and_repo_name(key, file, indexes, wheel_mods = None):
    """Return (dedup_key, repo_name) for a remote file."""
    return (
        _remote_file_dedup_key(key, file, tuple(indexes), wheel_mods = wheel_mods),
        _remote_file_repo_name(key, file, indexes, wheel_mods = wheel_mods),
    )

def _local_wheel_dedup_key_and_repo_name(label, filename, wheel_mods = None):
    """Return (dedup_key, repo_name) for a local wheel file."""
    mods_key = _wheel_mods_key(wheel_mods)
    dedup_key = ("local", label, mods_key) if mods_key != None else ("local", label)
    norm_mods = _normalize_wheel_mods(wheel_mods)
    digest = hex_hash8(json.encode({
        "l": label,
        "m": norm_mods,
    }))
    return (dedup_key, _wheel_repo_name(filename, digest))

def _allocate_unique_repo_name(base_name, dedup_key, used_repo_names):
    """Return `base_name`, disambiguating with a deterministic suffix on hash collisions."""
    if base_name not in used_repo_names:
        used_repo_names[base_name] = dedup_key
        return base_name
    for idx in range(1, 1000):
        candidate = "{}_c{}".format(base_name, idx)
        if candidate not in used_repo_names:
            used_repo_names[candidate] = dedup_key
            return candidate
    fail("Failed to allocate unique repository name for {}".format(base_name))

def _create_local_wheel_repo(repo_name, label, filename, wheel_mods = None):
    attrs = dict(
        name = repo_name,
        wheel_file = label,
        filename = filename,
    )
    if wheel_mods:
        attrs.update(wheel_mods)
    pycross_wheel_file(**attrs)
    return "@{}//:wheel".format(repo_name)

def _create_remote_file_repo(remote_file_repo, file, indexes, wheel_mods = None):
    is_wheel = file["name"].endswith(".whl")
    remote_file_label = (
        "@{}//:wheel".format(remote_file_repo) if is_wheel else "@{}//file:{}".format(remote_file_repo, file["name"])
    )

    urls = file.get("urls", [])
    if urls:
        if is_wheel:
            wheel_attrs = dict(
                name = remote_file_repo,
                urls = urls,
                sha256 = file["sha256"],
                filename = file["name"],
            )
            if wheel_mods:
                wheel_attrs.update(wheel_mods)
            pycross_wheel_file(**wheel_attrs)
        elif urls[0].startswith("git+"):
            pycross_git_file(
                name = remote_file_repo,
                url = urls[0],
                filename = file["name"],
            )
        elif file["sha256"]:
            http_file(
                name = remote_file_repo,
                urls = urls,
                sha256 = file["sha256"],
                downloaded_file_path = file["name"],
            )
        else:
            pypi_file(
                name = remote_file_repo,
                urls = urls,
                filename = file["name"],
                sha256 = "",
            )
        return remote_file_label

    pypi_file_attrs = dict(
        name = remote_file_repo,
        package_name = file["package_name"],
        filename = file["name"],
        sha256 = file["sha256"],
    )

    # A per-package index recorded in the lock takes priority over
    # the workspace's pypi_indexes.
    if file.get("index"):
        pypi_file_attrs["indexes"] = [file["index"]]
    elif indexes:
        pypi_file_attrs["indexes"] = indexes
    if is_wheel:
        if wheel_mods:
            pypi_file_attrs.update(wheel_mods)
        pycross_wheel_file(**pypi_file_attrs)
    else:
        pypi_file(**pypi_file_attrs)
    return remote_file_label

def _variants_flag_ref(label):
    """Return (repo name, flag) if label is a generated repo's `//_variants` or `//_variants:<flag>`, else None."""
    repo, sep, target = label.partition("//")
    if not sep:
        return None
    if target == VARIANTS_PACKAGE:
        flag = VARIANTS_STRING_FLAG_TARGET
    elif target.startswith(VARIANTS_PACKAGE + ":"):
        flag = target[len(VARIANTS_PACKAGE) + 1:]
    else:
        return None
    if repo.startswith("@@"):
        # Canonical name, e.g. `@@rules_pycross++uv+lock_all`: the repo name follows the last `+`.
        repo = repo[2:].rpartition("+")[2]
    elif repo.startswith("@"):
        repo = repo[1:]
    else:
        return None
    return (repo, flag)

def _compute_variant_pins(member, flags, settings, resolved_locks):
    """Compute the variants a repo's `flags`/`settings` select, for its transition's `p:<set>` entry in `@<ws>__state//:_state`.

    Args:
        member: The repo name.
        flags: The repo's flags (`--<label>[=<value>]` strings).
        settings: The repo's settings ({label: value}).
        resolved_locks: {repo name: resolved lock dict} for all repos of the workspace.

    Returns:
        {conflict set suffix: qualified name}.
    """

    # Last value wins per flag, across shorthand (`@repo//_variants`), explicit
    # (`@repo//_variants:_variants`), and canonical (`@@...`) spellings.
    values = {}  # (repo_name, flag_name) -> (label, value)
    for f in flags:
        parsed = parse_flag_arg(f)
        ref = _variants_flag_ref(parsed.label)
        if ref and ref[0] in resolved_locks:
            values[ref] = (parsed.label, parsed.value)
    for label, value in settings.items():
        ref = _variants_flag_ref(label)
        if ref and ref[0] in resolved_locks:
            values[ref] = (label, value)

    # repo -> {flag: [(set suffix, qname)]}, built lazily per referenced repo.
    index = {}
    selected = {}  # set suffix -> {qname: True}
    for (repo_name, flag_name), (label, value) in sorted(values.items()):
        if flag_name == VARIANTS_STRING_FLAG_TARGET:
            tokens = split_variant_tokens(value)
            if not tokens:
                continue
        else:
            if value not in TRUE_FLAG_VALUES:
                continue
            tokens = [flag_name]

        if repo_name not in index:
            repo_index = {}
            for variant_set in resolved_locks[repo_name].get("variants", []):
                qnames = [variant_item_qname(item) for item in variant_set["items"]]
                set_suffix = variant_set_suffix(qnames)
                for item in variant_set["items"]:
                    for flag in item.get("flags", []):
                        repo_index.setdefault(flag, []).append((set_suffix, variant_item_qname(item)))
            index[repo_name] = repo_index

        repo_index = index[repo_name]
        for token in tokens:
            if flag_name == VARIANTS_STRING_FLAG_TARGET and token not in repo_index:
                if repo_index:
                    detail = "expected one of: " + ", ".join(sorted(repo_index.keys()))
                else:
                    detail = "@{} has no variants".format(repo_name)
                fail("repo '{}': {} selects unknown variant '{}' ({})".format(
                    member,
                    label,
                    token,
                    detail,
                ))
            for set_suffix, qname in repo_index.get(token, []):
                selected.setdefault(set_suffix, {})[qname] = True

    pins = {}
    for set_suffix, qnames in selected.items():
        if len(qnames) > 1:
            fail("repo '{}': its flags/settings select conflicting variants {}. Select one of them.".format(
                member,
                " and ".join(sorted(qnames.keys())),
            ))
        pins[set_suffix] = qnames.keys()[0]
    return pins

# Visible for testing
compute_variant_pins_for_testing = _compute_variant_pins

def _known_packages_from_lock(resolved_lock):
    """Return sorted unique canonical package names pinned in a resolved lock.

    Using sorted deduplicated pin names (rather than raw versioned `packages` keys)
    keeps `pycross_sdist_repo.known_packages` invariant across version bumps, extra
    additions, and dict ordering changes, and matches the targets actually present
    in the thin build-tools repo. Note that adding or removing a pin in the build-tools
    repo (including any package in `<ws>__build`) still changes this list.
    """
    return sorted({
        pypackaging.utils.canonicalize_name(parse_package_key(pin_name).name): True
        for pin_name in resolved_lock.get("pins", {})
    }.keys())

def _extra_build_tool_names(extra_build_tools):
    """Return sorted unique canonical package names from resolved `extra_build_tools` keys.

    Stripping versions prevents unrelated tool version bumps from invalidating
    `pycross_sdist_repo` (which only uses the package name to construct `@<thin_repo>//<pkg>:pkg`).
    """
    return sorted({
        pypackaging.utils.canonicalize_name(parse_package_key(key).name): True
        for key in extra_build_tools
    }.keys())

def _filter_package_repo_overrides(ws_overrides, package_repo_hooks):
    """Retain only override entries whose backend has a registered package_repo hook."""
    if not ws_overrides or not package_repo_hooks:
        return {}
    filtered = {}
    for pkg_spec in sorted(ws_overrides.keys()):
        backends = ws_overrides[pkg_spec]
        kept = {
            backend_name: backends[backend_name]
            for backend_name in sorted(backends.keys())
            if backend_name in package_repo_hooks
        }
        if kept:
            filtered[pkg_spec] = kept
    return filtered

def _filter_spoke_overrides(ws_overrides, spoke_hooks, canon_name):
    """Retain only spoke-hook overrides matching `canon_name`, `canon_name@*`, or `*`."""
    if not ws_overrides or not spoke_hooks:
        return {}
    prefix = canon_name + "@"
    filtered = {}
    for pkg_spec in sorted(ws_overrides.keys()):
        if pkg_spec != "*" and pkg_spec != canon_name and not pkg_spec.startswith(prefix):
            continue
        backends = ws_overrides[pkg_spec]
        kept = {
            backend_name: backends[backend_name]
            for backend_name in sorted(backends.keys())
            if backend_name in spoke_hooks
        }
        if kept:
            filtered[pkg_spec] = kept
    return filtered

def _fallback_hook_packages_info(
        workspace_name,
        merged_packages,
        fork_slots,
        fallback_overrides,
        merged_repo_map = None):
    """Build JSON-serializable `packages_info` for fallback hooks with empty subdir.

    Restricts entries to packages matched by `fallback_overrides` so bumping an
    unrelated package version leaves `@<ws>__state` inputs unchanged.
    """
    if not fallback_overrides:
        return {}
    packages_info = {}
    for pkg_key in sorted(merged_packages.keys()):
        parts = parse_package_key(pkg_key)
        if parts.extra:
            continue
        norm_name = pypackaging.utils.canonicalize_name(parts.name)
        if not merge_backend_overrides(fallback_overrides, norm_name, parts.version):
            continue
        has_sdist = has_resolved_sdist(merged_packages[pkg_key], merged_repo_map)
        entry = {
            "version": parts.version,
            "package_key": pkg_key,
            "has_sdist": has_sdist,
        }
        if has_sdist:
            entry["sdist_label"] = "@{}//:{}".format(
                spoke_repo_name(workspace_name, parts.name),
                spoke_sdist_target(fork_slots.get(pkg_key, "")),
            )
        packages_info.setdefault(norm_name, {"versions": []})["versions"].append(entry)
    return packages_info

def _env_tag_priority(env_dict, cache):
    key = env_tag_cache_key(env_dict)
    cached = cache.get(key)
    if cached != None:
        return cached
    plat = resolve_platform_markers(env_dict["os"], env_dict["cpu"])
    ranks = compute_supported_tags(
        sys_platform = plat.sys_platform,
        platform_machine = plat.platform_machine,
        python_version = env_dict["python_version"],
        implementation_name = env_dict["implementation"],
        libc = env_dict["libc"],
        glibc_version = env_dict["glibc_version"],
        musl_version = env_dict["musl_version"],
        macos_version = env_dict["macos_version"],
        freethreaded = env_dict["freethreaded"],
    ).tag_priority
    cache[key] = ranks
    return ranks

def _plan_environment_artifacts(merged_packages, merged_remote_files, environments, tag_cache = None):
    """Select winning wheels and covered sdists for a filtered workspace.

    Args:
        merged_packages: Dict of `pkg_key -> merged package dict`.
        merged_remote_files: Dict of `remote_file_key -> remote file dict`.
        environments: Non-empty sequence of concrete environment dicts, or None.
        tag_cache: Optional mutable dict caching `env_tag_cache_key -> tag_priority`.

    Returns:
        None when `environments` is empty or None; otherwise a struct with
        `kept_wheels` (`{(pkg_key, filename): True}`) and `pruned_sdist_pkgs`
        (`{pkg_key: True}`).
    """
    if not environments:
        return None
    cache = tag_cache if tag_cache != None else {}
    env_ranks = [_env_tag_priority(env_dict, cache) for env_dict in environments]
    kept_wheels = {}
    pruned_sdist_pkgs = {}

    for pkg_key, pkg in sorted(merged_packages.items()):
        if is_extras_proxy(pkg_key, pkg):
            continue
        candidates = pkg.get("wheel_candidates", [])
        resolvable = {}
        tagged = []
        for cand in candidates:
            filename = cand["filename"]
            file_ref = cand.get("file_reference", {})
            if "label" in file_ref or file_ref.get("key") in merged_remote_files:
                resolvable[filename] = True
            tagged.append((filename, pypackaging.utils.parse_wheel_filename(filename).tags))

        all_covered = True
        for ranks in env_ranks:
            matches = pypackaging.tags.select_compatible(ranks, tagged) if tagged else []
            best = matches[0] if matches else None
            if best != None and best in resolvable:
                kept_wheels[(pkg_key, best)] = True
            else:
                all_covered = False

        if all_covered and not pkg.get("build_target") and pkg.get("build_mode") != "always":
            pruned_sdist_pkgs[pkg_key] = True

    return struct(
        kept_wheels = kept_wheels,
        pruned_sdist_pkgs = pruned_sdist_pkgs,
    )

def _resolve_sdist_build_tools_repo(pkg_key, pkg, workspace_name, known_packages_by_repo):
    if pkg.get("build_tools_repo") and pkg["build_tools_repo"] not in known_packages_by_repo:
        fail("Package '{}' sets build_tools_repo = '{}', which is not a repo created by this extension. Known repos: {}".format(
            pkg_key,
            pkg["build_tools_repo"],
            ", ".join(sorted(known_packages_by_repo.keys())),
        ))
    return pkg.get("build_tools_repo") or build_repo_name(workspace_name)

def create_repos(
        module_ctx,
        workspaces,
        resolved_locks,
        workspace_environments = None,
        workspace_is_root = None):
    """Create all Bazel repos from resolved lock data.

    Args:
        module_ctx: The module_ctx or similar context object (needs .path(), .read()).
        workspaces: Dict of workspace_name -> `struct(name, pypi_indexes, repos)` from `process_workspaces()`.
        resolved_locks: Dict of repo_name -> resolved lock dict.
        workspace_environments: Optional dict of `workspace_name -> list[env_dict] | None`.
            When non-empty for a workspace, non-winning remote wheels and covered
            `pycross_sdist_repo` builds are replaced with per-spoke analysis-time
            sentinel targets instead of creating repositories. Raw non-wheel archive
            repositories remain declared so explicit `:sdist` targets keep working.
        workspace_is_root: Optional dict of `workspace_name -> bool` indicating whether
            each workspace was declared in the root module (defaults to `True`).

    Returns:
        None. Creates repos as a side effect.
    """

    all_remote_files = {}
    used_remote_file_repos = {}
    env_tag_cache = {}
    for ws_name, ws in workspaces.items():
        used_remote_file_repos[ws_name] = None
        used_remote_file_repos[state_repo_name(ws_name)] = None
        for repo in ws.repos:
            used_remote_file_repos[repo.name] = None

    # Build per-workspace, per-package override configs from registered override files.
    override_configs = {}
    for f in OVERRIDE_FILES:
        data = json.decode(module_ctx.read(f))
        for key, packages in data.items():
            for pkg_name, entry in packages.items():
                backend_name = entry.get("build_backend", "")
                backend_attrs = entry.get("backend_attrs", {})
                norm_pkg = _normalize_override_name(pkg_name, backend_name, key)
                override_configs.setdefault(key, {}).setdefault(norm_pkg, {})[backend_name] = backend_attrs

    backend_names = sorted(BACKEND_CONFIGS.keys())

    known_packages_by_repo = {
        repo.name: _known_packages_from_lock(resolved_locks[repo.name])
        for ws in workspaces.values()
        for repo in ws.repos
    }

    _validate_override_packages(override_configs, workspaces, resolved_locks)

    spoke_hooks = {
        b: True
        for b in PACKAGE_REPO_HOOKS
        if is_spoke_hook_backend(b)
    }
    fallback_hooks = {
        b: True
        for b in PACKAGE_REPO_HOOKS
        if b not in spoke_hooks
    }
    hook_backend_subdirs = spoke_hook_backend_subdirs(PACKAGE_REPO_HOOKS, PACKAGE_REPO_HOOK_SUBDIRS)

    for workspace_name, ws in workspaces.items():
        ws_state_repo = state_repo_name(workspace_name)
        indexes = ws.pypi_indexes
        index_tuple = tuple(indexes)
        merged_repo_map = {}
        merged_remote_files = {}
        wheel_target_map = {}

        skip_variant_members = [repo.name for repo in ws.repos if repo.is_auto_build_repo]
        merged_lock = merge_workspace_locks(
            [(repo.name, resolved_locks[repo.name]) for repo in ws.repos],
            skip_variant_members = skip_variant_members,
        )
        merged_packages = merged_lock["packages"]

        # Collect remote files across workspace members; create non-wheel repos
        # (sdists, git archives) upfront so explicit `:sdist` targets stay live,
        # and defer wheel repos to the package loop below so wheel customizations
        # fold into the dedup key.
        for repo in ws.repos:
            resolved_lock = resolved_locks[repo.name]
            for key, file in resolved_lock.get("remote_files", {}).items():
                if key in merged_remote_files:
                    continue
                merged_remote_files[key] = file
                if not file["name"].endswith(".whl"):
                    dedup_key = _remote_file_dedup_key(key, file, index_tuple)
                    if dedup_key not in all_remote_files:
                        remote_file_repo = _allocate_unique_repo_name(
                            _remote_file_repo_name(key, file, indexes),
                            dedup_key,
                            used_remote_file_repos,
                        )
                        all_remote_files[dedup_key] = _create_remote_file_repo(remote_file_repo, file, indexes)
                    merged_repo_map[key] = all_remote_files[dedup_key]

        ws_environments = workspace_environments.get(workspace_name) if workspace_environments else None
        env_plan = _plan_environment_artifacts(
            merged_packages,
            merged_remote_files,
            ws_environments,
            env_tag_cache,
        )

        # Instantiate deduplicated pycross_wheel_file repos for all wheel
        # candidates (both remote wheels and local_wheels), folding wheel-scoped
        # customizations into the dedup key.
        for pkg_key, pkg in sorted(merged_packages.items()):
            for cand in pkg.get("wheel_candidates", []):
                wheel_mods = _effective_wheel_mods(pkg, cand)
                filename = cand["filename"]
                file_ref = cand.get("file_reference", {})
                if "label" in file_ref:
                    local_label = file_ref["label"]
                    dedup_key, repo_name = _local_wheel_dedup_key_and_repo_name(
                        local_label,
                        filename,
                        wheel_mods = wheel_mods,
                    )
                    if dedup_key not in all_remote_files:
                        unique_repo = _allocate_unique_repo_name(
                            repo_name,
                            dedup_key,
                            used_remote_file_repos,
                        )
                        all_remote_files[dedup_key] = _create_local_wheel_repo(
                            unique_repo,
                            local_label,
                            filename,
                            wheel_mods = wheel_mods,
                        )
                    wheel_target_map[(pkg_key, filename)] = all_remote_files[dedup_key]
                elif "key" in file_ref and file_ref["key"] in merged_remote_files:
                    key = file_ref["key"]
                    if env_plan != None and (pkg_key, filename) not in env_plan.kept_wheels:
                        wheel_target_map[(pkg_key, filename)] = PRUNED_WHEEL_SENTINEL
                        merged_repo_map.setdefault(key, PRUNED_WHEEL_SENTINEL)
                        continue
                    file = merged_remote_files[key]
                    dedup_key, repo_name = _remote_file_dedup_key_and_repo_name(
                        key,
                        file,
                        indexes,
                        wheel_mods = wheel_mods,
                    )
                    if dedup_key not in all_remote_files:
                        unique_repo = _allocate_unique_repo_name(
                            repo_name,
                            dedup_key,
                            used_remote_file_repos,
                        )
                        all_remote_files[dedup_key] = _create_remote_file_repo(
                            unique_repo,
                            file,
                            indexes,
                            wheel_mods = wheel_mods,
                        )
                    wheel_target_map[(pkg_key, filename)] = all_remote_files[dedup_key]
                    if merged_repo_map.get(key) in (None, PRUNED_WHEEL_SENTINEL):
                        merged_repo_map[key] = all_remote_files[dedup_key]

        # Assign deterministic version-free fork slots for spoke target labels.
        fork_slots = assign_fork_slots(merged_packages)

        # Instantiate sdist repos once per workspace package requiring source builds.
        sdist_repo_map = {}
        used_sdist_repos = {}
        sdist_build_repos = {}  # thin_repo name -> True (repos referenced by sdist builds)
        default_known_packages = known_packages_by_repo[ws.repos[0].name] if ws.repos else []
        for pkg_key, pkg in sorted(merged_packages.items()):
            if is_extras_proxy(pkg_key, pkg) or pkg.get("build_target") or sdist_builds_disallowed(pkg):
                continue

            sdist_file = pkg.get("sdist_file")
            if not sdist_file:
                continue

            # Validate build_tools_repo and record it before skipping covered
            # sdists so misspelled repo names still fail and custom tools repos
            # keep excluding source builds from their flat `//:_env`.
            thin_repo = _resolve_sdist_build_tools_repo(pkg_key, pkg, workspace_name, known_packages_by_repo)
            sdist_build_repos[thin_repo] = True
            if env_plan != None and pkg_key in env_plan.pruned_sdist_pkgs:
                sdist_repo_map[pkg_key] = PRUNED_SDIST_SENTINEL
                continue

            sdist_file_key = sdist_file["key"]
            sdist_label = merged_repo_map[sdist_file_key]
            slot = fork_slots.get(pkg_key, "")
            pkg_sdist_repo = sdist_repo_name(workspace_name, pkg_key)
            if pkg_sdist_repo in used_sdist_repos:
                pkg_sdist_repo = "{}__{}".format(pkg_sdist_repo, hex_hash8(pkg_key))
            used_sdist_repos[pkg_sdist_repo] = True
            sdist_repo_map[pkg_key] = "@{}//:wheel".format(pkg_sdist_repo)

            parts = parse_package_key(pkg_key)
            sdist_deps = (
                ["@{}//:{}".format(spoke_repo_name(workspace_name, parts.name), spoke_sdist_deps_target(slot, parts.extra))] if pkg.get("marker_dependencies") else []
            )

            pkg_version = parts.version
            sdist_repo_attrs = {
                "name": pkg_sdist_repo,
                "sdist": sdist_label,
                "deps": sdist_deps,
                "known_packages": known_packages_by_repo.get(thin_repo, default_known_packages),
                "thin_repo": thin_repo,
                "whldir_name": whldir_name(pkg_key),
            }
            remote_file = merged_remote_files.get(sdist_file_key, {})
            is_git_sdist = bool(remote_file.get("urls") and remote_file["urls"][0].startswith("git+"))
            if remote_file.get("sha256") and not is_git_sdist:
                sdist_repo_attrs["sdist_sha256"] = remote_file["sha256"]
            if "extra_build_tools" in pkg and pkg["extra_build_tools"] != None:
                sdist_repo_attrs["extra_build_tools"] = _extra_build_tool_names(pkg["extra_build_tools"])

            if pkg.get("source_dir"):
                sdist_repo_attrs["source_dir"] = pkg["source_dir"]

            for attr_name in ("build_backend", "pre_build_patches", "site_hooks"):
                if attr_name in pkg and pkg[attr_name] != None:
                    sdist_repo_attrs[attr_name] = pkg[attr_name]

            pkg_name = pypackaging.utils.canonicalize_name(parts.name)
            if workspace_name in override_configs:
                pkg_overrides = merge_backend_overrides(override_configs[workspace_name], pkg_name, pkg_version)
                if pkg_overrides:
                    sdist_repo_attrs["override_backend_configs"] = json.encode(pkg_overrides)

            pycross_sdist_repo(**sdist_repo_attrs)

        # Workspace-wide state repo (@<ws>__state): variant flags/state, reset.bzl, _backend/.
        ws_overrides = override_configs.get(workspace_name)
        variant_sets = merged_lock.get("variant_sets", [])
        norm_variants = normalize_workspace_variants(variant_sets)
        has_variants = bool(norm_variants.sets_by_suffix)
        state_payload = {}
        for field in ("variant_items", "variant_sets", "member_variant_flags"):
            val = merged_lock.get(field)
            if val:
                state_payload[field] = val
        backend_tool_pkgs = {}
        for bname in backend_names:
            cfg = BACKEND_CONFIGS.get(bname)
            if cfg:
                for tp in cfg.get("tool_packages", []):
                    backend_tool_pkgs[pypackaging.utils.canonicalize_name(tp)] = True
        known_base_packages = sorted({
            pypackaging.utils.canonicalize_name(parse_package_key(k).name): True
            for k in merged_packages.keys()
            if not parse_package_key(k).extra and pypackaging.utils.canonicalize_name(parse_package_key(k).name) in backend_tool_pkgs
        }.keys())
        state_repo_attrs = dict(
            name = ws_state_repo,
            build_repo = build_repo_name(workspace_name),
            backend_names = backend_names,
            known_base_packages = known_base_packages,
        )
        if state_payload:
            state_repo_attrs["state_data"] = json.encode(state_payload)
        fallback_overrides = _filter_package_repo_overrides(ws_overrides, fallback_hooks)
        if fallback_overrides:
            fallback_pkgs = _fallback_hook_packages_info(
                workspace_name,
                merged_packages,
                fork_slots,
                fallback_overrides,
                merged_repo_map = merged_repo_map,
            )
            if fallback_pkgs:
                state_repo_attrs["override_configs"] = json.encode(fallback_overrides)
                state_repo_attrs["fallback_hook_packages"] = json.encode(fallback_pkgs)
        state_repo(**state_repo_attrs)

        # Per-package spoke repos (@<ws>__pkg_<underscore_name>).
        reset_states = (
            compute_workspace_reset_states(
                merged_packages,
                merged_repo_map,
                conflict_pairs(norm_variants.sets_by_suffix.values()),
                workspace_name,
                fork_slots,
            ) if has_variants else None
        )
        pruned_env_info = {
            "workspace": workspace_name,
            "declared": format_environments(ws_environments),
            "is_root": workspace_is_root.get(workspace_name, True) if workspace_is_root != None else True,
        } if env_plan != None else None
        spokes = build_spoke_payloads(
            workspace_name,
            ws_state_repo,
            merged_packages,
            merged_repo_map,
            sdist_repo_map,
            fork_slots,
            cycle_groups = merged_lock.get("cycle_groups"),
            has_variants = has_variants,
            reset_states = reset_states,
            wheel_target_map = wheel_target_map,
            pruned_env_info = pruned_env_info,
        )
        for canon_name, spoke in spokes.items():
            spoke_attrs = dict(
                name = spoke.spoke_repo,
                spoke_data = json.encode(spoke.payload),
            )
            spoke_overrides = _filter_spoke_overrides(ws_overrides, spoke_hooks, canon_name)
            if spoke_overrides:
                spoke_attrs["override_configs"] = json.encode(spoke_overrides)
            spoke_repo(**spoke_attrs)

        # Create version-free thin repos for each workspace member.
        ws_resolved_locks = {repo.name: resolved_locks[repo.name] for repo in ws.repos}
        for repo in ws.repos:
            transition = repo.transition
            thin_repo_attrs = dict(
                name = repo.name,
                lock_data = json.encode(slim_member_lock(
                    resolved_locks[repo.name],
                    merged_packages,
                    fork_slots = fork_slots,
                    ws_overrides = ws_overrides,
                    spoke_hook_subdirs = hook_backend_subdirs,
                    merged_repo_map = merged_repo_map,
                    exclude_sdist_env_packages = repo.is_build_tools_repo or repo.name in sdist_build_repos,
                )),
                workspace_name = workspace_name,
                member_name = repo.name,
                backend_names = backend_names,
            )
            if repo.is_auto_build_repo:
                thin_repo_attrs["expose_variant_flags"] = False

            if transition.flags:
                thin_repo_attrs["flags"] = transition.flags
            if transition.settings:
                thin_repo_attrs["settings"] = transition.settings
            pins = _compute_variant_pins(
                repo.name,
                transition.flags,
                transition.settings,
                ws_resolved_locks,
            )
            if pins:
                thin_repo_attrs["variant_pins"] = pins
            if transition.constraint_values:
                thin_repo_attrs["constraint_values"] = transition.constraint_values
            if transition.platform:
                thin_repo_attrs["platform"] = transition.platform

            thin_package_repo(**thin_repo_attrs)

# Visible for testing
validate_override_packages_for_testing = _validate_override_packages
normalize_override_name_for_testing = _normalize_override_name
remote_file_dedup_key_and_repo_name_for_testing = _remote_file_dedup_key_and_repo_name
local_wheel_dedup_key_and_repo_name_for_testing = _local_wheel_dedup_key_and_repo_name
effective_wheel_mods_for_testing = _effective_wheel_mods
known_packages_from_lock_for_testing = _known_packages_from_lock
extra_build_tool_names_for_testing = _extra_build_tool_names
filter_package_repo_overrides_for_testing = _filter_package_repo_overrides
filter_spoke_overrides_for_testing = _filter_spoke_overrides
fallback_hook_packages_info_for_testing = _fallback_hook_packages_info
plan_environment_artifacts_for_testing = _plan_environment_artifacts
resolve_sdist_build_tools_repo_for_testing = _resolve_sdist_build_tools_repo
