"""UV conflict-variant naming, marker-folding, and `@<ws>__state//:_state` codec helpers."""

load("@pypackaging.bzl", "pypackaging")
load(":lock_contract.bzl", "VARIANT_STATE_USABLE_PREFIX")

def variant_item_qname(item):
    """Return the internal name for a variant item.

    Names are package-qualified (e.g. `extra_my-app_cpu`, `package_my-app`) so they're unique
    across a workspace lock. Users don't see these: each generated repo has its own
    `_variants` flags (the item's `flag`, e.g. `extra_cpu`).
    """
    if item["kind"] == "project":
        return "package_{}".format(item["package"])
    return "{}_{}_{}".format(item["kind"], item["package"], item["name"])

def variant_set_suffix(qnames):
    """Return the canonical conflict set suffix (`_`-joined sorted qnames)."""
    return "_".join(sorted(qnames))

def split_variant_tokens(value):
    """Split a comma-separated `//_variants` string flag value into non-empty stripped tokens."""
    if not value:
        return []
    return [t.strip() for t in value.split(",") if t.strip()]

def excluded_variant_items(conflict_sets, selected):
    """Return `{qname: True}` for every variant item conflicting with an item in `selected`.

    Two distinct items conflict when they appear together in at least one set in
    `conflict_sets`.

    Args:
        conflict_sets: Iterable of lists of variant item qnames (one list per
            conflict set).
        selected: Iterable (list or dict) of selected variant item qnames.

    Returns:
        Dict `{qname: True}` of every item that conflicts with at least one item
        in `selected`.
    """
    excluded = {}
    for qnames in conflict_sets:
        for qname in selected:
            if qname not in qnames:
                continue
            for other in qnames:
                if other != qname:
                    excluded[other] = True
    return excluded

_VARIANT_TOKEN_PREFIX = "-variant-"  # `__variant_<qname>` after PEP 685 normalization

def has_variant_token(marker):
    """Return True if `marker` references an internal conflict variant token.

    Checks both the raw `__variant_` spelling and the PEP 685 canonicalized
    `-variant-` spelling so classification stays consistent even if a marker
    round-trips through `pypackaging.markers.to_string`.

    Args:
        marker: PEP 508 marker string (or empty/None).

    Returns:
        True if `marker` mentions an internal conflict variant token, else False.
    """
    if not marker:
        return False
    marker_lower = marker.lower()
    return "__variant_" in marker_lower or _VARIANT_TOKEN_PREFIX in marker_lower

def _extract_variant_token(item):
    """Return `(normalized_token, is_positive)` for an `extra ==/!= '__variant_...'` item, or None.

    Args:
        item: Parsed marker comparison tuple `(lhs, op, rhs)`.

    Returns:
        `(token, positive)` tuple, or None if `item` does not test a variant token.
    """
    lhs, op, rhs = item
    if op not in ("==", "!="):
        return None
    if lhs.type == "variable" and lhs.value == "extra" and rhs.type == "string":
        value = rhs.value
    elif rhs.type == "variable" and rhs.value == "extra" and lhs.type == "string":
        value = lhs.value
    else:
        return None
    if not value.startswith(_VARIANT_TOKEN_PREFIX):
        return None
    return (value, op == "==")

def variant_conflict_pairs(conflict_sets):
    """Build `{(token_a, token_b): True}` of mutually exclusive normalized variant tokens.

    Args:
        conflict_sets: Iterable of lists of variant qualified names.

    Returns:
        Dict of incompatible normalized variant token pairs.
    """
    pairs = {}
    for qnames in conflict_sets:
        norm = [pypackaging.utils.canonicalize_name("__variant_" + q) for q in qnames]
        for a in norm:
            for b in norm:
                if a != b:
                    pairs[(a, b)] = True
    return pairs

def marker_has_env_predicates(marker, parse_cache = None):
    """Return True if `marker` contains at least one non-variant environment predicate.

    Returns False for empty markers and for markers composed exclusively of
    internal conflict variant comparisons (`extra ==/!= '__variant_...'`).

    Args:
        marker: PEP 508 marker string (or empty/None).
        parse_cache: Optional dict memoizing `{marker: parsed_ast}`.

    Returns:
        True if `marker` tests any non-variant environment marker, else False.
    """
    if not marker:
        return False
    if not has_variant_token(marker):
        return True
    if parse_cache != None:
        tree = parse_cache.get(marker)
        if tree == None:
            tree = pypackaging.markers.parse(marker)
            parse_cache[marker] = tree
    else:
        tree = pypackaging.markers.parse(marker)
    stack = [tree]
    for _ in range(2 * len(marker) + 1):
        if not stack:
            return False
        node = stack.pop()
        for el in node:
            if type(el) == "list":
                stack.append(el)
            elif type(el) == "tuple" and _extract_variant_token(el) == None:
                return True
    fail("marker_has_env_predicates exceeded step bound: " + marker)

_FULL_VERSION_VARS = ("python_full_version", "implementation_version")
_SPECIFIER_VERSION_OPS = ("<", "<=", ">", ">=", "==", "!=", "~=")
_ASCII_WHITESPACE = " \t\n\r\f\v"

def _try_specifier_range(op, rhs_val):
    """Parse `op + rhs_val` with PEP 508 version-specifier rules and return its range, or None."""
    if op not in _SPECIFIER_VERSION_OPS:
        return None
    ver = rhs_val.strip(_ASCII_WHITESPACE)
    if not ver:
        return None
    if ver.endswith(".*"):
        if op != "==" and op != "!=":
            return None
        stem = ver[:-2]
        if not stem or stem != stem.strip() or not stem[-1].isdigit():
            return None
        v = pypackaging.version.try_parse(stem)
        if v == None or v.pre != None or v.post != None or v.dev != None or v.local != None:
            return None
    else:
        v = pypackaging.version.try_parse(ver)
        if v == None:
            return None
        if v.local != None and op != "==" and op != "!=":
            return None
        if op == "~=" and len(v.release) < 2:
            return None
    return pypackaging.specifiers.to_range(pypackaging.specifiers.parse(op + ver))

def _eval_env_leaf(leaf, markers_env, unknown_vars = None, version_range = None):
    """Evaluate a non-variant PEP 508 leaf comparison to `"T"`, `"F"`, or `"N"` (unknown)."""
    if unknown_vars == None and version_range == None:
        return "T" if pypackaging.markers.evaluate_prepared([leaf], markers_env) else "F"

    lhs, op, rhs = leaf
    lhs_var = lhs.type == "variable"
    rhs_var = rhs.type == "variable"
    if unknown_vars:
        if (lhs_var and lhs.value in unknown_vars) or (rhs_var and rhs.value in unknown_vars):
            return "N"

    if version_range != None:
        lhs_full = lhs_var and lhs.value in _FULL_VERSION_VARS
        rhs_full = rhs_var and rhs.value in _FULL_VERSION_VARS
        if lhs_full or rhs_full:
            if not lhs_full or rhs.type != "string":
                return "N"
            spec_range = _try_specifier_range(op, rhs.value)
            if spec_range == None:
                return "N"
            if pypackaging.ranges.is_subset(version_range, spec_range):
                return "T"
            if pypackaging.ranges.is_disjoint(version_range, spec_range):
                return "F"
            return "N"

    return "T" if pypackaging.markers.evaluate_prepared([leaf], markers_env) else "F"

def _fold_variant_level(
        elements,
        true_tokens,
        false_tokens,
        conflict_pairs,
        markers_env = None,
        open_token_sets = None,
        all_inactive_false = False,
        unknown_vars = None,
        version_range = None):
    """Fold one parenthesized marker level into `"T"`, `"F"`, `"V"`, or `"N"`."""
    groups = [[]]
    for e in elements:
        if e == "or":
            groups.append([])
        elif e != "and":
            groups[-1].append(e)

    results = []
    for group in groups:
        positive = {}
        negative = {}
        result = "T"
        for e in group:
            if e in ("T", "F", "V", "N"):
                if e == "F":
                    result = "F"
                    break
                if e == "V" or (e == "N" and result == "T"):
                    result = e
                continue
            tok = _extract_variant_token(e)
            if not tok:
                if markers_env != None:
                    leaf_val = _eval_env_leaf(e, markers_env, unknown_vars, version_range)
                    if leaf_val == "F":
                        result = "F"
                        break
                    if leaf_val == "N" and result == "T":
                        result = "N"
                    continue
                if result == "T":
                    result = "N"
                continue
            token, is_pos = tok
            if token in true_tokens:
                if not is_pos:
                    result = "F"
                    break
                continue
            if token in false_tokens or all_inactive_false:
                if is_pos:
                    result = "F"
                    break
                continue
            (positive if is_pos else negative)[token] = True
            result = "V"

        if result != "F":
            for token in positive:
                if token in negative:
                    result = "F"
                    break
                for other in positive:
                    if (token, other) in conflict_pairs:
                        result = "F"
                        break
                if result == "F":
                    break
        if result != "F" and open_token_sets and negative:
            for open_set in open_token_sets:
                if open_set and all([t in negative for t in open_set]):
                    result = "F"
                    break
        results.append(result)

    if "T" in results:
        return "T"
    kept = [r for r in results if r != "F"]
    if not kept:
        return "F"
    return "V" if "V" in kept else "N"

def variant_active_tokens(active_qnames, conflict_sets = None, excluded_qnames = ()):
    """Precompute active and excluded normalized variant tokens for `fold_variant_marker`.

    Args:
        active_qnames: Iterable of variant qualified names assumed active
            simultaneously (empty strings are ignored).
        conflict_sets: Optional iterable of lists of variant qualified names
            used to derive rivals excluded by `active_qnames`.
        excluded_qnames: Optional iterable (list or dict) of variant qualified
            names known to be excluded in the current configuration.

    Returns:
        Struct with `true_tokens` (`{norm_token: True}`), `false_tokens`
        (`{norm_token: True}`), and `contradicted` (True when two active
        variants conflict or an active variant is excluded).
    """
    true_tokens = {}
    false_tokens = {}
    contradicted = False
    active = [q for q in active_qnames if q]
    for q in excluded_qnames:
        if q:
            false_tokens[pypackaging.utils.canonicalize_name("__variant_" + q)] = True
    if active:
        for q in active:
            true_tokens[pypackaging.utils.canonicalize_name("__variant_" + q)] = True
        for rival in excluded_variant_items(conflict_sets or [], active).keys():
            false_tokens[pypackaging.utils.canonicalize_name("__variant_" + rival)] = True
        for token in true_tokens:
            if token in false_tokens:
                contradicted = True
                break
    return struct(
        true_tokens = true_tokens,
        false_tokens = false_tokens,
        contradicted = contradicted,
    )

def fold_variant_marker(
        marker,
        conflict_pairs = None,
        active_qnames = (),
        conflict_sets = None,
        parse_cache = None,
        active_tokens = None,
        markers_env = None,
        open_token_sets = None,
        all_inactive_false = False,
        unknown_vars = None,
        version_range = None):
    """Fold a PEP 508 marker over uv conflict variant tokens into `"T"`, `"F"`, `"V"`, or `"N"`.

    Evaluates `__variant_<qname>` comparisons under optional fixed variant
    selections (`active_qnames` and their rivals in `conflict_sets`) and folds
    contradictions from `conflict_pairs`/`conflict_sets`. When `markers_env` is
    provided, non-variant marker comparisons are also evaluated concretely.

    Args:
        marker: PEP 508 marker string (with uv conflict tokens rewritten to
            `__variant_<qname>`).
        conflict_pairs: Optional precomputed `{(token_a, token_b): True}` from
            `variant_conflict_pairs`. Computed from `conflict_sets` if omitted.
        active_qnames: Optional iterable of variant qualified names assumed
            active simultaneously (ignored when `active_tokens` is provided).
        conflict_sets: Optional iterable of lists of variant qualified names
            (used to derive rivals of `active_qnames` when `active_tokens` is
            omitted, and `conflict_pairs` when not provided).
        parse_cache: Optional dict memoizing `{marker: parsed_ast}` across calls
            to avoid repeated `pypackaging.markers.parse` calls.
        active_tokens: Optional precomputed struct from `variant_active_tokens`.
        markers_env: Optional PEP 508 environment dict (or prepared struct from
            `pypackaging.markers.prepare_environment`) used to evaluate
            non-variant leaves concretely during analysis-time satisfiability checks.
        open_token_sets: Optional list of normalized token lists for still-open
            conflict sets; negating every token in any open set folds to `"F"`.
        all_inactive_false: If True, treat every variant token absent from
            `true_tokens` as false (for closed-world variant eligibility checks).
        unknown_vars: Optional dict `{var_name: True}` of non-variant marker
            variables treated as unknown (`"N"`) even when `markers_env` is set.
        version_range: Optional `pypackaging.ranges` range covering the possible
            `python_full_version` / `implementation_version` values (used when
            an environment specifies only `X.Y` instead of an exact patch).

    Returns:
        - `"T"` if always true under the given assumptions.
        - `"F"` if unsatisfiable.
        - `"V"` if the result can still vary with an unfixed variant token.
        - `"N"` if the result depends only on non-variant environment values.
    """
    if not marker:
        return "T"
    has_variant_tok = has_variant_token(marker)
    if not has_variant_tok and markers_env == None:
        return "N"

    if parse_cache != None:
        tree = parse_cache.get(marker)
        if tree == None:
            tree = pypackaging.markers.parse(marker)
            parse_cache[marker] = tree
    else:
        tree = pypackaging.markers.parse(marker)

    prepared_env = (
        pypackaging.markers.prepare_environment(markers_env) if type(markers_env) == "dict" else markers_env
    )

    if not has_variant_tok and unknown_vars == None and version_range == None:
        return "T" if pypackaging.markers.evaluate_prepared(tree, prepared_env) else "F"

    tokens = active_tokens if active_tokens != None else variant_active_tokens(active_qnames, conflict_sets)
    if tokens.contradicted:
        return "F"
    true_tokens = tokens.true_tokens
    false_tokens = tokens.false_tokens

    pairs = conflict_pairs if conflict_pairs != None else variant_conflict_pairs(conflict_sets or [])

    stack = [[tree, 0, []]]
    for _ in range(2 * len(marker) + 1):
        frame = stack[-1]
        node = frame[0]
        if frame[1] < len(node):
            element = node[frame[1]]
            frame[1] += 1
            if type(element) == "list":
                stack.append([element, 0, []])
            else:
                frame[2].append(element)
            continue
        stack.pop()
        if stack and frame[2] and "or" not in frame[2]:
            # Flatten parenthesized conjunctions (e.g. `(A) and (B)` emitted by
            # combine_markers) so variant tokens are checked together.
            stack[-1][2].extend(frame[2])
            continue
        folded = (
            _fold_variant_level(
                frame[2],
                true_tokens,
                false_tokens,
                pairs,
                markers_env = prepared_env,
                open_token_sets = open_token_sets,
                all_inactive_false = all_inactive_false,
                unknown_vars = unknown_vars,
                version_range = version_range,
            ) if frame[2] else "T"
        )
        if not stack:
            return folded
        stack[-1][2].append(folded)
    fail("fold_variant_marker exceeded step bound: " + marker)

def decode_variant_state(raw):
    """Decode a canonical `@<ws>__state//:_state` JSON string into a dict of overrides.

    Keys are `"p:<set>"` (pin), `"d:<set>"` (default), and `"u:<set>"` (usable
    items space-separated, `""` for none; absent means `"*"`, i.e. all usable).

    Args:
        raw: Canonical JSON string from `@<ws>__state//:_state`, or `""`.

    Returns:
        Dict of `{key: value}`.
    """
    if not raw:
        return {}
    return json.decode(raw)

def merge_variant_state(current_raw, overrides):
    """Merge a repo transition's owned variant-state keys over incoming `_state`.

    Unset keys in `overrides` pass through untouched from `current_raw` so
    downstream repos (such as `<ws>__build` with its own flags or defaults)
    inherit upstream pins. Default values (`""` for `p:`/`d:`, `"*"` for `u:`)
    are omitted and keys are sorted so identical effective states always encode
    to the same canonical string for Bazel configuration deduplication.

    Args:
        current_raw: Incoming `@<ws>__state//:_state` string (may be `""`).
        overrides: Dict `{key: value}` owned by the transitioning repo.

    Returns:
        Canonical encoded `@<ws>__state//:_state` string (`""` when empty).
    """
    merged = dict(decode_variant_state(current_raw))
    for k, v in overrides.items():
        if (k.startswith(VARIANT_STATE_USABLE_PREFIX) and v == "*") or (not k.startswith(VARIANT_STATE_USABLE_PREFIX) and not v):
            merged.pop(k, None)
        else:
            merged[k] = v
    if not merged:
        return ""
    return json.encode({k: merged[k] for k in sorted(merged.keys())})
