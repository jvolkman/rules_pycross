"""UV conflict sets, variant pins/defaults, and conflict-aware pin resolution.

Handles UV's `[[conflicts]]` declarations: rewriting uv's encoded `extra == ...`
conflict tokens to internal `__variant_<qname>` tokens, computing per-repo
`_variants` flags / `repo_pin` / `repo_default`, folding edge markers during
local-member expansion, and resolving surviving edges into conditional pins.
"""

load(
    ":translator_util.bzl",
    "canonicalize_name",
    "record_edge_testonly",
    "record_root_marker",
)
load(
    ":util.bzl",
    "base_package_key",
    "canonicalize_group_key",
    "parse_package_key",
    "record_resolution_marker",
    "resolution_marker_constraint_name",
)
load(
    ":variant_util.bzl",
    "canonicalize_marker_str",
    "excluded_variant_items",
    "fold_variant_marker",
    "live_variant_tokens",
    "marker_mentions_variant",
    "simplify_variant_marker",
    "variant_active_tokens",
    "variant_conflict_pairs",
    "variant_item_qname",
)

def _uv_conflict_token(item):
    """Return the uv-encoded conflict marker token for a conflict item."""
    kind = item["kind"]
    pkg = canonicalize_name(item["package"])
    name = item.get("name", "")
    if kind == "extra":
        return "extra-{}-{}-{}".format(len(pkg), pkg, canonicalize_name(name))
    if kind == "group":
        return "group-{}-{}-{}".format(len(pkg), pkg, canonicalize_name(name))
    if kind == "project":
        return "project-{}-{}".format(len(pkg), pkg)
    fail("Unknown conflict item kind: {}".format(kind))

def _is_item_requested(item, requested_keys):
    """Whether a repo requests a conflict item of one of its projects."""
    kind = item["kind"]
    if kind == "project":
        # A project variant gates all of the project's edges.
        return bool(requested_keys)
    if kind == "extra":
        return "optional:" + item["name"] in requested_keys
    return "group:" + item["name"] in requested_keys

def rewrite_conflict_markers(marker, token_replacements):
    """Rewrite uv conflict marker tokens in `marker` into `__variant_<qname>`.

    Args:
        marker: PEP 508 marker string (may be `""`).
        token_replacements: Sequence of `(old_quoted, new_quoted)` string pairs.

    Returns:
        Marker string with all matching conflict tokens rewritten.
    """
    if not marker or not token_replacements or "extra" not in marker:
        return marker
    for old_quoted, new_quoted in token_replacements:
        if old_quoted in marker:
            marker = marker.replace(old_quoted, new_quoted)
    return marker

def parse_uv_conflicts_base(uv_conflicts):
    """Parse workspace-invariant UV `conflicts` structures once per lockfile.

    Args:
        uv_conflicts: List of conflict sets from `uv.lock["conflicts"]`.

    Returns:
        Struct with `base_variant_sets`, `base_items_by_key`,
        `extra_variant_values`, `group_variant_values`, `project_variant_values`,
        `token_replacements`, `set_qnames`, and `conflict_pairs`.
    """
    base_items_by_key = {}  # (package, kind, name) -> base variant item dict
    base_variant_sets = []
    for variant_list in uv_conflicts:
        items = []
        for c in variant_list:
            package = canonicalize_name(c["package"])
            if "extra" in c:
                kind, vname = "extra", canonicalize_name(c["extra"])
            elif "group" in c:
                kind, vname = "group", canonicalize_name(c["group"])
            else:
                kind, vname = "project", ""
            key = (package, kind, vname)
            if key not in base_items_by_key:
                item = {"package": package, "kind": kind}
                if vname:
                    item["name"] = vname
                base_items_by_key[key] = item
            items.append(base_items_by_key[key])
        base_variant_sets.append({"items": items})

    # Build constraint lookups keyed by (package, name) so a conflict declared
    # on one project's extra/group doesn't apply to a same-named extra/group of
    # another project.
    extra_variant_values = {}
    group_variant_values = {}
    project_variant_values = {}
    token_replacements = []
    for item in base_items_by_key.values():
        kind = item["kind"]
        vname = item.get("name", "")
        qualified = variant_item_qname(item)
        if kind == "extra":
            extra_variant_values[(item["package"], vname)] = qualified
        elif kind == "group":
            group_variant_values[(item["package"], vname)] = qualified
        elif kind == "project":
            project_variant_values[item["package"]] = qualified

        uv_tok = _uv_conflict_token(item)
        var_tok = "__variant_{}".format(qualified)
        token_replacements.append(("'{}'".format(uv_tok), "'{}'".format(var_tok)))
        token_replacements.append(('"{}"'.format(uv_tok), '"{}"'.format(var_tok)))

    set_qnames = [[variant_item_qname(item) for item in vs["items"]] for vs in base_variant_sets]
    conflict_pairs = variant_conflict_pairs(set_qnames)
    return struct(
        base_variant_sets = base_variant_sets,
        base_items_by_key = base_items_by_key,
        extra_variant_values = extra_variant_values,
        group_variant_values = group_variant_values,
        project_variant_values = project_variant_values,
        token_replacements = token_replacements,
        set_qnames = set_qnames,
        conflict_pairs = conflict_pairs,
    )

def instantiate_uv_conflicts(base_conflicts, target_projects):
    """Create fresh per-repo variant sets and item flags from `base_conflicts`.

    Each repo receives fresh `variant_sets` and `variant_items_by_key` dicts so
    per-repo `flags`, `repo_requested`, `repo_pin`, and `repo_default` writes do
    not leak across workspace members.

    Args:
        base_conflicts: Struct returned by `parse_uv_conflicts_base`.
        target_projects: List of canonicalized target project names for this repo.

    Returns:
        Struct with `variant_sets`, `variant_items_by_key`,
        `extra_variant_values`, `group_variant_values`, `project_variant_values`,
        `token_replacements`, `set_qnames`, and `conflict_pairs`.
    """
    target_projects_set = {p: True for p in target_projects}
    variant_items_by_key = {}
    for key, base_item in base_conflicts.base_items_by_key.items():
        item = dict(base_item)

        # User-facing `_variants` flags for this repo, for items declared by its
        # own projects (other projects' items get none):
        #   - `<kind>_<name>` (e.g. `group_test`) covers that extra/group in
        #     every project of the repo, like `uv --group test`.
        #   - `<kind>_<project>_<name>` covers one project, like
        #     `uv --package app-a --group test`.
        # Names are normalized (`-` only), so the two forms can't collide.
        if item["package"] in target_projects_set:
            kind = item["kind"]
            if kind == "project":
                item["flags"] = ["package_{}".format(item["package"])]
            else:
                vname = item.get("name", "")
                item["flags"] = [
                    "{}_{}".format(kind, vname),
                    "{}_{}_{}".format(kind, item["package"], vname),
                ]
        variant_items_by_key[key] = item

    variant_sets = [
        {
            "items": [
                variant_items_by_key[(item["package"], item["kind"], item.get("name", ""))]
                for item in vs["items"]
            ],
        }
        for vs in base_conflicts.base_variant_sets
    ]
    return struct(
        variant_sets = variant_sets,
        variant_items_by_key = variant_items_by_key,
        extra_variant_values = base_conflicts.extra_variant_values,
        group_variant_values = base_conflicts.group_variant_values,
        project_variant_values = base_conflicts.project_variant_values,
        token_replacements = base_conflicts.token_replacements,
        set_qnames = base_conflicts.set_qnames,
        conflict_pairs = base_conflicts.conflict_pairs,
    )

def parse_uv_conflicts(uv_conflicts, target_projects):
    """Parse uv `conflicts` declarations into variant sets, lookups, and rewrite rules.

    Args:
        uv_conflicts: List of conflict sets from `uv.lock["conflicts"]`.
        target_projects: List of canonicalized target project names for this repo.

    Returns:
        Struct with `variant_sets`, `variant_items_by_key`,
        `extra_variant_values`, `group_variant_values`, `project_variant_values`,
        `token_replacements`, `set_qnames`, and `conflict_pairs`.
    """
    return instantiate_uv_conflicts(parse_uv_conflicts_base(uv_conflicts), target_projects)

def apply_repo_variant_pins_and_defaults(
        conflicts,
        target_projects,
        requested_by_project,
        default_owner,
        uv_default_groups,
        is_build_tools_repo):
    """Annotate `conflicts.variant_sets` with `repo_requested`, `repo_pin`, and `repo_default`.

    In uv, extras and groups are active only when requested. A `{package = ...}`
    project variant gates all of that project's edges, so it is active whenever
    the repo requests anything from the project. When this repo requests exactly
    one item of a set (and none of its rivals in any overlapping set), the repo
    pins it via `repo_pin` (except `<ws>__build`, which serves sdist builds for
    every repo). When several items are requested, `repo_default` comes from the
    selected pyproject's `[tool.uv] default-groups` or a project whose default
    dependencies are requested, provided exactly one candidate qualifies.

    Args:
        conflicts: Struct returned by `parse_uv_conflicts`.
        target_projects: List of canonicalized target project names.
        requested_by_project: Dict mapping project name -> requested groups dict.
        default_owner: Canonicalized project name that owns `default-groups`.
        uv_default_groups: `[tool.uv] default-groups` value (`"all"` or list).
        is_build_tools_repo: Whether this repo is the workspace `__build` repo.

    Returns:
        List of `repo_pin` variant qualified names active across this repo.
    """
    target_projects_set = {p: True for p in target_projects}
    requested_keys = {
        project: {canonicalize_group_key(key): True for key in requested.keys()}
        for project, requested in requested_by_project.items()
    }
    requested_by_set = []
    requested_qname_sets = []
    all_requested_qnames = {}
    for variant_set in conflicts.variant_sets:
        owned_items = [item for item in variant_set["items"] if item["package"] in target_projects_set]
        requested_items = [item for item in owned_items if _is_item_requested(item, requested_keys[item["package"]])]
        requested_by_set.append((owned_items, requested_items))
        if requested_items:
            qnames = [variant_item_qname(item) for item in requested_items]
            variant_set["repo_requested"] = qnames
            requested_qname_sets.append(qnames)
            for q in qnames:
                all_requested_qnames[q] = True
    rival_requested = excluded_variant_items(requested_qname_sets, all_requested_qnames)

    repo_pins = []
    for variant_set, (owned_items, requested_items) in zip(conflicts.variant_sets, requested_by_set):
        # An item can belong to several sets (e.g. `[[cpu, gpu], [cpu, gpu-test]]`).
        # Pin it only if the repo requests none of its rivals in any of them.
        if len(requested_items) <= 1:
            if requested_items and not is_build_tools_repo:
                qname = variant_item_qname(requested_items[0])
                if qname not in rival_requested:
                    variant_set["repo_pin"] = qname
                    repo_pins.append(qname)
            continue

        candidates = []
        for item in owned_items:
            requested = requested_keys[item["package"]]
            if item["kind"] == "project":
                if "default" in requested:
                    candidates.append(item)
                continue
            if item["kind"] != "group" or item["package"] != default_owner:
                continue
            if uv_default_groups != "all" and item["name"] not in [canonicalize_name(g) for g in uv_default_groups]:
                continue
            if "group:" + item["name"] not in requested:
                continue
            candidates.append(item)
        if len(candidates) == 1:
            variant_set["repo_default"] = variant_item_qname(candidates[0])

    return repo_pins

def _tokens_with_cache(constraint_key, conflicts, repo_pins, tokens_cache):
    """Return cached `variant_active_tokens` for `[constraint_key] + repo_pins`."""
    tokens = tokens_cache.get(constraint_key) if tokens_cache != None else None
    if tokens == None:
        active = ([constraint_key] if constraint_key else []) + repo_pins
        tokens = variant_active_tokens(active, conflicts.set_qnames)
        if tokens_cache != None:
            tokens_cache[constraint_key] = tokens
    return tokens

def _fold_with_cache(marker, constraint_key, conflicts, repo_pins, parse_cache, tokens_cache, fold_cache):
    """Fold `marker` under `[constraint_key] + repo_pins`, reusing cached tokens and results."""
    cache_key = (constraint_key, marker)
    if fold_cache != None:
        cached = fold_cache.get(cache_key)
        if cached != None:
            return cached
    tokens = _tokens_with_cache(constraint_key, conflicts, repo_pins, tokens_cache)
    ev = fold_variant_marker(
        marker,
        conflict_pairs = conflicts.conflict_pairs,
        parse_cache = parse_cache,
        active_tokens = tokens,
    )
    if fold_cache != None:
        fold_cache[cache_key] = ev
    return ev

def make_pin_marker_folder(conflicts, repo_pins, parse_cache = None, tokens_cache = None, fold_cache = None):
    """Build a `fold_pin_marker(constraint, marker)` closure for `expand_root_edges`.

    Jointly evaluates `__variant_` tokens against both the edge's enclosing
    variant `constraint` and all `repo_pins` active in this repo:
      - `"F"` (unsatisfiable) returns `None` so the edge is pruned immediately.
      - `"T"` with a non-empty `constraint` simplifies to `""`.
      - Plain (`constraint == ""`) edges keep their marker even when `"T"` under
        `repo_pins` so plain edge-split pruning can still detect overlap with
        conflicted branches on the same pin.

    Args:
        conflicts: Struct returned by `parse_uv_conflicts`.
        repo_pins: List of `repo_pin` qnames active in this repo.
        parse_cache: Optional dict memoizing `{marker: parsed_ast}` across folds.
        tokens_cache: Optional dict memoizing `{constraint: active_tokens}` for
            this `(conflicts, repo_pins)`.
        fold_cache: Optional dict memoizing `{(constraint, marker): fold_result}`
            for this `(conflicts, repo_pins)`.

    Returns:
        Callable `fold(constraint, marker) -> str | None`.
    """
    if tokens_cache == None:
        tokens_cache = {}
    if fold_cache == None:
        fold_cache = {}

    def _fold(constraint, marker):
        if not marker or "__variant_" not in marker:
            return marker
        ev = _fold_with_cache(
            marker,
            constraint,
            conflicts,
            repo_pins,
            parse_cache,
            tokens_cache,
            fold_cache,
        )
        if ev == "F":
            return None
        if ev == "T" and constraint:
            return ""
        return marker

    return _fold

def _conflict_set_components(set_qnames, set_pin_by_idx):
    """Group overlapping conflict sets into connected components.

    Two conflict sets belong to the same component when they share a variant
    item (directly or transitively). Disjoint sets stay in separate components
    (orthogonal axes), whereas overlapping sets share one component so pruning
    a plain branch does not drop uncovered variants in another set of the same
    overlap.

    Returns:
        List of `struct(qnames = [...], repo_pins = [...])` (one per component).
    """
    n = len(set_qnames)
    if n == 0:
        return []
    qname_to_sets = {}
    for idx, qnames in enumerate(set_qnames):
        for q in qnames:
            qname_to_sets.setdefault(q, []).append(idx)

    visited = {}
    components = []
    for start in range(n):
        if start in visited:
            continue
        visited[start] = True
        stack = [start]
        comp_qnames = {}
        comp_pins = {}
        for _ in range(n):
            if not stack:
                break
            idx = stack.pop()
            if set_pin_by_idx[idx]:
                comp_pins[set_pin_by_idx[idx]] = True
            for q in set_qnames[idx]:
                if q in comp_qnames:
                    continue
                comp_qnames[q] = True
                for nbr in qname_to_sets[q]:
                    if nbr not in visited:
                        visited[nbr] = True
                        stack.append(nbr)
        components.append(struct(
            qnames = sorted(comp_qnames.keys()),
            repo_pins = sorted(comp_pins.keys()),
        ))
    return components

def _aggregate_avails(avails):
    """Aggregate simplified availability markers into one marker string (`""` if unconditional)."""
    if not avails or "" in avails:
        return ""
    unique = sorted({m: True for m in avails}.keys())
    return unique[0] if len(unique) == 1 else " or ".join(["({})".format(m) for m in unique])

def _folded_entries_avails(entries, constraint_key, conflicts, repo_pins, parse_cache, tokens_cache, fold_cache):
    """Simplify each edge's `pin_marker` under `[constraint_key] + repo_pins` (omitting `"F"`)."""
    active = ([constraint_key] if constraint_key else []) + repo_pins
    out = []
    for e in entries:
        m = e.pin_marker
        if not m:
            out.append("")
            continue
        if "__variant_" in m:
            ev = _fold_with_cache(
                m,
                constraint_key,
                conflicts,
                repo_pins,
                parse_cache,
                tokens_cache,
                fold_cache,
            )
            if ev == "T":
                out.append("")
                continue
            if ev == "F":
                continue
            if ev == "N":
                tokens = _tokens_with_cache(constraint_key, conflicts, repo_pins, tokens_cache)
                s = simplify_variant_marker(
                    m,
                    active_qnames = active,
                    conflict_pairs = conflicts.conflict_pairs,
                    parse_cache = parse_cache,
                    active_tokens = tokens,
                )
                if s != None:
                    out.append(s)
                continue
        out.append(m)
    return out

def _markers_canonically_equal(m1, m2, parse_cache):
    """Return True if two marker strings are identical or canonically equal."""
    if m1 == m2:
        return True
    if not m1 or not m2:
        return False
    return canonicalize_marker_str(m1, parse_cache = parse_cache) == canonicalize_marker_str(m2, parse_cache = parse_cache)

def _absorb_plain_availability(branches, conflicts, repo_pins, parse_cache, tokens_cache, fold_cache):
    """Merge satisfiable plain-branch availability into same-`pkg_key` variant branches.

    When a variant branch shares `pkg_key` with a plain branch that also applies
    under that variant, the variant's true availability is the union of both.
    Merging before `_prune_plain_branches` prevents dropping a broader plain
    branch before `asymmetric_avail` narrows the variant branch.
    """
    plain_branches = [b for b in branches if not b["raw_constraint"]]
    if not plain_branches:
        return
    for branch in branches:
        rc = branch["raw_constraint"]
        if not rc:
            continue
        changed = False
        for p in plain_branches:
            if p["pkg_key"] != branch["pkg_key"]:
                continue
            p_avails = _folded_entries_avails(
                p["entries"],
                rc,
                conflicts,
                repo_pins,
                parse_cache,
                tokens_cache,
                fold_cache,
            )
            if p_avails:
                for pa in p_avails:
                    if not any([_markers_canonically_equal(pa, ex, parse_cache) for ex in branch["avail_list"]]):
                        branch["avail_list"].append(pa)
                        branch["absorbed_avails"].append(pa)
                        changed = True
        if changed:
            branch["avail_marker"] = _aggregate_avails(branch["avail_list"])

def _prune_plain_branches(branches, conflicts, repo_pins, parse_cache = None, tokens_cache = None, fold_cache = None):
    """Drop or narrow plain (`raw_constraint == ""`) conflict-gated branches on one pin.

    A plain branch carrying live `__variant_` tokens (e.g. from an unconflicted
    project or expanded local member) can sit next to conflicted branches for
    the same conflict set. With no variant selected it would match alongside
    `_unselected_<set>`, and with a variant selected it would collide with that
    variant's own entry and make `select()` ambiguous.
      - If no live `__variant_` tokens survive after folding dead conflict-pair
        contradictions, keep the plain branch unchanged (or drop if `"F"`).
      - Otherwise, evaluate per connected component of overlapping conflict sets:
        drop the plain branch if a pinned item in the component is already
        covered or no uncovered item can satisfy it; otherwise narrow its
        effective marker to the uncovered items (excluding any non-conflicting
        covered peers in the same component).
    """
    variant_uncond = {}  # variant_qname -> True (unconditional bare branch)
    variant_avails = {}  # variant_qname -> [avail_marker, ...] (non-empty bare branches)
    variant_specs = {}  # variant_qname -> {pkg_key: True}
    for branch in branches:
        rc = branch["raw_constraint"]
        if not rc:
            continue
        if not branch["needs_marker"]:
            if not branch["avail_marker"]:
                variant_uncond[rc] = True
            else:
                variant_avails.setdefault(rc, []).append(branch["avail_marker"])
        variant_specs.setdefault(rc, {})[branch["pkg_key"]] = True

    if not variant_specs:
        return branches

    if tokens_cache == None:
        tokens_cache = {}
    if fold_cache == None:
        fold_cache = {}

    set_pin_by_idx = [vs.get("repo_pin", "") for vs in conflicts.variant_sets]
    components = _conflict_set_components(conflicts.set_qnames, set_pin_by_idx)
    kept = []
    for branch in branches:
        expr = branch["effective_marker"]
        if branch["raw_constraint"] or not expr or "__variant_" not in expr:
            kept.append(branch)
            continue

        base_ev = _fold_with_cache(
            expr,
            "",
            conflicts,
            repo_pins,
            parse_cache,
            tokens_cache,
            fold_cache,
        )
        if base_ev == "F":
            continue
        if not branch["needs_marker"]:
            unpinned_ev = base_ev if not repo_pins else fold_variant_marker(
                expr,
                conflict_pairs = conflicts.conflict_pairs,
                parse_cache = parse_cache,
            )
            if unpinned_ev in ("N", "T"):
                kept.append(branch)
                continue

        # A dead sub-branch ("F") inside a non-"F" marker can only occur in a
        # disjunction (`or`), so skip AST live-token filtering for pure conjunctions
        # (also preserving fold_cache-only fast paths without re-parsing).
        has_or = " or " in expr or ")or " in expr or " or(" in expr or ")or(" in expr
        live_tokens = None
        guards = []
        drop = False
        for comp in components:
            mentioned = [q for q in comp.qnames if marker_mentions_variant(expr, q)]
            if not mentioned:
                continue
            if has_or:
                # Filter out components only referenced via dead contradiction branches
                # (conflict pairs, self-contradictions, or cross-component dead pairs).
                if live_tokens == None:
                    live = live_variant_tokens(
                        expr,
                        conflict_pairs = conflicts.conflict_pairs,
                        parse_cache = parse_cache,
                    )
                    live_tokens = dict(live.positive)
                    live_tokens.update(live.negative)
                if not [q for q in mentioned if canonicalize_name("__variant_" + q) in live_tokens]:
                    continue
            if not [q for q in comp.qnames if q in variant_specs]:
                continue
            if comp.repo_pins:
                excluded_by_pins = excluded_variant_items(conflicts.set_qnames, comp.repo_pins)
                candidates = [q for q in comp.qnames if q in comp.repo_pins or q not in excluded_by_pins]
            else:
                candidates = comp.qnames
            uncovered = []
            for q in candidates:
                if q in variant_uncond or branch["pkg_key"] in variant_specs.get(q, {}):
                    continue
                if q in variant_avails:
                    # In valid uv.lock files, differing versions for the same
                    # variant have disjoint platform/Python markers. Only treat
                    # a platform-gated bare variant as covering a different-key
                    # plain branch when both share the same folded availability;
                    # otherwise leave `q` uncovered so the plain branch survives
                    # on the disjoint platform.
                    p_avails = _folded_entries_avails(
                        branch["entries"],
                        q,
                        conflicts,
                        repo_pins,
                        parse_cache,
                        tokens_cache,
                        fold_cache,
                    )
                    if p_avails:
                        p_avail = _aggregate_avails(p_avails)
                        if any([_markers_canonically_equal(p_avail, va, parse_cache) for va in variant_avails[q]]):
                            continue
                uncovered.append(q)
            if any([p not in uncovered for p in comp.repo_pins]):
                # A repo_pin in this component is unconditionally active and
                # already covered; negating it would produce an always-false branch.
                drop = True
                break
            sat_uncovered = [
                q
                for q in uncovered
                if _fold_with_cache(
                    expr,
                    q,
                    conflicts,
                    repo_pins,
                    parse_cache,
                    tokens_cache,
                    fold_cache,
                ) != "F"
            ]
            if not sat_uncovered:
                drop = True
                break
            pos_guard = "(" + " or ".join(["extra == '__variant_{}'".format(q) for q in sat_uncovered]) + ")"
            covered_in_comp = [q for q in candidates if q not in uncovered]
            sat_tokens = [canonicalize_name("__variant_" + q) for q in sat_uncovered]
            neg_clauses = []
            for c in covered_in_comp:
                c_tok = canonicalize_name("__variant_" + c)
                if any([(c_tok, s_tok) not in conflicts.conflict_pairs for s_tok in sat_tokens]):
                    neg_clauses.append("extra != '__variant_{}'".format(c))
            if neg_clauses:
                guards.append("(" + " and ".join(neg_clauses + [pos_guard]) + ")")
            else:
                guards.append(pos_guard)

        if drop:
            continue
        if guards:
            branch["effective_marker"] = " and ".join(guards + ["({})".format(expr)])
            branch["needs_marker"] = True
        kept.append(branch)

    return kept

def resolve_uv_pins(
        expanded_edges,
        conflicts,
        repo_pins,
        fork_constraints,
        resolution_marker_exprs,
        parse_cache = None,
        tokens_cache = None,
        fold_cache = None):
    """Aggregate expanded UV root edges into pins, markers, and testonly sets.

    Aggregates edges by `(pin_name, raw_constraint, pkg_key)`, prunes plain
    conflict-gated branches that overlap variant entries before registering any
    `resolution_marker_exprs` keys, and emits `pinned_keys`,
    `root_dependency_markers`, and testonly sets.

    Args:
        expanded_edges: Non-local edge structs returned by `expand_root_edges`.
        conflicts: Struct returned by `parse_uv_conflicts`.
        repo_pins: List of `repo_pin` qnames active in this repo.
        fork_constraints: Dict `{base_name: {(version, tag): fork_constraint_name}}`.
        resolution_marker_exprs: Dict of constraint name -> marker expr or
            compound dict, mutated in place with newly needed edge constraints.
        parse_cache: Optional dict memoizing `{marker: parsed_ast}` across folds.
        tokens_cache: Optional dict memoizing `{constraint: active_tokens}` for
            this `(conflicts, repo_pins)`.
        fold_cache: Optional dict memoizing `{(constraint, marker): fold_result}`
            for this `(conflicts, repo_pins)`.

    Returns:
        Struct with `pinned_keys`, `root_dependency_markers`, `testonly_pins`,
        `expanded_testonly_pins`, and `non_testonly_pins`.
    """
    by_pin = {}  # pin_name -> {(raw_constraint, pkg_key): [edge, ...]}
    specs_per_group = {}  # (pin_name, raw_constraint) -> {pkg_key: True}
    for edge in expanded_edges:
        by_pin.setdefault(edge.pin_name, {}).setdefault((edge.constraint, edge.pkg_key), []).append(edge)
        specs_per_group.setdefault((edge.pin_name, edge.constraint), {})[edge.pkg_key] = True

    pinned_keys = {}
    root_dependency_markers = {}
    direct_testonly = {}
    expanded_testonly = {}
    non_testonly = {}
    if tokens_cache == None:
        tokens_cache = {}
    if fold_cache == None:
        fold_cache = {}

    # Pass 1: build, absorb plain availability, and prune branches per pin,
    # grouping surviving branches by base_name so base + extra pins agree on
    # asymmetric availability gating.
    surviving_by_pin = {}  # pin_name -> [branch, ...]
    pin_avail_raws = {}  # pin_name -> {avail_marker: True}
    base_avail_raws = {}  # base_name -> {avail_marker: True}
    base_uncond_variants = {}  # base_name -> {raw_constraint: True}
    base_extra_variant_entries = {}  # base_name -> [(raw_constraint, base_pkg_key, avail_marker)]
    for pin_name, grouped in by_pin.items():
        base_name = pin_name.split("[")[0]
        branches = []
        for (raw_constraint, pkg_key), entries in grouped.items():
            markers = [e.pin_marker for e in entries]
            if "" in markers:
                agg_marker = ""
            else:
                unique = sorted({m: True for m in markers}.keys())
                agg_marker = unique[0] if len(unique) == 1 else " or ".join(["({})".format(m) for m in unique])

            parts = parse_package_key(pkg_key)
            pkg_version = parts.version
            pkg_tag = parts.tag
            fork_constraint = fork_constraints.get(base_name, {}).get((pkg_version, pkg_tag))
            effective_marker = agg_marker or resolution_marker_exprs.get(fork_constraint, "")
            multi_spec = len(specs_per_group[(pin_name, raw_constraint)]) > 1

            needs_marker = bool(effective_marker) and (
                multi_spec or
                fork_constraint != None or
                (
                    "__variant_" in effective_marker and
                    _fold_with_cache(
                        effective_marker,
                        raw_constraint,
                        conflicts,
                        repo_pins,
                        parse_cache,
                        tokens_cache,
                        fold_cache,
                    ) == "V"
                )
            )
            avail_list = _folded_entries_avails(
                entries,
                raw_constraint,
                conflicts,
                repo_pins,
                parse_cache,
                tokens_cache,
                fold_cache,
            )
            avail_marker = _aggregate_avails(avail_list)
            branches.append({
                "raw_constraint": raw_constraint,
                "pkg_key": pkg_key,
                "pkg_version": pkg_version,
                "pkg_tag": pkg_tag,
                "fork_constraint": fork_constraint,
                "agg_marker": agg_marker,
                "effective_marker": effective_marker,
                "needs_marker": needs_marker,
                "avail_list": avail_list,
                "avail_marker": avail_marker,
                "absorbed_avails": [],
                "entries": entries,
            })

        _absorb_plain_availability(branches, conflicts, repo_pins, parse_cache, tokens_cache, fold_cache)
        surviving = _prune_plain_branches(
            branches,
            conflicts,
            repo_pins,
            parse_cache = parse_cache,
            tokens_cache = tokens_cache,
            fold_cache = fold_cache,
        )
        surviving_by_pin[pin_name] = surviving
        p_raws = pin_avail_raws.setdefault(pin_name, {})
        b_raws = base_avail_raws.setdefault(base_name, {})
        uncond_v = base_uncond_variants.setdefault(base_name, {})
        extra_ve = base_extra_variant_entries.setdefault(base_name, [])
        for branch in surviving:
            am = branch["avail_marker"]
            p_raws[am] = True
            b_raws[am] = True
            rc = branch["raw_constraint"]
            if rc:
                if not am:
                    uncond_v[rc] = True
                elif pin_name != base_name:
                    extra_ve.append((rc, base_package_key(branch["pkg_key"]), am))

    def _is_asymmetric(raws):
        if len(raws) <= 1:
            return False
        if "" in raws:
            return True
        canons = {canonicalize_marker_str(m, parse_cache = parse_cache): True for m in raws}
        return len(canons) > 1

    # Determine per-base and per-pin asymmetry lazily (only canonicalize via
    # marker parsing when >1 distinct non-empty availability strings exist).
    base_asymmetric = {bn: _is_asymmetric(raws) for bn, raws in base_avail_raws.items()}
    pin_asymmetric = {pn: _is_asymmetric(raws) for pn, raws in pin_avail_raws.items()}

    # Pass 2: emit pinned_keys, resolution_marker_exprs, root_dependency_markers,
    # and testonly sets. When surviving branches sharing `base_name` (base +
    # extras) have differing folded availability markers, pin-wide
    # `root_dependency_markers` unions them and would clobber narrower gates.
    # Scope each branch's own non-empty availability marker onto its constraint.
    for pin_name, surviving in surviving_by_pin.items():
        base_name = pin_name.split("[")[0]
        asymmetric_base = base_asymmetric.get(base_name, False)
        asymmetric_plain = asymmetric_base if pin_name == base_name else pin_asymmetric.get(pin_name, False)

        for branch in surviving:
            raw_constraint = branch["raw_constraint"]
            effective_marker = branch["effective_marker"]
            needs_marker = branch["needs_marker"]
            branch_avail = branch["avail_marker"]

            # If a marker-gated variant branch absorbed a broader plain branch
            # (which `_prune_plain_branches` dropped), widen its effective marker
            # regardless of whether the pin is asymmetric or `branch_avail` is `""`.
            if raw_constraint and needs_marker and branch["absorbed_avails"] and effective_marker == branch["agg_marker"]:
                effective_marker = branch_avail or resolution_marker_exprs.get(branch["fork_constraint"], "")
                if not effective_marker:
                    needs_marker = False

            if not needs_marker and branch_avail:
                if raw_constraint and asymmetric_base:
                    effective_marker = branch_avail
                    needs_marker = True
                elif not raw_constraint and asymmetric_plain:
                    # Only negate variants that actually cover this plain branch's
                    # platform domain (unconditional variants, same-`pkg_key` variants
                    # on this pin that absorbed it, or sibling extra variants on the
                    # same base key with matching availability).
                    neg_variants = {}
                    for other in surviving:
                        other_rc = other["raw_constraint"]
                        if not other_rc:
                            continue
                        if not other["avail_marker"] or other["pkg_key"] == branch["pkg_key"]:
                            neg_variants[other_rc] = True
                    if pin_name == base_name:
                        for v in base_uncond_variants.get(base_name, {}):
                            neg_variants[v] = True
                        for v, eb_key, e_avail in base_extra_variant_entries.get(base_name, []):
                            if eb_key == branch["pkg_key"] and _markers_canonically_equal(e_avail, branch_avail, parse_cache):
                                neg_variants[v] = True
                    sorted_neg = sorted(neg_variants.keys())
                    if sorted_neg:
                        neg = ["extra != '__variant_{}'".format(v) for v in sorted_neg]
                        effective_marker = " and ".join(neg + ["({})".format(branch_avail)])
                    else:
                        effective_marker = branch_avail
                    needs_marker = True

            if needs_marker:
                marker = effective_marker
                marker_key = resolution_marker_constraint_name(marker)
                record_resolution_marker(resolution_marker_exprs, marker_key, marker)

                if raw_constraint:
                    constraint_key = "{}_{}".format(raw_constraint, marker_key)
                    record_resolution_marker(resolution_marker_exprs, constraint_key, {
                        "variant": raw_constraint,
                        "marker": marker_key,
                    })
                else:
                    constraint_key = marker_key
            else:
                constraint_key = raw_constraint

            pin_map = pinned_keys.setdefault(pin_name, {})
            if constraint_key in pin_map and pin_map[constraint_key] != branch["pkg_key"]:
                fail("Duplicate pin branch for '{}' under constraint '{}': '{}' vs '{}'".format(
                    pin_name,
                    constraint_key,
                    pin_map[constraint_key],
                    branch["pkg_key"],
                ))
            pin_map[constraint_key] = branch["pkg_key"]
            for edge in branch["entries"]:
                record_root_marker(root_dependency_markers, pin_name, edge.avail_marker)
                if pin_name != base_name:
                    record_root_marker(root_dependency_markers, base_name, edge.avail_marker)
                record_edge_testonly(edge, direct_testonly, expanded_testonly, non_testonly)
            for absorbed in branch["absorbed_avails"]:
                record_root_marker(root_dependency_markers, pin_name, absorbed)
                if pin_name != base_name:
                    record_root_marker(root_dependency_markers, base_name, absorbed)

    testonly_pins = [name for name in direct_testonly if name not in non_testonly]
    expanded_testonly_pins = [
        name
        for name in expanded_testonly
        if name not in non_testonly and name not in direct_testonly
    ]
    return struct(
        pinned_keys = pinned_keys,
        root_dependency_markers = root_dependency_markers,
        testonly_pins = testonly_pins,
        expanded_testonly_pins = expanded_testonly_pins,
        non_testonly_pins = non_testonly.keys(),
    )
