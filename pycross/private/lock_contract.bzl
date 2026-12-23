"""Cross-repository naming conventions and target/key contracts between lock repos.

Owns the shared naming conventions connecting `lock_repo_creation`, `state_repo`,
`spoke_repo`, `lock_render/*`, `thin_package_repo`, `thin_repo/*`, and
`variant_resolver`.
"""

load(":util.bzl", "parse_package_key", "sanitize_name", "underscore_name")

# ---- Repository naming -------------------------------------------------------

def state_repo_name(workspace):
    """Return the workspace control/state repository name (`<workspace>__state`)."""
    return "{}__state".format(workspace)

def spoke_repo_name(workspace, pkg_name):
    """Return the per-package spoke repository name (`<workspace>__pkg_<underscore_name>`)."""
    return "{}__pkg_{}".format(workspace, underscore_name(pkg_name))

def sdist_repo_name(workspace, pkg_key):
    """Return the versioned workspace-scoped `pycross_sdist_repo` name.

    Formats as `<ws>__sdist_<pkg>[__e_<extra>]__<version>[__<tag>]`. Using `__`
    delimiters between canonical package name (`underscore_name`, which never
    contains `__`), optional extra, sanitized version, and optional source tag
    prevents cross-package collisions (e.g. `foo@1.0` vs `foo-1@0`).

    Args:
        workspace: Workspace name.
        pkg_key: Package key in the lock (e.g. `iniconfig@2.0.0`, `foo@1!2.0~abcd1234`).

    Returns:
        Repository name string like `uv__sdist_iniconfig__2_0_0`.
    """
    parts = parse_package_key(pkg_key)
    out = "{}__sdist_{}".format(_require_repo(workspace, "sdist_repo_name"), underscore_name(parts.name))
    if parts.extra:
        out += "__e_" + underscore_name(parts.extra)
    if parts.version:
        out += "__" + sanitize_name(parts.version)
    if parts.tag:
        out += "__" + sanitize_name(parts.tag)
    return out

def build_repo_name(workspace):
    """Return the default build-tools thin repository name (`<workspace>__build`)."""
    return "{}__build".format(workspace)

def is_reserved_internal_repo_name(workspace, repo_name):
    """Return True if `repo_name` collides with an internal repo prefix owned by `workspace`."""
    return (
        repo_name == state_repo_name(workspace) or
        repo_name.startswith("{}__pkg_".format(workspace)) or
        repo_name.startswith("{}__sdist_".format(workspace))
    )

# ---- Package & flag constants ------------------------------------------------

VARIANTS_PACKAGE = "_variants"
MARKERS_PACKAGE = "_markers"

VARIANT_STATE_TARGET = "_state"
VARIANTS_STRING_FLAG_TARGET = "_variants"

# Internal sentinel markers substituted into per-workspace target maps when a
# remote wheel or covered sdist build is excluded by `pycross.environment()`.
# `spoke_repo.bzl` rewrites them to per-entry `pycross_pruned_artifact` targets
# inside each affected spoke repository.
PRUNED_WHEEL_SENTINEL = "__pycross_pruned_wheel__"
PRUNED_SDIST_SENTINEL = "__pycross_pruned_sdist__"

# Key prefixes inside the canonical `@<ws>__state//:_state` JSON payload.
VARIANT_STATE_PIN_PREFIX = "p:"
VARIANT_STATE_DEFAULT_PREFIX = "d:"
VARIANT_STATE_USABLE_PREFIX = "u:"

def variant_state_key(prefix, set_suffix):
    """Return a canonical `@<ws>__state//:_state` JSON key (`p:<set>`, `d:<set>`, or `u:<set>`)."""
    return prefix + set_suffix

def _require_repo(repo, helper_name):
    if not repo:
        fail("{} requires a non-empty repository name".format(helper_name))
    return repo

def marker_match_target_name(eval_name):
    """Return the matching config_setting name `<eval_name>_match`."""
    return "{}_match".format(eval_name)

def constraint_setting_name(constraint):
    """Return the constraint config_setting name `is_<constraint>`."""
    return "is_{}".format(constraint)

def unselected_target_name(set_suffix):
    """Return the unselected conflict-set config_setting name `_unselected_<set_suffix>`."""
    return "_unselected_{}".format(set_suffix)

def variants_flag_label(repo_name, flag = VARIANTS_STRING_FLAG_TARGET):
    """Return `@<repo_name>//_variants:<flag>`."""
    return "@{}//{}:{}".format(_require_repo(repo_name, "variants_flag_label"), VARIANTS_PACKAGE, flag)

# ---- State repository labels (`@<ws>__state`) --------------------------------

def state_target_label(state_repo, target):
    """Return cross-repo `@<state_repo>//:<target>`."""
    return "@{}//:{}".format(_require_repo(state_repo, "state_target_label"), target)

def state_flag_label(state_repo):
    """Return cross-repo `@<state_repo>//:_state`."""
    return state_target_label(state_repo, VARIANT_STATE_TARGET)

def state_variant_state_label(state_repo):
    """Return cross-repo `@<state_repo>//:_variant_state`."""
    return state_target_label(state_repo, "_variant_state")

def state_constraint_label(state_repo, constraint):
    """Return cross-repo `@<state_repo>//:is_<constraint>`."""
    return state_target_label(state_repo, constraint_setting_name(constraint))

def state_unselected_label(state_repo, set_suffix):
    """Return cross-repo `@<state_repo>//:_unselected_<set_suffix>`."""
    return state_target_label(state_repo, unselected_target_name(set_suffix))

def state_reset_bzl_label(state_repo):
    """Return cross-repo `@<state_repo>//:reset.bzl`."""
    return state_target_label(state_repo, "reset.bzl")

# ---- Thin member local marker/constraint labels (`//_markers:...`) -----------

def member_marker_match_label(eval_name):
    """Return repo-local `//_markers:<eval_name>_match`."""
    return "//{}:{}".format(MARKERS_PACKAGE, marker_match_target_name(eval_name))

def pin_resolver_name(sig_hash):
    """Return the deduplicated `pycross_pin_resolver` target name `_pin_<hash>`."""
    return "_pin_{}".format(sig_hash)

def pin_slot_setting_name(resolver_name, slot_idx):
    """Return the slot config_setting target name `<resolver>_<slot_idx>`."""
    return "{}_{}".format(resolver_name, slot_idx)

def pin_no_variant_setting_name(resolver_name, set_idx):
    """Return the no-variant config_setting target name `<resolver>_nv_<set_idx>`."""
    return "{}_nv_{}".format(resolver_name, set_idx)

def pin_omitted_setting_name(resolver_name):
    """Return the marker-omitted config_setting target name `<resolver>_omitted`."""
    return "{}_omitted".format(resolver_name)

def pin_mm_slot_eval_name(resolver_name, slot_idx):
    """Return the modules_mapping slot projection target name `<resolver>_mm_<slot_idx>_eval`."""
    return "{}_mm_{}_eval".format(resolver_name, slot_idx)

def pin_mm_slot_setting_name(resolver_name, slot_idx):
    """Return the modules_mapping slot config_setting target name `<resolver>_mm_<slot_idx>`."""
    return "{}_mm_{}".format(resolver_name, slot_idx)

def member_pin_slot_label(resolver_name, slot_idx):
    """Return repo-local `//_markers:<resolver>_<slot_idx>`."""
    return "//{}:{}".format(MARKERS_PACKAGE, pin_slot_setting_name(resolver_name, slot_idx))

def member_pin_no_variant_label(resolver_name, set_idx):
    """Return repo-local `//_markers:<resolver>_nv_<set_idx>`."""
    return "//{}:{}".format(MARKERS_PACKAGE, pin_no_variant_setting_name(resolver_name, set_idx))

def member_pin_omitted_label(resolver_name):
    """Return repo-local `//_markers:<resolver>_omitted`."""
    return "//{}:{}".format(MARKERS_PACKAGE, pin_omitted_setting_name(resolver_name))

def member_pin_mm_slot_label(resolver_name, slot_idx):
    """Return repo-local `//_markers:<resolver>_mm_<slot_idx>`."""
    return "//{}:{}".format(MARKERS_PACKAGE, pin_mm_slot_setting_name(resolver_name, slot_idx))

# ---- Spoke repository target names & labels (`@<ws>__pkg_<name>`) ------------

def _slot_sfx(slot):
    return "_" + slot if slot else ""

def spoke_pkg_target(slot = "", extra = ""):
    """Return version-free public library target name (`pkg[_<slot>]` or `[<extra>][_<slot>]`)."""
    base = "[{}]".format(extra) if extra else "pkg"
    return base + _slot_sfx(slot)

def spoke_versioned_lib_target(pkg_key):
    """Return the versioned `pycross_wheel_library` target name inside a spoke repo.

    Uses `<version>[~<tag>][[<extra>]]` (e.g. `1.17.0`, `2.7.0+cu124`,
    `2.9.1~aaaa1111`, `1.0.0[extra]`) when the version starts with a digit so
    `aquery`/`cquery`, `bazel-out` paths, and stack traces display the locked
    version without repeating the package name or adding extra Bazel packages.
    Falls back to `pkg@<version>...` when the version is empty, contains `/`, or
    does not start with a digit so it never collides with fixed spoke targets.

    Args:
        pkg_key: Package key in the lock (e.g. `six@1.17.0`, `torch@2.9.1~aaaa1111`).

    Returns:
        Versioned target name string inside `@<ws>__pkg_<name>`.
    """
    parts = parse_package_key(pkg_key)
    ver_tag = "{}~{}".format(parts.version, parts.tag) if parts.tag else parts.version
    suffix = "[{}]".format(parts.extra) if parts.extra else ""
    if ver_tag and "0" <= ver_tag[0] and ver_tag[0] <= "9" and "/" not in ver_tag:
        return ver_tag + suffix
    return "pkg@{}{}".format(ver_tag, suffix)

def spoke_raw_target(slot = "", extra = ""):
    """Return version-free raw library target name (`_raw[_<slot>]` or `_raw_[<extra>][_<slot>]`)."""
    base = "_raw_[{}]".format(extra) if extra else "_raw"
    return base + _slot_sfx(slot)

def spoke_wheel_target(slot = "", extra = ""):
    """Return version-free `pycross_wheel_dir` target name (`wheel[_<slot>]`)."""
    base = "wheel_[{}]".format(extra) if extra else "wheel"
    return base + _slot_sfx(slot)

def spoke_wheel_sel_target(slot = "", extra = ""):
    """Return internal wheel-selector alias target name (`_wheel_sel[_<slot>]`)."""
    base = "_wheel_sel_[{}]".format(extra) if extra else "_wheel_sel"
    return base + _slot_sfx(slot)

def spoke_install_sel_target(slot = "", extra = ""):
    """Return internal wheel-install selector alias target name (`_install_sel[_<slot>]`)."""
    base = "_install_sel_[{}]".format(extra) if extra else "_install_sel"
    return base + _slot_sfx(slot)

def spoke_sdist_install_target(slot = "", extra = ""):
    """Return internal spoke-local dep-free sdist wheel install target name (`_sdist_install[_<slot>]`)."""
    base = "_sdist_install_[{}]".format(extra) if extra else "_sdist_install"
    return base + _slot_sfx(slot)

def spoke_patched_sdist_wheel_target(slot = "", extra = ""):
    """Return internal patched sdist wheel target name (`_patched_sdist_wheel[_<slot>]`)."""
    base = "_patched_sdist_wheel_[{}]".format(extra) if extra else "_patched_sdist_wheel"
    return base + _slot_sfx(slot)

def wheel_install_target_name(precompile = ""):
    """Return the dep-free install target name inside `pycross_wheel_file`.

    Args:
        precompile: Per-package precompile mode (`""`, `"auto"`, `"enabled"`, or `"disabled"`).

    Returns:
        Target name string (`"install"`, `"install_precompile"`, or `"install_no_precompile"`).
    """
    if precompile == "enabled":
        return "install_precompile"
    if precompile == "disabled":
        return "install_no_precompile"
    return "install"

def spoke_sdist_target(slot = "", extra = ""):
    """Return version-free sdist alias target name (`sdist[_<slot>]`)."""
    base = "sdist_[{}]".format(extra) if extra else "sdist"
    return base + _slot_sfx(slot)

def spoke_dist_info_target(slot = "", extra = ""):
    """Return version-free dist_info target name (`dist_info[_<slot>]`)."""
    base = "dist_info_[{}]".format(extra) if extra else "dist_info"
    return base + _slot_sfx(slot)

def spoke_wheel_available_target(slot = "", extra = ""):
    """Return version-free wheel availability config_setting name (`_wheel_available[_<slot>]`)."""
    base = "_wheel_available_[{}]".format(extra) if extra else "_wheel_available"
    return base + _slot_sfx(slot)

def spoke_sdist_deps_target(slot = "", extra = ""):
    """Return version-free sdist runtime deps proxy target name (`_sdist_deps[_<slot>]`)."""
    base = "_sdist_deps_[{}]".format(extra) if extra else "_sdist_deps"
    return base + _slot_sfx(slot)

def spoke_reset_gate_target(slot = "", extra = ""):
    """Return version-free caller-facing reset gate target name (`_reset_gate[_<slot>]`)."""
    base = "_reset_gate_[{}]".format(extra) if extra else "_reset_gate"
    return base + _slot_sfx(slot)

def spoke_raw_reset_gate_target(slot = "", extra = ""):
    """Return version-free cycle-member raw reset gate target name (`_raw_reset_gate[_<slot>]`)."""
    base = "_raw_reset_gate_[{}]".format(extra) if extra else "_raw_reset_gate"
    return base + _slot_sfx(slot)

def spoke_scc_reset_gate_target(slot = "", extra = ""):
    """Return version-free cycle-SCC aggregate reset gate target name (`_scc_reset_gate[_<slot>]`)."""
    base = "_scc_reset_gate_[{}]".format(extra) if extra else "_scc_reset_gate"
    return base + _slot_sfx(slot)

def spoke_hook_target(slot = ""):
    """Return version-free hook target alias name (`pkg[_<slot>]`) inside a spoke `<subdir>/`."""
    return "pkg" + _slot_sfx(slot)

def spoke_target_label(spoke_repo, target, current_spoke = ""):
    """Return `:<target>` if `spoke_repo == current_spoke`, else `@<spoke_repo>//:<target>`."""
    if current_spoke and spoke_repo == current_spoke:
        return ":" + target
    return "@{}//:{}".format(_require_repo(spoke_repo, "spoke_target_label"), target)

def cycle_node_key(pkg_key, slot = ""):
    """Return a version-free node/slot key preserving `.extra` for `parse_package_key`.

    Formats single-version keys as `name` / `name[extra]` and multi-version
    fork slots as `name@s0` / `name[extra]@s0`.

    Args:
        pkg_key: Package key in the lock.
        slot: Fork slot string (`""` or `"s0"`, `"s1"`, ...).

    Returns:
        Version-free node/slot key string.
    """
    parts = parse_package_key(pkg_key)
    base = "{}[{}]".format(parts.name, parts.extra) if parts.extra else parts.name
    return "{}@{}".format(base, slot) if slot else base

def slot_key_id(slot_key):
    """Return a collision-free Bazel target identifier for a version-free `slot_key`.

    Uses `__` delimiters between canonical package name, optional extra, and
    optional fork slot so e.g. `foo@s0` (`foo__s0`) never collides with
    `foo-s0` (`foo_s0`).

    Args:
        slot_key: Version-free slot key (`foo`, `foo@s0`, `foo[opt]`, `foo[opt]@s1`).

    Returns:
        Collision-free Bazel target identifier string.
    """
    parts = parse_package_key(slot_key)
    out = underscore_name(parts.name)
    if parts.extra:
        out += "__e_" + underscore_name(parts.extra)
    if parts.version:
        out += "__" + parts.version
    return out

def spoke_slot_label(workspace_name, slot_key, kind = "pkg", subdir = ""):
    """Resolve a version-free `slot_key` (`name([extra])[@slot]`) to its spoke target label.

    Args:
        workspace_name: Workspace name.
        slot_key: Version-free slot key (`foo`, `foo@s0`, `foo[opt]`, `foo[opt]@s1`).
        kind: Target role (`"pkg"`, `"raw"`, `"wheel"`, `"sdist"`, `"dist_info"`,
            `"wheel_available"`, or `"hook"`).
        subdir: Spoke hook subdirectory when `kind == "hook"` (e.g. `"_cargo"`).

    Returns:
        Cross-repo label string `@<ws>__pkg_<name>//:<target>` (or `//<subdir>:<target>`).
    """
    _require_repo(workspace_name, "spoke_slot_label")
    parts = parse_package_key(slot_key)
    spoke = spoke_repo_name(workspace_name, parts.name)
    slot = parts.version
    extra = parts.extra
    if kind == "pkg":
        return "@{}//:{}".format(spoke, spoke_pkg_target(slot, extra))
    if kind == "raw":
        return "@{}//:{}".format(spoke, spoke_raw_target(slot, extra))
    if kind == "wheel":
        return "@{}//:{}".format(spoke, spoke_wheel_target(slot, extra))
    if kind == "sdist":
        return "@{}//:{}".format(spoke, spoke_sdist_target(slot, extra))
    if kind == "dist_info":
        return "@{}//:{}".format(spoke, spoke_dist_info_target(slot, extra))
    if kind == "wheel_available":
        return "@{}//:{}".format(spoke, spoke_wheel_available_target(slot, extra))
    if kind == "hook":
        return "@{}//{}:{}".format(spoke, subdir, spoke_hook_target(slot))
    fail("Unknown spoke label kind: {}".format(kind))

# ---- Package structure & wheel directory helpers -----------------------------

def is_extras_proxy(pkg_key, pkg):
    """Return True if `pkg_key` is an extras-only proxy (extra key with no own wheels).

    Args:
        pkg_key: Package key in the lock (or version-free slot key).
        pkg: Package dict from the lock (or slimmed thin-repo package dict).

    Returns:
        Bool indicating whether `pkg_key` is an extras proxy delegating to its base package.
    """
    if "extras_proxy" in pkg:
        return pkg["extras_proxy"]
    return not pkg.get("wheel_candidates") and bool(parse_package_key(pkg_key).extra)

def whldir_name(pkg_key):
    """Return the deterministic `<pkg>-<version>[~<tag>].whldir` TreeArtifact directory name.

    Args:
        pkg_key: Base package key in the lock.

    Returns:
        Directory name string (e.g. `typing_extensions-4.12.2.whldir`).
    """
    parts = parse_package_key(pkg_key)
    ver_with_tag = "{}~{}".format(parts.version, parts.tag) if parts.tag else parts.version
    return "{}-{}.whldir".format(underscore_name(parts.name), ver_with_tag)

def patched_whldir_name(pkg_key):
    """Return a distinct TreeArtifact directory name for `pycross_patch_wheel` (`_patched_<whldir>`)."""
    return "_patched_" + whldir_name(pkg_key)
