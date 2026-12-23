# `rules_pycross` Changelog

All notable changes to this project will be documented in this file.

## [Unreleased]

### Changed

- **Defer remote wheel repository fetches past `bazel query`.** Spoke targets now
  reference downloaded `pycross_wheel_file` repositories as label strings (a
  plain string for a single universal wheel, or a `select()` across candidates)
  resolved through an analysis-time `label_flag` transition that resets on
  entry, so `bazel query 'deps(...)'` no longer lists or downloads remote `w_*`
  wheel repositories (use `bazel fetch <target>` or `bazel cquery` instead of
  `bazel fetch $(bazel query ...)`). `cquery`, `build`, `fetch <target>`, and
  `vendor <target>` still resolve only the selected wheel; `local_wheels`
  repositories stay eager, sdist targets stay visible, and query-based change
  detection still observes lockfile updates through the wheel repository label
  digest. Remote wheel patch files are attached directly (as a list for a single
  universal wheel, or via `select()` across candidates) so `query` still tracks
  edits, and must be exported with public visibility (for example, via
  `exports_files([...])`), matching sdist patches.

- **`modules_mapping` reads the modules of built packages from the installed
  wheel.** For a package whose `site_paths` are not exact (built from an sdist
  or by a `build_target`, without a `site_paths` annotation), the mapping used
  the repo-time guess, or had no entry at all. `pycross_wheel_library` now
  records the paths that its install action finds
  (`PycrossPackageInfo.installed_site_paths`) and `pycross_modules_mapping`
  reads them, so building `:modules_mapping` builds those packages. Annotate
  `site_paths` to name the modules without the build.

- **Resolve marker-omitted library targets to an empty `py_library`.** When every
  active PEP 508 environment marker on a pin evaluates to false for the target
  environment, library targets (`:pkg`, `:[extra]`, `:[]`) now resolve to an empty
  `py_library` instead of failing or installing the package regardless of its
  marker. This matches `uv` and `pip` omission semantics so targets with guarded
  imports still run under `bazel test //...` without leaking off-marker packages
  onto `sys.path`. Conflict-variant exclusions, missing wheels on matching
  packages, and file targets (`:wheel`, `:dist_info`, `:sdist`) remain
  incompatible (`no_match_error`).

## [2.3.0]

### Added

- **`//pycross/settings:precompile_invalidation_mode` flag.** Controls PEP 552
  `.pyc` invalidation (`"auto"`, `"checked_hash"`, or `"unchecked_hash"`) so
  target fastbuild and exec opt installs share one cache entry under path
  mapping.
- **`source` attribute on `package()` annotations (#454).** Disambiguates
  packages that share a canonical name and version across multiple sources (such
  as distinct registries, URLs, or local paths). Pass an exact source URL or
  path to target one source, or `source = "*"` to apply an annotation to every
  source of that version.
- **Optional `sha256` hashes on unhashed lockfile entries (#475).** `uv.lock`,
  `pdm.lock`, and `poetry.lock` entries without a `sha256` hash now translate
  and resolve instead of failing. Downloads without a lockfile hash emit a
  fetch-time warning, mark their repository rules `reproducible = False`, and
  verify against index-advertised Simple API hashes when available.
- **Custom backend override and build helpers (#462).** `pycross/backend.bzl`
  exports `CORE_OVERRIDE_ATTRS`, `CC_OVERRIDE_ATTRS`, `COMMON_TOOLCHAINS`,
  `run_wheel_build`, `make_wheel_tool_aspect`, `extract_wheel_tools`,
  `PycrossExtractedToolInfo`, and `merge_backend_overrides`;
  `encode_build_system_attrs` forwards custom override attributes dynamically;
  `backends.register(package_repo_hook_subdir = ...)` lets third-party backends
  expose hook aliases such as `_cargo` in thin repos; and
  `backends.register(sdist_hook_files = ...)` extracts matching sdist files
  into `result.hook_files_dir` during inspection for sdist hooks.
- **`config_settings` on `pep517_build`** joins the common build attributes
  shared by all backends.
- **`PycrossBuildExecRuntimeInfo.bytecode_cache_tag`** exposes the target
  interpreter's PEP 3147 bytecode cache tag (e.g. `cpython-314`).
- **Lock translator support (#483, #485)** for transitive PEP 735
  `{include-group = ...}`, Poetry `[tool.poetry.extras]`, PDM multi-project
  `projects = ["*"]`, PDM 4.6.0 per-extra dependency markers
  (`pdm-project/pdm#2638`, splitting multi-extra `pdm.lock` entries into
  per-extra packages with self-referencing extra support while preserving
  compatibility with older `< 4.6.0` locks), and PEP 751 `pylock.toml`
  top-level `dependency-groups`, `default-groups`, and `extras` (including
  standalone `pylock.toml` files without `pyproject.toml`).
- **`null` values in `PYCROSS_ENV_VARS_FILE`** let pre-build hooks delete
  environment keys without dropping unrelated entries.
- **Optional `rules_rust` toolchain in `pycross_generate_cargo_lock`**, plus
  `setuptools-rust` and `.zip` sdist support.

### Changed

- **Hub-and-spoke per-package repository layout (#443).** Replaces the
  monolithic `@<ws>__pkgs` repository with a version-free workspace control hub
  (`@<ws>__state`) plus one spoke repository per canonical package
  (`@<ws>__pkg_<underscore_name>`). Thin member repos (`@<repo>//<pkg>`) and
  spoke aliases (`:pkg`, `:pkg_s0`, `:_raw`, ...) stay version-free via
  deterministic fork slots while each spoke's underlying `pycross_wheel_library`
  target keeps its versioned name (`:<version>[~<tag>]`), so a routine
  single-package version bump regenerates and re-fetches only the bumped
  package's spoke repo and its new wheel/sdist download repo while keeping
  `@<ws>__state`, thin member repos, and all unchanged package spokes and
  `pypi_*` download repos cached. Global remote file repos
  (`pypi_<sanitized_key>`) remain cross-workspace deduplicated and share
  `--repo_contents_cache` entries across workspaces. (Bazel's extension-wide `RepositoryMappingValue` still triggers package
  reloading when versioned `pypi_*` / `<ws>__sdist_*` repo names change;
  upstream per-entry tracking is in progress in `bazelbuild/bazel#32797`.)
  - Sdist build repositories are renamed from `<ws>__pkgs_sdist_<key>` to
    `<ws>__sdist_<pkg>__<version>`.
  - Resolution-marker `config_setting` targets move into each thin repo's
    `//_markers` package and use content-hashed names (`is_res_<hash>`) instead
    of `is_res_<name>_<ver>`.
  - User lock repo names that collide with reserved internal prefixes
    (`<ws>__state`, `<ws>__pkg_*`, `<ws>__sdist_*`) now fail up front.
  - **Backend authors (`package_repo_hook`):** Hooks with a non-empty
    `package_repo_hook_subdir` (and legacy cargo hooks) now run per package
    spoke rather than once per workspace. Each invocation receives only that
    spoke's package in `packages_info`, sees a `//_sdist:<pkg_key>` shim, and
    must emit a target named `<pkg_key>` or `<name>@<version>` so the spoke can
    expose a version-free alias for thin repos. Hooks with an empty
    `package_repo_hook_subdir` run in `@<ws>__state` and receive only the
    packages matched by their overrides.
- **Per-repo direct extras aggregation (#478).** Bare `@repo//<pkg>` targets now
  aggregate only the extras directly pinned for `<pkg>` in that repo's
  `pyproject.toml` (including extras hoisted from local workspace members),
  replacing workspace-wide `<pkg>[_all_]@<ver>` aggregates that previously
  leaked extras and conflicting dependency versions across members and conflict
  variants. Variant- and marker-gated direct extras attach conditionally without
  triggering `no_match_error` or `_no_variant` when unselected, multi-version
  pins isolate extras per version, and `<pkg>:[]` is emitted only when `<pkg>`
  has direct extras. Targets that depended only on bare `@repo//<pkg>` while
  relying on an extra requested transitively by another third-party dependency
  should declare `<pkg>[<extra>]` in `pyproject.toml` (then depend on
  `@repo//<pkg>` or `@repo//<pkg>:[<extra>]`) or depend on the requesting
  package.
- **PDM extras modeled as separate package targets.** PDM lock translation now
  models `pkg[extra]` as a separate package target matching `uv` and Poetry, so
  `@repo//pkg:[]` and transitive dependencies on bare `pkg` no longer inherit
  extra dependencies.
- **`native_deps` transitive `linkopts` propagation (#474).** On POSIX toolchains,
  transitive `linkopts` and `additional_linker_inputs` from `native_deps` now
  forward verbatim to sdist links (both extension links and feature-probe
  executables) before rule-level `linkopts`, while preserving relative runtime
  paths (`-rpath`, `-install_name`, `-soname`). Flags incompatible with Python
  extensions (such as `-Wl,-z,defs`, symbol-hiding version scripts, or
  `-static`) are not filtered, matching `cc_binary(linkshared = True)`. Native
  MSVC builds do not forward them.
- **External path editables excluded from `projects = ["*"]` (#476).** Workspace
  member discovery in `uv` and PDM now honors `[manifest].members` (for `uv`)
  and skips editable or virtual paths outside the lockfile directory (such as
  `../`, absolute, or Windows drive-letter paths).
- **Sdist-built package imports.** Under `venvs_site_packages=yes`, sdist-built
  packages now stay on `sys.path` instead of using repo-time layout guesses for
  venv symlinks unless `site_paths` is explicitly annotated; exact and annotated
  `site_paths` are checked at wheel install time under `venvs_site_packages=yes`
  (paths that don't exist in the built wheel fail the build).
- **Testonly propagation for local workspace members.** Third-party dependencies
  reached only through a testonly local member or path dependency become
  testonly pins (`all_testonly_requirements`), and `["*", "group:*;testonly"]`
  now honors `;testonly`.
- **Per-repo bundling for graphless `pylock.toml` environments (#485).**
  Replaced spoke-level `_link_through_hub()` synthetic cycles for graphless
  PEP 751 `pylock.toml` locks (and PDM orphan fallbacks) with repo-local
  `//:_env` bundling in `thin_package_repo`, eliminating multi-repo Bazel
  cycles and dev-dependency leakage across repos while excluding sdist-fallback
  packages from `<ws>__build`'s `//:_env`.
- **Isolated `HOME` and `XDG_CACHE_HOME` in sdist builds (#487).** Source
  builds now default `HOME` to `<temp_dir>/home`, `XDG_CACHE_HOME` to
  `<temp_dir>/home/.cache`, and `USERPROFILE` to `<temp_dir>/home` on Windows
  (overridable via `build_env`), preventing build scripts that expand `~` (such
  as `triton`) from hitting read-only host home directories under sandboxing or
  leaking host state locally.
- **Native `linux_<arch>` wheel preference and dependency bumps (#408, #439,
  #444, #486).** `linux_<arch>` wheels now rank ahead of `manylinux_*` and
  `musllinux_*` tags (matching upstream `packaging` via `pypackaging.bzl`
  0.4.1). Bumped `toml.bzl` to `0.6.1`, `repairwheel` to `0.8.1`, `packaging`
  to `26.4`, and `delvewheel` to `1.13.3`.
- **Root-wins override precedence.** Root-module backend overrides now win over
  dependency modules, and duplicate overrides in the same module fail instead of
  silently shadowing.
- **Stricter configuration validation.** `ignore_dependencies`, `package()`,
  `--@repo//_variants` (including on pinned or unusable repos), and
  `precompile_optimize_level` (`[0, 1, 2]`) now reject invalid values up front.
- **Custom backend override defaults.** Because `encode_build_system_attrs`
  forwards every truthy attribute, custom attributes must default to falsy
  values (`""`, `[]`, `{}`, `None`, `False`, `0`); `False` and `0` cannot be
  expressed as override values.
- **`pycross_generate_cargo_lock` prefers registered `rules_rust` `cargo`.**
  Pass `-- --cargo cargo` to invoke `cargo` from `PATH` instead.
- **Removed `pycross_wheel_library.experimental_venvs_site_packages`.** Configure
  venv layout via `--@rules_python//python/config_settings:venvs_site_packages`
  instead (`pycross_wheel_library` now reads it through a private attribute and
  no longer loads `@rules_python//python/private:flags.bzl`).
- **Backend authors: custom build rules must accept `COMMON_BUILD_ATTRS`
  (including `build_requires`), and unused `pycross/backend.bzl` exports
  removed (#457, #462).** `pycross_sdist_repo` now passes `build_requires` for
  versioned `build-system.requires` so version checks run during build-rule
  analysis rather than repo fetch time. Removed `get_wheel` (#457) and the
  `meson_properties` parameter of `extract_cc_layer` (#462) from
  `pycross/backend.bzl`.
- **Deprecated `pycross.configure_toolchains(platforms = ...)`.** The attribute
  is a no-op in v2 (target platforms come from Bazel's `--platforms` flag and
  registered `rules_python` toolchains) and now prints a deprecation warning
  when set.
- **`dev_dependency = True` lock repos** register in
  `root_module_direct_dev_deps` so `bazel mod tidy` places them under dev
  dependencies.
- **Repo and analysis performance.** Lockfiles and `pyproject.toml` files parse
  once per workspace, workspace lock translation and resolution are hoisted
  across members (#471), pure repo rules are `reproducible = True`, unused wheel
  download repos are omitted (#470), remote-file deduplication skips redundant
  `sanitize_name` calls across member repos (#481), and universal
  `py3-none-any` wheels bypass wheel chooser targets. PEP 508 marker environment settings consolidate into a
  single `markers:env` target (#464), thin library proxies drop unused `deps`
  and `rules_python` attributes (#463), cycle member dependency planning moves
  to repo-rule time (#466), and `marker_uses_extra` (#472) and
  `fold_variant_marker` (#477) are memoized across workspace translation and
  lock rendering. Variant reset now covers cycle members, deduplicating `_raw_*`
  wheel installs independently and resetting callers across SCCs whose members
  all reset and whose intra-cycle edges don't depend on variants.
  `pycross_sdist_repo` reads the backend registry directly (#469) and no longer
  reads `pin_versions.json` or depends on versioned package keys or
  `extra_build_tools` versions, so lockfile version bumps do not invalidate
  unrelated sdist repos.
- **Build and repair execution performance.** `PycrossRepairWheel` enables
  `supports-path-mapping` and skips pure-Python wheels, extracted build tools
  are shared across sdist targets, and POSIX `/bin/sh` wrappers replace
  per-compile Python wrappers.
- **Trimmed internal lock metadata.** Dropped intermediate `<member>_lock_json`
  repos (#467) and the private `_packages.bzl` file (#456), slimmed per-spoke
  and `thin_package_repo` lock payloads (#443, #467, #470), removed
  `pin_versions.json` from thin repos, omitted `//_variants` on auto-generated
  `<workspace>__build` repos unless declared, and dropped workspace-wide
  `[_all_]` targets (#478) and unused `_available_*` targets while replacing
  `_explicit_*` / `_pin_*` / `_default_*` / `_usable_*` with `_variant_state`
  and `_state` in `@<ws>__state`.

### Fixed

- **Windows sdist builds (#396, #401, #473).** Shortened Windows sdist
  extraction paths, cleared read-only attributes on Windows cleanups, treated
  `rules_cc`'s `msvc_not_found` placeholder as absent, preserved user-supplied
  `INCLUDE`/`LIB` entries in `build_env`, and forwarded the selected MSVC
  toolchain environment (`PATH`, `INCLUDE`, `LIB`) with native Windows virtualenv
  handling into wheel builds. (Windows support remains best-effort with no
  Windows CI.)
- **Sdist builds and CC layer (#453, #457, #460, #484, #487).** Fixed
  `CXXFLAGS` flag shadowing and `wrap_compiler("cxx")` flag forwarding,
  forwarded C++-only header/stdlib flags from `CXXFLAGS` in the POSIX `$CC`
  wrapper when compiling C++ sources (`setuptools < 72.2` under
  `-nostdlibinc`/`-nostdinc++`), validated `required_build_packages` in
  `setuptools_build` (treating `setuptools >= 70.1` as satisfying `wheel` and
  skipping synthetic `wheel` on fallback `build-system.requires`), and fixed
  `$(location)` `data` expansion in `config_settings`, structured flag-list
  quoting across POSIX and Windows (excluding `.dll` files from `shared_libs`),
  GNU archive group preservation (`-Wl,--start-group`/`-Wl,--end-group`) on
  Linux links (including partial `-r` links and mixed linker argument forms),
  `native_deps` defines and PIC archives, `pkg_config_files` across all
  builders, user `build_env` preservation, `meson`/`cmake` edge cases, native
  musl builds, and large-argument performance in the POSIX compiler wrapper.
- **Maturin and `setuptools-rust` builds (#462).** Fixed `rustc` wrapper
  metadata hashes, probe detection, `rustlib` and `vendored_crates` paths, and
  workspace `Cargo.lock` handling (including patched archives and
  subdirectories).
- **Generated repos, variants, and cycles (#452, #454, #476).** Fixed conflict
  marker preservation when expanding local workspace members in `uv` locks,
  multi-source same-version package collisions, duplicate `nomatch_label` reset
  gates in `reset_plan.bzl`, multi-member availability markers, extras in
  dependency cycles, `_cargo` alias filtering, `modules_mapping` fork selection,
  overlapping `uv` conflict defaults, extras canonicalization, and
  runtime-reachable deps staying non-testonly.
- **Lock translators and package inspection (#458, #475, #476, #480, #484).**
  Fixed versionless local editable/virtual/directory packages across `uv`, PDM,
  and Poetry (defaulting to `"0.0.0"` while failing on versionless non-local
  packages), third-party dependencies targeting editable local workspace
  members, standalone `pdm.lock` root discovery without `editable = true`
  entries, Poetry fallback to base packages when a requested extra is omitted
  or empty (such as `coverage[toml]` on Python >= 3.11), PEP 685/735
  normalization of `dependency_groups`, duplicate unhashed wheel ambiguity
  across differing URLs or indexes, patched-sdist `trusted_dirs` checks and
  Python 3.10 lazy `tomllib` imports in `inspect_package`, marker-gated sdist
  `deps`, Windows `ARM64`/`x86_32`/PyPy markers, `pylock` selection pruning and
  edge markers, Poetry caret/tilde epochs, quote-aware PEP 503 parsing,
  code-bearing `pkgutil`/`pkg_resources` hybrid namespace packages (such as
  `apache-airflow-core`) under `venvs_site_packages=yes`, and `inspect_package`
  single-file, `.pyd`, script, and file-only sdist layouts.
- **Wheel rules, installer, and patching (#487).** Filtered `site_paths`,
  `data_paths`, and `include_paths` against `install_exclude_globs` in
  `pycross_wheel_library` before emitting venv symlinks, `--expected-site-path`,
  and `PycrossPackageInfo` (eliminating dangling/colliding venv symlinks under
  `venvs_site_packages=yes` while preserving `entry_points.txt` console
  scripts), and fixed single-file `.pyc` venv symlinks, plain `.whl` inputs to
  `pycross_wheel_transform`, Windows `RECORD` paths, `modules_mapping`
  Windows/PyPy ABI stripping, and atomic patching of read-only files.
- **Build and variant diagnostics (#478, #484).** Preserved `build_failed.log`
  on PEP 517 failures (with live output under `RULES_PYCROSS_DEBUG=1`), emitted
  concise actionable errors on unavailable PEP 517 build backends
  (`BuildBackendException`), included package names in thin-repo
  `no_match_error` failures (stripping internal `__actual/` prefixes under
  transitions), and cleaned up `_variants` error messages.
- **`rules_python` 2.2+ implicit `__init__.py` deprecation warnings.** Set
  `legacy_create_init = 0` on `rules_pycross`'s internal `py_binary` tools (and
  `rules_pycross_backend_maturin`'s tool binaries) so builds on
  `rules_python >= 2.2` do not emit implicit `__init__.py` warnings while
  staying compatible with `rules_python 1.x`.

See #407 for the full list of fixes and improvements.

## [2.2.0]

### Added

- **Per-repo `@<repo>//_variants` string flag.** Repos with `uv` conflict
  variants expose a `string_flag` accepting one or more comma-separated variant
  names (e.g. `extra_cu124,group_test`), enabling per-target `config_settings`
  transitions with `rules_python`.
- **Windows `.lib` static and import libraries** in `native_deps` are collected
  alongside `.a` archives.

### Changed

- **Sdist repos are cached across output bases.** `pycross_sdist_repo` marks
  itself reproducible for Bazel's repo contents cache and watches
  `pre_build_patches` and unpinned sdists for invalidation.
- **`uv` repos select their only requested conflict item.** A repo that requests
  one item of a conflict set (such as `optional:cpu`) no longer needs a
  `_variants` flag, matching `uv sync --extra cpu`.
- **Shared installs across repo configurations.** Packages whose install and
  dependencies do not depend on `uv` conflict variants are installed once, even
  when reached from repos with different variant selections.
- **Path mapping for wheel install and extraction actions.** `PycrossWheelDir`,
  `PycrossWheelInstall`, `PycrossExtractConsoleScript`, `PycrossExtractWheelBin`,
  and `PycrossExtractWheelLib` opt into `supports-path-mapping` so caches can
  share outputs across configurations.
- **Reproducible sdist build environment defaults.** Source builds default
  `SOURCE_DATE_EPOCH=315532800` and `PYTHONHASHSEED=0` unless overridden by
  `build_env`.

### Fixed

- **Empty `ARFLAGS` in sdist builds.** Source builds preserve Bazel toolchain
  archiver flags (such as `rcsD` or `libtool`'s `-static -o`), fixing
  `setuptools` `build_clib` builds.
- **Meson `longdouble_format` on macOS x86_64** now uses
  `INTEL_EXTENDED_16_BYTES_LE` (keeping `IEEE_DOUBLE_LE` on macOS `aarch64` and
  Windows).
- **Packages missing from the venv** under `venvs_site_packages=yes` when a
  binary reaches one package through repos in different configurations.
- **`_variants` flags no longer leak into transitioned repos.** Flags meant for
  one repo no longer switch versions inside another repo with its own
  transition.

## [2.1.0]

### Added

- **Bazel 10 support.**
- **`pycross_wheel_cc_import`** links an sdist against a library that ships in
  another wheel, with `cc_import`-style fields. Wheel repair finds the library
  without bundling a copy. `pycross_wheel_headers` is now a macro around it.
- **Git patch headers** in `post_install_patches` and `pre_build_patches`: empty
  new or deleted files, mode changes, renames and copies.

### Changed

- **Stricter patching.** A new strict engine replaces `patch_ng`. Patches that
  applied cleanly before give the same result. Patches that `patch_ng` silently
  got wrong (fuzzy context, partial deletes, unsafe paths, binary sections) now
  fail with a reason, and a failed patch leaves files untouched.

### Fixed

- **Same-named `uv` conflict groups in a workspace** (e.g. each member's own
  `test` group) no longer collide. A repo's `group_test` flag enables the
  `test` group of each of its projects; `group_<project>_test` enables one.
- **`dependency_groups` in repos with several projects** only require each
  group to exist in one of them.
- **`uv` `default-groups` apply per repo**, from the member's or root
  pyproject as in uv, and only to groups the repo requests.
- **Variants pinned with `uv.repo(flags/settings)`** win over command-line
  `_variants` flags for the same conflict set.
- **`uv` project conflicts** (`{package = ...}`) gate each project's
  dependencies; a repo with one of the projects selects it automatically.
- **Build tools in workspaces with conflicts.** The `<workspace>__build` repo
  resolves a tool that is pinned under only one conflict variant without a
  `_variants` flag.
- **`pyproject.toml` lookup for workspace members** is relative to the lock
  file's directory, so member directories no longer need to be Bazel packages.
- **Python `sysconfig` probing in sdist builds** preserves the build
  environment without leaking `PYTHONPATH` or source-tree modules, with a 30s
  startup timeout.

## [2.0.1]

### Fixed

- **`uv` conflict groups.** Conflict-gated dependency edges are no longer
  dropped, and local versions (e.g. `2.12.0` vs `2.12.0+cpu`) pin exactly.
- **Missing `uv` conflict variant** now fails at execution time under
  `unavailable_package_mode=fail_at_execution`, naming the `_variants` flags.
- **Poetry `||` version constraints** now evaluate every branch.
- **`venvs_site_packages=yes`: missing wheel files.** Namespace directories link
  every file, and shared libraries under them resolve cross-wheel `$ORIGIN` RPATHs.
- **Target-environment settings** (`glibc_version`, `macos_version`,
  `musl_version`, `pep508_*`) no longer leak into exec-side build tools.
- **Duplicate host builds.** Build dependencies of cross-compiled packages share
  the host configuration instead of being built twice.

### Changed

- **Cross-compiled build dependencies** inherit the target's `--compilation_mode`,
  `--strip` and `--action_env`; only C/C++ flags are reset to `--host_*`.
- **repairwheel 0.8.0** and updated internal Python dependencies.

## [2.0.0]

### Breaking

- **`venvs_site_packages=yes`**: wheel libraries no longer add their
  `site-packages` to `PyInfo.imports`/`sys.path`, matching `rules_python`.
  pkgutil-style and `nvidia` namespace packages are linked per subpackage.
- **`always_build` and `disallow_builds` replaced by `package(build_mode = ...)`**
  (`auto`/`always`/`never`, inherits from `*`).
- **`pypi_indexes` are now Simple API roots** (e.g. `https://pypi.org/simple`),
  tried in order for files without URLs (Poetry, PDM).
- **Backend override `tool_deps`** is now a `{tool package name: label}` dict
  merged over the backend's default tools.
- **Backend override tags**: `repo` removed, `workspace` required, `name` must
  match a locked package (`name@version` targets one version).
- **Maturin/setuptools-rust override `sdist` attr removed.**
- **`repo(legacy_create_root_aliases)` and `uv.workspace(require_static_urls)`
  removed.** Both had no effect.
- **Unknown `dependency_groups` entries now fail** for every lock format.
- **`pycross_wheel_build` removed.** Use `setuptools_build` from
  `@<repo>//_backend:setuptools_build.bzl`.
- **Internal rules no longer exported from `defs.bzl`**: proxies,
  `pycross_pep508_evaluator`, `pycross_target_platform`, `pycross_wheel_chooser`,
  `pycross_cycle_member_marker_deps`, `pypi_file`.
- **Deprecated APIs removed**: `pycross.configure_environments`,
  `pycross_wheel_library` `console_scripts`/`python_version`, and
  `//pycross/hooks:repair_wheel`.
- **`build_tools_repo` must name a repo from the same extension.**
- **`all_requirements` excludes testonly packages.** They are now in
  `all_testonly_requirements`.
- **Generated repos no longer have `defs.bzl`**, and `:_empty_library` is private.
- **`//pycross/settings:max_{glibc,musl,macos}_version` renamed** to
  `glibc_version`, `musl_version` and `macos_version`.
- **`PycrossBuildExecRuntimeInfo.target_sys_path` and `config_compatible` removed**
  from `//pycross:toolchain.bzl`.

### Added

- **`unavailable_package_mode` flag**: `fail_at_execution` defers unavailable
  packages to an execution-time error instead of making them incompatible.
- **`extra_dependencies`** package annotation.
- **`repair_exclude_globs`** on build rules and backend overrides.
- **`repo(settings = ...)`**: label-keyed build settings for repo transitions.
- **`.pyc` precompilation** for installed wheels, following `rules_python`'s
  `precompile` flag, with per-package `package(precompile = ...)`.
- **Repository contents cache support**: repo rules are reproducible, record no
  host-specific paths, and re-run when pycross's internal tools change.

### Changed

- **`build_backend` annotation** now only overrides the build rule; sdist
  inspection and `build-system.requires` detection still run.
- **Sdist build-config errors** (missing build requirements or tools) now fail
  at execution instead of analysis.
- **Unmatched resolution-marker forks**, and packages missing from the selected
  variant, now yield unavailable targets instead of analysis errors.
- **Built-in backend rules** are registered from the public
  `@rules_pycross//pycross/backends:*.bzl` files (see `docs/backend.md`).
- **Internal tools run on Python 3.14** (was 3.13), unless the root module sets
  `pycross.configure_interpreter`.

### Fixed

- **Sdist build link flags**: the compiler wrapper applies the toolchain's
  executable or shared-library link flags per link; exported `LDFLAGS` no longer
  carries executable-only flags (e.g. `-no-pie`) that broke shared links.
- **Custom Python versions** (e.g. from `python.single_version_override`) now get
  pycross toolchains and are selected by `python_version`.
- **Python 3.15 cross builds** work, and abi3 extensions get the target
  platform's file suffix instead of the build host's.
- **Native sdist builds** no longer go through crossenv (skipping `site_hooks`)
  when the same Python version is registered under two names.
- **`venvs_site_packages`**: package metadata and entry points no longer go
  missing for wheels with a mixed-case `.dist-info` directory (now installed
  under its normalized name).
- **Dependency cycles** with markers or extras no longer drop members or
  activate the wrong extras.
- **Meson cross builds** now compile against the target Python's headers
  instead of the host's.
- **Git sources** now include submodules, honor uv's `lfs = true`, fetch only
  the locked commit, and produce reproducible archives.
- **Pre-built wheels** now preserve `bin_paths`, `data_paths`, and
  `include_paths`.
- **Wheels with a local version** (e.g. `+cpu`) now install.
- **`extra_build_tools`** is now honored for auto-detected backends.
- **Malformed `pyproject.toml`** in an sdist now falls back to PEP 517 defaults.
- **Backend `tool_deps`** now respect resolution-marker forks and
  `build_tools_repo`.
- **`:maybe` targets in transitioned repos** now evaluate in the transitioned
  configuration.
- **`build-system.requires` version-mismatch warnings** are now actually
  emitted.
- **`pre_build_patches`** are now applied before sdist inspection.
- **`rules_pycross_backend_maturin`** no longer references the removed
  `environments` extension.
- **macOS setuptools extensions** are now linked as bundles (`-bundle`), like
  CPython.
- **macOS cross builds** accept `MACOSX_DEPLOYMENT_TARGET` 12 and later.
- **musl cross builds** (`py_linux_libc=musl`) now produce `musllinux` wheels.
- **`backends` extension** no longer warns when the root module overrides a
  default registration.
- **Non-sandboxed sdist builds** no longer reuse stale sources or share a
  scratch directory across packages.
- **C/C++ flags with quotes or spaces** (e.g. `-D__DATE__="redacted"`) now
  reach the compiler intact.
- **`copts`/`linkopts`** are no longer dropped when they match a toolchain flag.
- **Main-repo `native_deps`** include directories now resolve correctly.
- **`--experimental_output_paths=strip`** no longer breaks builds.
- **`.tgz`, `.tar.bz2` and `.tar` sdists** can now be built.
- **`pep517_build` for macOS targets** no longer fails on Linux hosts that have
  `clang` installed.
- **Poetry extras** and `python` constraints now resolve.
- **pylock**: transitive deps for graphless locks (pip, uv export), PDM
  graphs, and `vcs`/`archive`/`directory` entries.
- **Lock translators**: git/URL subdirectories, percent-encoded wheel URLs,
  `.zip` sdists, marker-gated build requires, epoch versions.
- **Root dependencies with markers** are now gated per platform in all lock
  formats.
- **Generated repos**: forks, markers and extras for workspace members; extras
  availability; multiple extras of one package; `[_all_]` references; uv
  variant scoping; `transitive;testonly` reachability; `build_mode = "never"`
  without wheels is unavailable instead of a failing fetch; `modules_mapping`
  builds under the repo transition.
- **`repo(flags = ...)`** works without `constraint_values` and accepts built-in
  options (`--compilation_mode=opt`) and repeated list flags.

## [2.0.0-alpha.2]

### Breaking

- **`"development:<name>"` renamed to `"group:<name>"`** in `dependency_groups`
  specifiers. PEP 735 dependency groups are not inherently development
  dependencies — they are general-purpose named groups. Update your `repo()`
  declarations: e.g. `"development:dev"` → `"group:dev"`,
  `"development:*"` → `"group:*"`.
- **`create_transitive_aliases` removed.** Use `"transitive"` in
  `dependency_groups` instead. E.g. `dependency_groups = ["default", "transitive"]`.

### Added

- **Resolution forks.** When a lock file resolves different versions of the
  same package for different platforms (e.g., uv's `resolution-markers`,
  Poetry's environment markers, PDM's multi-target resolution), pycross now
  generates conditional pins with `select()` expressions so the correct
  version is chosen at analysis time. Supported for uv, Poetry, PDM, and
  pylock formats.
- **testonly dependency groups.** Dependency groups can now be marked as
  `testonly`. E.g., `dependency_groups = ["default", "group:dev;testonly"]`.

### Fixed

- **PDM: correctly parse `[tool.pdm.dev-dependencies]`.** The previous code
  iterated over the dict keys instead of the group contents, silently producing
  incorrect results when multiple named dev groups were present.
- **PDM: enforce group name disjointedness.** PDM does not allow the same group
  name in both `[dependency-groups]` and `[tool.pdm.dev-dependencies]`, or in
  both development groups and `[project.optional-dependencies]`. The translator
  now fails early with a clear error message in these cases.
- **Poetry: add PEP 735 `[dependency-groups]` support.** Poetry 2.2+ supports
  standard PEP 735 dependency groups alongside legacy `[tool.poetry.group]`
  sections. The translator now reads from both sources with union semantics
  (per [python-poetry/poetry#10130](https://github.com/python-poetry/poetry/pull/10130)).

## [2.0.0-alpha.1]

### Breaking

- **New `workspace` / `repo` API.** The legacy `lock_import` / `lock_repos`
  two-extension pattern and the `import_uv()` / `import_pdm()` / etc. tag
  classes have been removed. Use the per-format extensions (`uv.bzl`,
  `pdm.bzl`, `poetry.bzl`, `pylock.bzl`) with `workspace()` and `repo()` tags
  instead. See the migration guide in the README.
- **`project_file` is no longer supported on per-project tags** (formerly
  `poetry_member`, etc., now unified as `repo()`). It is now auto-discovered
  for all workspace members. If you need to specify non-standard locations,
  use `extra_project_files` on the `workspace()` tag instead.
- **`build_dependencies` renamed to `extra_build_tools`** on `package()` tags.
- **`build_repo` renamed to `build_tools_repo`** on `package()` tags.
- **Package annotations use `workspace` instead of `repo`.** Annotations
  (e.g., `uv.package()`) now target a workspace, not a specific repo. The
  `workspace` attribute can be omitted if the module declares only one workspace.
- **`configure_environments` is deprecated.** Use `configure_toolchains` instead.
  The old name still works but prints a deprecation warning.
- **`pycross_target_environment` rule removed.** Replaced by
  `pycross_target_platform`, which derives platform tags from the active
  `rules_python` toolchain at analysis time.
- **`environments` extension removed.** Platform configuration is now handled
  entirely by `configure_toolchains` and Bazel's native `@platforms` constraints.
- **`pip` is no longer a dependency.** The Python-based target environment
  generator that required pip has been removed.
- **Workspace repo names changed** from `foo_pkgs` to `foo__pkgs` (#245).
- **`default_alias_single_version` renamed to `create_transitive_aliases`** and
  moved to `repo()` tags.

### Added

- **`extra_project_files` attribute on `workspace()`.** Allows specifying
  additional `pyproject.toml` files to consider for dependency resolution,
  supplementing auto-discovery.
- **Per-format lock extensions.** Format-specific module extensions (`uv`, `pdm`,
  `poetry`, `pylock`) that handle lock file translation, dependency resolution,
  and repo creation in one pass (#265).
- **`workspace()` / `repo()` API.** Declarative workspace and repo configuration.
  Single-project lock files only need `workspace()` — the repo is auto-created.
  Multi-project workspaces use `repo(projects = ["*"])` or per-project `repo()` tags.
- **`dependency_groups` attribute on `repo()`.** String-based group specifiers:
  `"default"`, `"optional:<name>"`, `"group:<name>"`, `"optional:*"`,
  `"group:*"`, `"*"`. Replaces the old boolean/list attributes.
- **Auto-generated `__build` repos.** Build dependency repos are now auto-created
  from workspace configuration; no manual `build_repo` declaration needed.
- **`legacy_create_root_aliases` on `repo()`** for migrating from 1.x target
  layouts.
- **PEP 508 marker evaluation at analysis time.** Conditional dependencies
  (e.g., `colorama; sys_platform == "win32"`) now generate `select()`
  expressions in the lock file, enabling true cross-platform builds without
  re-running lock import (#248, #258).
- **PEP 425 wheel tag matching.** New `pycross_wheel_chooser` rule selects
  the best-matching wheel at analysis time based on the active Python toolchain,
  with automatic sdist fallback (#248, #255).
- **`pycross_target_platform` rule.** Generates PEP 425-compatible tags
  (interpreter, ABI, platform) from `rules_python` toolchain configuration,
  including libc variant and freethreaded support.
- **`pycross_pep508_evaluator` rule.** Evaluates PEP 508 marker expressions
  against Bazel config settings, producing match/no-match flags for `select()`.
- **Marker-aware cycle resolution.** Cycle group dependencies are now gated
  behind `select()` so platform-specific deps don't trigger eager repo fetches.
  Tarjan's SCC algorithm runs over the full dependency graph for correct
  detection of all cycles (#253).
- **Starlark port of `pypa/packaging`.** Pure-Starlark implementations of
  PEP 440 versions, PEP 508 markers, PEP 425 tags, and specifiers, now the
  separate `pypackaging.bzl` module (#251, #252, #254).
- **Starlark lock translator and resolver.** Lock file translation and dependency
  resolution are now pure Starlark, running inline during module extension
  evaluation. The Python-based translator and resolver have been removed
  (#259, #261, #263).
- **`setuptools-rust` build backend.** Auto-detected via bracket-notation
  matching when `setuptools-rust` appears in `build-system.requires` (#249).
- **Variant resolver layer** for conflict set enforcement (#246).
- **`resource_sets` support** in sdist build rules for better resource
  management during parallel builds (#247).
- **`pycross_library_proxy` and `pycross_file_proxy` rules.** Proxy rules
  that forward Python package providers (PyInfo, PycrossExtractedWheelInfo,
  PycrossPackageInfo, OutputGroupInfo) from a primary target, optionally
  merging additional deps. Replaces `py_library` wrappers in generated lock
  repos to preserve pycross-specific providers.
- **Platform transitions for thin package repos.** `flags`,
  `constraint_values`, and `platform` attributes on `repo()` tags.
  When specified, proxy targets in the thin repo apply a `--platforms`
  transition, enabling variant flags or architecture constraints to be
  locked to a repo without per-invocation `--flag` arguments (#256, #266).
- **Per-package flag transitions.** Flag transitions are now applied at
  the per-package level rather than the root, enabling finer-grained
  control (#266).

### Changed

- Python version, libc variant, and freethreaded status are now read from
  the `rules_python` toolchain at analysis time instead of being pre-declared.
- `configure_toolchains` versions pipe through to `build_setting_default` on
  `string_flag` settings, unifying flag defaults.
- Package name normalization consolidated on `pypackaging.canonicalize_name`.
- Default macOS version bumped to 15.0.
- Updated `repairwheel` to 0.6.2.
- Updated `pypackaging.bzl` to 0.2.1.
- Extras-only packages in the lock repo now use `pycross_library_proxy` with
  `actual` pointing to the base package, instead of `py_library`.
- Cycle member wrappers and extras aggregate (`[_all_]`) targets in the
  lock repo now use `pycross_library_proxy` instead of `py_library`.
- Cargo lock targets are now placed in thin + pkg repos (#270).
- `maybe` targets moved to `//pkg:maybe` (#267).
- Transitive package pruning removed from lock resolver (#264).

### Fixed

- **Eager fetching of cross-platform repos.** Switched `repo_map` from
  `label_keyed_string_dict` to `string_dict` to prevent Bazel from fetching
  all platform-specific wheel repos at analysis time.
- **Duplicate `build_deps` in sdist builds.** Switched to dict-as-set pattern
  to deduplicate when the same package appears via different requirement
  specifiers.
- **Multi-tag wheel handling.** Fixed resolver to correctly handle compound
  platform tags like `manylinux_2_17_x86_64.manylinux2014_x86_64`.
- **Silent clobber of extras in build repo pin merge.** Fixed merging logic
  to preserve extras when combining pins from multiple workspaces.
- **Build repo pin version conflicts.** Alias transitive and build repo pins
  now select the latest version when there is a conflict instead of silently
  using the first.
- **Multi-version dep resolution.** Fixed resolution when specifier is empty.
- **PyPI index location.** Fixed pulling pypi indexes from proper location,
  allowing overrides (#269).
- **`all_requirements` and `modules_mapping` platform incompatibility.**
  Fixed platform handling (#260).
- **Builder toolchain.** Fixed passing `ar` and `ranlib` to various builders
  (#262).
- **Cargo knowledge in pep517_action.** Removed unnecessary coupling (#268).
- Improved error messages for missing files and invalid arguments.

## [2.0.0-alpha.0]

This is a major release with breaking changes. See the
[README](README.md) for a usage guide.

### Removed

- **WORKSPACE support.** Bzlmod is now the only supported module system. All
  WORKSPACE rules have been removed.
- **lock.bzl vendoring.** It's no longer possible to generate, vendor, and
  load a pycross lock.bzl file. `pycross_lock_file` is removed. Users should
  use the bzlmod extensions for importing supported lock formats directly.
- **`PycrossWheelInfo` provider.** Build rules now return a `TreeArtifact`
  containing the wheel with an appropriate name.

### Added and Changed

- **Pluggable build backend system.** The monolithic `pycross_wheel_build` is
  replaced by modular backends that auto-detect from `pyproject.toml`:
  - `pep517_build` — generic PEP 517 (hatchling, flit_core, pdm.backend,
    poetry.core); the default fallback
  - `setuptools_build` — setuptools with native compilation support
  - `meson_build` — meson-python with cross-compilation via generated
    `cross.ini`
  - `cmake_build` — scikit-build-core / scikit-build
  - `maturin_build` — Rust+Python via maturin (separate
    `rules_pycross_backend_maturin` module)
  - All backends provide some amount of cross compilation support between
    Linux and macOS.
- **Backend authoring API** (`pycross/backend.bzl`). Public API for
  implementing custom build backends: providers, actions, attributes,
  transitions, and override helpers.
- **Backend override extensions.** Per-package build customization via
  `setuptools.override()`, `meson.override()`, `cmake.override()`, and
  `maturin.override()` tags. Supports `copts`, `linkopts`, `native_deps`,
  `build_env`, `config_settings`, `pre_build_hooks`, `post_build_hooks`, and
  more.
- **Automatic build system detection.** `pycross_sdist_repo` reads
  `pyproject.toml` from sdists to detect the build backend and resolve
  `build-system.requires` automatically. Explicit `build_dependencies`
  overrides are no longer necessary for most packages.
- **`uv` workspace import.** Three-tier API for monorepos with a single
  `uv.lock` and multiple workspace members: `import_uv_workspace()`,
  `uv_all_members()`, and `uv_member()`. Members share a single backing
  repository for deduplication.
- ** `uv` conflict support.** Auto-generated config settings allowing selection
  of uv conflict entries. For example, `--@uv_deps//_variants:extra_cu124`,
  `--@uv_deps//_variants:extra_cpu`.
- **Multi-workspace lock import.** Multiple lock files can share a workspace
  for deduplication, or each can get its own isolated workspace.
- **pylock.toml support (PEP 751).** Adds support for the `pylock.toml`
  lockfile format.
- **Extras support.** Extras are first-class: the generated repo exposes
  `@repo//pkg` (all requested extras), `@repo//pkg:[]` (base only), and
  `@repo//pkg:[extra]` (specific extra) targets.
- **Automatic cycle resolution.** Circular dependencies are detected via
  Tarjan's SCC algorithm and resolved automatically with content-based group
  naming for stability.
- **Git package sources.** Full support for packages installed from git
  repositories in `uv.lock`, via a `pycross_git_file` repository rule.
- **`pre_build_patches` annotation.** Patches applied to the sdist source tree
  before the PEP 517 build.
- **`site_hooks` annotation.** Python code snippets executed on interpreter
  startup during builds.
- **`build_backend` annotation.** Explicit backend override per package,
  bypassing pyproject.toml auto-detection.
- **`rules_python` layout compatibility.** Pycross lock repos now provide the
  same (or at least largely compatible) target layout as rules_python.
- **`rules_python` venv integration.** Pycross targets are now symlinked into
  rules_python venvs.
- **Unconditional wheel repair.** `repairwheel` runs on all built wheels.

## [0.8.2]

### Added

- Support for uv workspaces (#214)
- `config_setting_group` to match any pycross environment (#217)
- Pass netrc credentials when downloading from PyPI index (#222)
- Support for Bazel 9

### Fixed

- Fix cross-compilation with rules_python ≥ 1.9.0 (#221)
- Resolve relative wheel URLs returned by PyPI-compatible indexes (#224)
- Process nested `.pth` files for wheel build dependencies (#227)
- Fix `pypi_index` attr name passed to `pypi_file` rule (#223)
- Avoid `sort_key` values when creating pycross internal repo (#226)
- Export json files for `--incompatible_no_implicit_file_export` (#219)
- Prefer newest manylinux wheels by sorting expanded platforms (#218)
- Ignore PDM dependencies with markers not met by any target environment (#146)

## [0.8.1]

### Added

- `post_install_patches` to apply patches after installation of wheels (#198)
- Support for pulling `target_settings` from rules_python platforms (#194)
- Support for dependency-groups in PDM (#173)
- Use project dependencies from uv.lock (#186)

### Fixed

- Normalize package names (#208)
- Fix dependency-groups in uv_translator (#203)
- Fix patch application failures (#202)
- Update repairwheel version to fix issue on macOS hosts (#195)
- Bump DEFAULT_MACOS_VERSION (#190)
- Fix parsing package required python versions from uv.lock (#175)
- Fix `all_optional_groups` for `import_poetry` (#174)
- Fix future warnings from tarfile (#169)
- Add missing `py_test` and provider imports (#179)
- Set LDCXXSHARED for wheel builds

## [0.8.0]

### Added

- When importing a lock file, only consider Python versions that match the lock file's
  `requires-python` (or equivalent) set.

### Fixed

- Correctly detect changes to lock files in Bazel 8
- Improved support for -freethreaded Python builds
- Fix cases when packages don't provide sdists
- Fix stringify bug in exception description
- Properly pass `render_args` to `package_repo`

## [0.7.1]

### Added

- Updates to support Bazel 8.0
- uv translator updates
- Adds support for rules_python musl interpreter builds

### Fixed

- Obtain default Python version for Python hub repo from `versions.bzl` file, falling back to `interpreters.bzl` for backwards compatibility. `DEFAULT_PYTHON_VERSION` was [removed](https://github.com/bazelbuild/rules_python/blob/6a04d3832e82fec0a7b0675e9964b360bc358554/CHANGELOG.md?plain=1#L211) from `interpreters.bzl` in rules_python version 1.0.0.

## [0.6.1]

### Added

- Adds a uv lock translator.
- Adds `default_build_dependencies`.

## [0.6.0]

### Added

- Adds `install_exclude_globs` to exclude certain files during installation of wheels.

### Changed

- **BREAKING** Introduce `package_annotation` which replaces `always_build_packages`, `build_target_overrides`,
  `package_build_dependencies` and `package_ignore_dependencies`.

## [0.5.3]

### Fixed

- Using `local_wheels` in `pycross_lock_repo` or the `lock_import` extension resulted in an invalid `select`
  statement being generated.
- Auto toolchain creation compatibility with rules_python 0.30+.
- Fix `pycross` package imports when using `--experimental_python_import_all_repositories`.

### Changed

- Rely on `cfg = 'exec'` when registering toolchains to limit the combinatorial explosion of
  len(python versions) _ len(target platforms) _ len(exec platforms). With this change, we register
  only len(python versions) toolchains.

## [0.5.2]

### Added

- Adds `requirements.bzl` to `lock_repo` with the standard `requirement` function and
  `all_requirements` list.

### Fixed

- Fixed a toolchain resolution issue if the default version toolchain came before the requested toolchain in
  lexicographical order. E.g., if 3.12.0 was the default, and 3.9.18 was requested, the matched toolchain would
  be 3.12.0.
- Fixed an issue where toolchain resolution would fail if the default python version was configured as X.Y
  instead of X.Y.Z

### Changed

- Set default GLIBC version to `2.28`, using [pep600_compliance]
  (https://github.com/mayeut/pep600_compliance#acceptable-distros-to-build-wheels) as a guide.

## [0.5.1]

### Fixed

- Fixed regressions in some examples.
- Bumped `repairwheel` version to fix wheel builds when targeting linux_aarch64.

## [0.5.0]

### Added

- (pycross_lock_file) `disallow_builds` - fail if any `pycross_wheel_build` targets would be generated.
- (pycross_lock_file) `generate_file_map` - generates a `FILES` constant that contains referenced whl
  and sdist files.
- Adds bzlmod support: see extensions under [pycross/extensions](pycross/extensions/).
- Adds a `pycross_lock_repo` WORKSPACE rule. See [example](examples/lock_repo/).

### Changed

- Self-host dependencies; no more `pip_install` dependency.
- PDM translator no longer depends on PDM itself (which was pulling in a bunch of third-party dependencies).
- `PycrossTargetEnvironmentInfo` is removed; environment JSON files are read directly.
- **BREAKING** The original `pycross_lock_repo` is renamed to `pycross_lock_file_repo`.
- `bzl_lock_generator` is split into two components: `raw_lock_resolver` and `resolved_lock_renderer`.
- **BREAKING** (pycross_poetry_lock_model) `poetry_lock_file` and `poetry_project_file` are renamed to `lock_file` and
  `project_file`, mirroring the PDM translator.
- **BREAKING** package names in lock files use Python's own normalization semantics and are no longer undercased.
  For example, `SQLAlchemy-Utils` becomes `:sqlalchemy-utils`, not `:sqlalchemy_utils`.
- **BREAKING** (pycross_lock_file) most of the `*_prefix` (`package_prefix`, `build_prefix`, etc.) are removed.
- WORKSPACE-specific rules are moved from `pycross/defs.bzl` to `pycross/workspace.bzl`.

### Fixed

- Default `pycross_target_platform` abi to `"none"` and platform to `"any"` when not specified, instead of using
  host values.
- Generated lock files satisfy Buildifier.

## [0.4] - 2023-11-24

(No notes - pre-dates this file.)

## [0.3] - 2023-11-22

(No notes - pre-dates this file.)

## [0.2] - 2023-10-16

(No notes - pre-dates this file.)

## [0.1] - 2022-10-18

(No notes - pre-dates this file.)
