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

def marker_mentions_variant(marker, qname):
    """Return True if `marker` contains a quoted `__variant_<qname>` token.

    Args:
        marker: PEP 508 marker string (may be `""`).
        qname: Variant item qualified name.

    Returns:
        Bool indicating whether `'__variant_<qname>'` or `"__variant_<qname>"` appears in `marker`.
    """
    if not marker:
        return False
    tok = "__variant_{}".format(qname)
    return "'{}'".format(tok) in marker or '"{}"'.format(tok) in marker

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

def _fold_variant_level(elements, true_tokens, false_tokens, conflict_pairs):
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
                if result == "T":
                    result = "N"
                continue
            token, is_pos = tok
            if token in true_tokens:
                if not is_pos:
                    result = "F"
                    break
                continue
            if token in false_tokens:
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
        results.append(result)

    if "T" in results:
        return "T"
    kept = [r for r in results if r != "F"]
    if not kept:
        return "F"
    return "V" if "V" in kept else "N"

def variant_active_tokens(active_qnames, conflict_sets = None):
    """Precompute active and excluded normalized variant tokens for `fold_variant_marker`.

    Args:
        active_qnames: Iterable of variant qualified names assumed active
            simultaneously (empty strings are ignored).
        conflict_sets: Optional iterable of lists of variant qualified names
            used to derive rivals excluded by `active_qnames`.

    Returns:
        Struct with `true_tokens` (`{norm_token: True}`), `false_tokens`
        (`{norm_token: True}`), and `contradicted` (True when two active
        variants conflict).
    """
    true_tokens = {}
    false_tokens = {}
    contradicted = False
    active = [q for q in active_qnames if q]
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

def _parse_marker_cached(marker, parse_cache):
    if parse_cache != None:
        tree = parse_cache.get(marker)
        if tree == None:
            tree = pypackaging.markers.parse(marker)
            parse_cache[marker] = tree
        return tree
    return pypackaging.markers.parse(marker)

def _has_non_variant_extra(tree, bound):
    """Return True if parsed marker `tree` tests `extra` against a non-variant value."""
    stack = [tree]
    for _ in range(bound):
        if not stack:
            return False
        node = stack.pop()
        for e in node:
            if type(e) == "list":
                stack.append(e)
            elif type(e) == "tuple":
                lhs, _op, rhs = e
                if (lhs.type == "variable" and lhs.value == "extra") or (rhs.type == "variable" and rhs.value == "extra"):
                    if _extract_variant_token(e) == None:
                        return True
    return True

def _live_variant_level(elements, conflict_pairs):
    """Reduce one marker level into `struct(fold, positive, negative)` after dropping dead pairs."""
    groups = [[]]
    for e in elements:
        if e == "or":
            groups.append([])
        elif e != "and":
            groups[-1].append(e)

    kept = []
    for group in groups:
        direct_pos = {}
        direct_neg = {}
        live_pos = {}
        live_neg = {}
        result = "T"
        for e in group:
            if type(e) == "struct":
                if e.fold == "F":
                    result = "F"
                    break
                if e.fold == "V" or (e.fold == "N" and result == "T"):
                    result = e.fold
                live_pos.update(e.positive)
                live_neg.update(e.negative)
                continue
            tok = _extract_variant_token(e)
            if not tok:
                if result == "T":
                    result = "N"
                continue
            token, is_pos = tok
            (direct_pos if is_pos else direct_neg)[token] = True
            (live_pos if is_pos else live_neg)[token] = True
            result = "V"

        if result != "F":
            for token in direct_pos:
                if token in direct_neg:
                    result = "F"
                    break
                for other in direct_pos:
                    if (token, other) in conflict_pairs:
                        result = "F"
                        break
                if result == "F":
                    break
        if result != "F":
            kept.append((result, live_pos, live_neg))

    if not kept:
        return struct(fold = "F", positive = {}, negative = {})
    for res, _pos, _neg in kept:
        if res == "T":
            return struct(fold = "T", positive = {}, negative = {})

    all_pos = {}
    all_neg = {}
    any_v = False
    for res, pos, neg in kept:
        if res == "V":
            any_v = True
        all_pos.update(pos)
        all_neg.update(neg)
    return struct(fold = "V" if any_v else "N", positive = all_pos, negative = all_neg)

def live_variant_tokens(marker, conflict_pairs = None, conflict_sets = None, parse_cache = None):
    """Return surviving variant tokens in `marker` after folding dead conflict-pair clauses.

    Args:
        marker: PEP 508 marker string (may be `""`).
        conflict_pairs: Optional precomputed `{(token_a, token_b): True}` from
            `variant_conflict_pairs`.
        conflict_sets: Optional iterable of variant qname lists used when
            `conflict_pairs` is omitted.
        parse_cache: Optional `{marker: parsed_ast}` cache.

    Returns:
        `struct(fold, positive, negative)` where `fold` is `"T"`, `"F"`, `"V"`,
        or `"N"`, and `positive` / `negative` are `{normalized_token: True}`
        dicts for tokens remaining in non-`"F"` branches.
    """
    if not marker:
        return struct(fold = "T", positive = {}, negative = {})
    marker_lower = marker.lower()
    if "__variant_" not in marker_lower and _VARIANT_TOKEN_PREFIX not in marker_lower:
        return struct(fold = "N", positive = {}, negative = {})

    pairs = conflict_pairs if conflict_pairs != None else variant_conflict_pairs(conflict_sets or [])
    tree = _parse_marker_cached(marker, parse_cache)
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
            stack[-1][2].extend(frame[2])
            continue
        reduced = _live_variant_level(frame[2], pairs) if frame[2] else struct(fold = "T", positive = {}, negative = {})
        if not stack:
            return reduced
        stack[-1][2].append(reduced)
    fail("live_variant_tokens exceeded step bound: " + marker)

def canonicalize_marker_str(marker, parse_cache = None):
    """Return the canonical `pypackaging.markers.to_string` representation of `marker`."""
    if not marker:
        return ""
    return pypackaging.markers.to_string(_parse_marker_cached(marker, parse_cache))

def simplify_variant_marker(
        marker,
        active_qnames = (),
        conflict_sets = None,
        conflict_pairs = None,
        parse_cache = None,
        active_tokens = None):
    """Simplify variant terms out of `marker` under `active_qnames` when independent of unfixed variants.

    Args:
        marker: PEP 508 marker string (may be `""`).
        active_qnames: Optional iterable of variant qualified names assumed
            active simultaneously.
        conflict_sets: Optional iterable of lists of variant qualified names
            used when `active_tokens` or `conflict_pairs` is omitted.
        conflict_pairs: Optional precomputed `{(token_a, token_b): True}` from
            `variant_conflict_pairs`.
        parse_cache: Optional `{marker: parsed_ast}` cache.
        active_tokens: Optional precomputed struct from `variant_active_tokens`.

    Returns:
        - `""` if `marker` folds to `"T"`.
        - `None` if `marker` folds to `"F"`.
        - An environment-only marker string with `__variant_` terms removed when
          `marker` folds to `"N"` and has no non-variant `extra` terms.
        - The original `marker` string otherwise (when it still depends on unfixed
          variants or contains non-variant `extra` comparisons).
    """
    if not marker:
        return ""
    marker_lower = marker.lower()
    if "__variant_" not in marker_lower and _VARIANT_TOKEN_PREFIX not in marker_lower:
        return marker
    ev = fold_variant_marker(
        marker,
        conflict_pairs = conflict_pairs,
        active_qnames = active_qnames,
        conflict_sets = conflict_sets,
        parse_cache = parse_cache,
        active_tokens = active_tokens,
    )
    if ev == "T":
        return ""
    if ev == "F":
        return None
    if ev != "N":
        return marker

    tree = _parse_marker_cached(marker, parse_cache)
    if _has_non_variant_extra(tree, 2 * len(marker) + 1):
        return marker
    if active_tokens != None:
        extras = sorted(active_tokens.true_tokens.keys())
    else:
        extras = ["__variant_" + q for q in active_qnames if q]
    res = pypackaging.markers.evaluate_partial(tree, {"extra": extras if extras else ""})
    if res == True:
        return ""
    if res == False:
        return None
    return pypackaging.markers.to_string(res)

def fold_variant_marker(
        marker,
        conflict_pairs = None,
        active_qnames = (),
        conflict_sets = None,
        parse_cache = None,
        active_tokens = None):
    """Fold a PEP 508 marker over uv conflict variant tokens into `"T"`, `"F"`, `"V"`, or `"N"`.

    Evaluates `__variant_<qname>` comparisons under optional fixed variant
    selections (`active_qnames` and their rivals in `conflict_sets`) and folds
    contradictions from `conflict_pairs`/`conflict_sets`.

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

    Returns:
        - `"T"` if always true under the given assumptions.
        - `"F"` if unsatisfiable.
        - `"V"` if the result can still vary with an unfixed variant token.
        - `"N"` if the result depends only on non-variant environment values.
    """
    if not marker:
        return "T"
    marker_lower = marker.lower()
    if "__variant_" not in marker_lower and _VARIANT_TOKEN_PREFIX not in marker_lower:
        return "N"

    tokens = active_tokens if active_tokens != None else variant_active_tokens(active_qnames, conflict_sets)
    if tokens.contradicted:
        return "F"
    true_tokens = tokens.true_tokens
    false_tokens = tokens.false_tokens

    pairs = conflict_pairs if conflict_pairs != None else variant_conflict_pairs(conflict_sets or [])

    tree = _parse_marker_cached(marker, parse_cache)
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
        folded = _fold_variant_level(frame[2], true_tokens, false_tokens, pairs) if frame[2] else "T"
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
