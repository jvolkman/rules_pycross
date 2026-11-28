"""Leaf helpers for package_repo_hook dispatch across spoke and state repos.

Kept separate from `state_repo.bzl` so `spoke_repo.bzl` loads only
`@pycross_backends//:package_repo_dispatch.bzl` and does not depend on
`@pycross_backends//:registry.bzl`.
"""

load("@pycross_backends//:package_repo_dispatch.bzl", "PACKAGE_REPO_HOOKS", "PACKAGE_REPO_HOOK_SUBDIRS")

# Backwards-compat fallback for older backend_maturin releases registered before
# `package_repo_hook_subdir` existed on `backends.register`.
LEGACY_CARGO_HOOK_BACKENDS = ("maturin_build", "setuptools_rust_build")

def is_spoke_hook_backend(backend_name, hook_subdirs = None):
    """Return True if `backend_name` declares a spoke-scoped hook subdirectory.

    Args:
        backend_name: Registered build backend rule name.
        hook_subdirs: Optional dict overriding `PACKAGE_REPO_HOOK_SUBDIRS`.

    Returns:
        Bool indicating whether this backend's hook runs inside each spoke repo.
    """
    subdirs = PACKAGE_REPO_HOOK_SUBDIRS if hook_subdirs == None else hook_subdirs
    if subdirs.get(backend_name):
        return True
    return backend_name in LEGACY_CARGO_HOOK_BACKENDS and backend_name not in subdirs

def spoke_hook_backend_subdirs(hooks = None, hook_subdirs = None):
    """Map each spoke-scoped hook backend name to its target subdirectory name.

    Args:
        hooks: Optional dict of `{backend_name: hook_fn}` (defaults to `PACKAGE_REPO_HOOKS`).
        hook_subdirs: Optional dict of `{backend_name: subdir}` (defaults to `PACKAGE_REPO_HOOK_SUBDIRS`).

    Returns:
        Dict mapping spoke-scoped `backend_name -> subdir` (e.g. `{"maturin_build": "_cargo"}`).
    """
    hooks = PACKAGE_REPO_HOOKS if hooks == None else hooks
    subdirs = PACKAGE_REPO_HOOK_SUBDIRS if hook_subdirs == None else hook_subdirs
    result = {}
    for backend_name in sorted(hooks.keys()):
        subdir = subdirs.get(backend_name)
        if subdir:
            result[backend_name] = subdir
        elif backend_name in LEGACY_CARGO_HOOK_BACKENDS and backend_name not in subdirs:
            result[backend_name] = "_cargo"
    return result

def run_package_repo_hooks(hooks, packages_info, override_configs):
    """Run registered package_repo hooks, deduplicating backends that share a hook function.

    Args:
        hooks: Dict mapping backend_name -> hook_fn.
        packages_info: Dict of normalized_name -> `{"versions": [struct(...)]}`.
        override_configs: Dict of pkg_spec -> `{backend_name: backend_attrs}`.

    Returns:
        Dict mapping relative output path (`"dir/filename"`) -> file content.
    """
    grouped_hooks = []  # list of (hook_fn, [backend_names])
    for backend_name, hook_fn in sorted(hooks.items()):
        found = False
        for idx, entry in enumerate(grouped_hooks):
            if entry[0] == hook_fn:
                grouped_hooks[idx] = (entry[0], entry[1] + [backend_name])
                found = True
                break
        if not found:
            grouped_hooks.append((hook_fn, [backend_name]))

    hook_files = {}  # "dir/filename" -> [content, ...]
    for hook_fn, backend_names in grouped_hooks:
        backend_overrides = {}
        for pkg_spec, backends in override_configs.items():
            merged_attrs = {}
            matched = False
            for backend_name in backend_names:
                if backend_name in backends:
                    matched = True
                    merged_attrs.update(backends[backend_name])
            if matched:
                backend_overrides[pkg_spec] = merged_attrs

        if not backend_overrides:
            continue

        results = hook_fn(packages_info, backend_overrides)
        for result in results:
            for filename, content in result.files.items():
                path = "{}/{}".format(result.dir, filename)
                hook_files.setdefault(path, []).append(content)

    return {path: "\n".join(contents) for path, contents in hook_files.items()}
