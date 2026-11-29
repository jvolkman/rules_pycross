"""Case-sensitive glob matching in Starlark matching Python's `fnmatch.fnmatchcase`."""

def _parse_char_class(stuff):
    singles = {}
    ranges = []
    i = 0
    n = len(stuff)
    for _ in range(n):
        if i >= n:
            break
        if i + 2 < n and stuff[i + 1] == "-":
            lo = stuff[i]
            hi = stuff[i + 2]
            if lo <= hi:
                ranges.append((lo, hi))
            i += 3
        else:
            singles[stuff[i]] = True
            i += 1
    return (singles, ranges)

def _match_char_class(ch, spec):
    negated, singles, ranges = spec
    matched = ch in singles
    if not matched:
        for lo, hi in ranges:
            if lo <= ch and ch <= hi:
                matched = True
                break
    return (not matched) if negated else matched

def _compile_fnmatch(pattern):
    tokens = []
    i = 0
    n = len(pattern)
    for _ in range(n):
        if i >= n:
            break
        ch = pattern[i]
        if ch == "*":
            if not tokens or tokens[-1][0] != "*":
                tokens.append(("*", None))
            i += 1
        elif ch == "?":
            tokens.append(("?", None))
            i += 1
        elif ch == "[":
            j = i + 1
            negated = False
            if j < n and pattern[j] == "!":
                negated = True
                j += 1
            start = j
            if j < n and pattern[j] == "]":
                j += 1
            close = pattern.find("]", j)
            if close == -1:
                tokens.append(("lit", "["))
                i += 1
            else:
                singles, ranges = _parse_char_class(pattern[start:close])
                tokens.append(("cls", (negated, singles, ranges)))
                i = close + 1
        else:
            tokens.append(("lit", ch))
            i += 1
    return tokens

def compile_glob(pattern):
    """Pre-compile an `fnmatchcase` pattern with fast paths for common glob shapes.

    Args:
        pattern: Glob pattern string (`*`, `?`, `[seq]`, `[!seq]`).

    Returns:
        An opaque compiled pattern struct for `match_compiled_glob`.
    """
    ends_with_star = pattern.endswith("*")
    if "?" not in pattern and "[" not in pattern:
        if "*" not in pattern:
            return struct(kind = "exact", value = pattern, ends_with_star = False)
        parts = pattern.split("*")
        non_empty = [p for p in parts if p]
        if not non_empty:
            return struct(kind = "any", ends_with_star = True)
        if len(non_empty) == 1:
            starts_with_star = pattern.startswith("*")
            if not starts_with_star and ends_with_star:
                return struct(kind = "prefix", value = non_empty[0], ends_with_star = True)
            if starts_with_star and not ends_with_star:
                return struct(kind = "suffix", value = non_empty[0], ends_with_star = False)
            if starts_with_star and ends_with_star:
                return struct(kind = "contains", value = non_empty[0], ends_with_star = True)
        if len(non_empty) == 2 and not pattern.startswith("*") and not ends_with_star:
            return struct(
                kind = "prefix_suffix",
                prefix = non_empty[0],
                suffix = non_empty[1],
                min_len = len(non_empty[0]) + len(non_empty[1]),
                ends_with_star = False,
            )
    return struct(kind = "tokens", tokens = _compile_fnmatch(pattern), ends_with_star = ends_with_star)

def match_compiled_glob(name, compiled):
    """Match `name` against a pattern returned by `compile_glob`.

    Args:
        name: String to test.
        compiled: Struct returned by `compile_glob`.

    Returns:
        True if `name` matches `compiled`, False otherwise.
    """
    kind = compiled.kind
    if kind == "exact":
        return name == compiled.value
    if kind == "any":
        return True
    if kind == "prefix":
        return name.startswith(compiled.value)
    if kind == "suffix":
        return name.endswith(compiled.value)
    if kind == "contains":
        return compiled.value in name
    if kind == "prefix_suffix":
        return (
            len(name) >= compiled.min_len and
            name.startswith(compiled.prefix) and
            name.endswith(compiled.suffix)
        )
    tokens = compiled.tokens
    m = len(tokens)
    dp = [False] * (m + 1)
    dp[0] = True
    for j in range(m):
        if dp[j] and tokens[j][0] == "*":
            dp[j + 1] = True
    for ch in name.elems():
        next_dp = [False] * (m + 1)
        for j in range(m):
            if not dp[j]:
                continue
            tkind, val = tokens[j]
            if tkind == "*":
                next_dp[j] = True
            elif tkind == "?":
                next_dp[j + 1] = True
            elif tkind == "lit":
                if ch == val:
                    next_dp[j + 1] = True
            elif _match_char_class(ch, val):
                next_dp[j + 1] = True
        for j in range(m):
            if next_dp[j] and tokens[j][0] == "*":
                next_dp[j + 1] = True
        dp = next_dp
    return dp[m]

def fnmatchcase(name, pattern):
    """Case-sensitive glob matcher matching Python's `fnmatch.fnmatchcase`.

    Args:
        name: String to test.
        pattern: Glob pattern string (`*`, `?`, `[seq]`, `[!seq]`).

    Returns:
        True if `name` matches `pattern`, False otherwise.
    """
    return match_compiled_glob(name, compile_glob(pattern))
