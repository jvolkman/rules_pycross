"""Cycle dependency reachability evaluator rule.

Determines whether a specific cycle member (`target`) is reachable from
another member (`source`) in the in-cycle dependency graph, given the
current platform's PEP 508 marker values.

Returns config_common.FeatureFlagInfo with value "true" if reachable,
"false" otherwise.

Edge format (JSON):
  {
    "alpha@1.0": [
      {"dep": "beta@2.0"},
      {"dep": "gamma@1.0", "marker": "sys_platform == 'linux'"}
    ],
    ...
  }

Each edge is either unconditional (no marker) or conditional
(marker is evaluated against the current platform).
"""

load("@pypackaging.bzl", "pypackaging")
load(
    "//pycross/private:pep508_marker_values.bzl",
    "collect_markers",
    "collect_prepared_markers",
    "marker_value_attrs",
    "with_extra",
)
load("//pycross/private:util.bzl", "parse_package_key")

# ---- BFS reachability -------------------------------------------------------

def _base_extra(markers_env):
    extra = markers_env.get("extra", "")
    if type(extra) == "list":
        return extra[0] if extra else ""
    return extra

def _prepared_node_env(markers_env, node_extra, base_extra, base_prepared, prepared_by_extra):
    prepared = prepared_by_extra.get(node_extra)
    if prepared != None:
        return prepared
    if base_prepared != None and node_extra == base_extra:
        prepared = base_prepared
    else:
        prepared = pypackaging.markers.prepare_environment(with_extra(markers_env, node_extra))
    prepared_by_extra[node_extra] = prepared
    return prepared

def _active_neighbors(edges, node, markers_env, base_extra, base_prepared, prepared_by_extra, parsed_cache):
    """Returns the list of neighbor nodes reachable from `node` given marker values.

    Args:
        edges: Dict mapping node name -> list of edge dicts.
        node: The current node name.
        markers_env: Dict of PEP 508 marker values for the current platform.
        base_extra: Base extra string of `markers_env`.
        base_prepared: Optional prepared environment matching `markers_env`.
        prepared_by_extra: Dict memoizing `{node_extra: prepared_env}` across the BFS.
        parsed_cache: Dict memoizing `{marker_str: parsed_marker}` across the BFS.

    Returns:
        A list of neighbor node name strings.
    """
    node_edges = edges.get(node, [])
    node_extra = parse_package_key(node).extra
    node_env = None
    result = []
    for edge in node_edges:
        marker_str = edge.get("marker")
        if marker_str:
            if node_env == None:
                node_env = _prepared_node_env(
                    markers_env,
                    node_extra,
                    base_extra,
                    base_prepared,
                    prepared_by_extra,
                )
            parsed_marker = parsed_cache.get(marker_str)
            if parsed_marker == None:
                parsed_marker = pypackaging.markers.parse(marker_str)
                parsed_cache[marker_str] = parsed_marker
            if not pypackaging.markers.evaluate_prepared(parsed_marker, node_env):
                continue
        result.append(edge["dep"])
    return result

def is_reachable(edges, source, target, markers, prepared_markers = None):
    """BFS to determine if `target` is reachable from `source`.

    Args:
        edges: Dict mapping node -> list of {"dep": str, "marker": optional str}.
        source: Starting node name.
        target: Target node name to search for.
        markers: Dict of PEP 508 marker values for the current platform.
        prepared_markers: Optional prepared environment from
            `pypackaging.markers.prepare_environment(markers)` to reuse when a
            node's extra matches `markers`'s base extra.

    Returns:
        True if target is reachable from source via active edges, False otherwise.
    """
    if source == target:
        return True

    base_extra = _base_extra(markers)
    prepared_by_extra = {}
    parsed_cache = {}
    visited = {source: True}
    queue = [source]

    # Iterative BFS (Starlark forbids recursion).
    # Use an index into the queue list as a dequeue pointer.
    head = 0
    for _ in range(len(edges) + 1):  # bounded by number of nodes in the graph
        if head >= len(queue):
            break
        current = queue[head]
        head += 1
        for neighbor in _active_neighbors(
            edges,
            current,
            markers,
            base_extra,
            prepared_markers,
            prepared_by_extra,
            parsed_cache,
        ):
            if neighbor == target:
                return True
            if neighbor not in visited:
                visited[neighbor] = True
                queue.append(neighbor)

    return False

# ---- rule -------------------------------------------------------------------

def _pycross_cycle_dep_needed_impl(ctx):
    edges = json.decode(ctx.attr.edges)
    markers = collect_markers(ctx)
    prepared_markers = collect_prepared_markers(ctx)
    reachable = is_reachable(
        edges,
        ctx.attr.source,
        ctx.attr.target,
        markers,
        prepared_markers = prepared_markers,
    )
    return [config_common.FeatureFlagInfo(value = "true" if reachable else "false")]

pycross_cycle_dep_needed = rule(
    implementation = _pycross_cycle_dep_needed_impl,
    doc = "Determine whether a cycle target member is reachable from a source member under current PEP 508 markers.",
    attrs = {
        "source": attr.string(
            mandatory = True,
            doc = "The cycle member to start BFS from.",
        ),
        "target": attr.string(
            mandatory = True,
            doc = "The cycle member to check reachability for.",
        ),
        "edges": attr.string(
            mandatory = True,
            doc = "JSON-encoded edge map: {node: [{dep, marker?}, ...]}.",
        ),
    } | marker_value_attrs(),
    provides = [config_common.FeatureFlagInfo],
)
