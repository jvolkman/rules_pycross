<!-- Generated with Stardoc: http://skydoc.bazel.build -->

The poetry extension.

<a id="poetry"></a>

## poetry

<pre>
poetry = use_extension("@rules_pycross//pycross/extensions:poetry.bzl", "poetry")
poetry.repo(<a href="#poetry.repo-name">name</a>, <a href="#poetry.repo-constraint_values">constraint_values</a>, <a href="#poetry.repo-dependency_groups">dependency_groups</a>, <a href="#poetry.repo-flags">flags</a>, <a href="#poetry.repo-platform">platform</a>, <a href="#poetry.repo-projects">projects</a>, <a href="#poetry.repo-settings">settings</a>,
            <a href="#poetry.repo-workspace">workspace</a>)
poetry.package(<a href="#poetry.package-name">name</a>, <a href="#poetry.package-bin_paths">bin_paths</a>, <a href="#poetry.package-build_backend">build_backend</a>, <a href="#poetry.package-build_mode">build_mode</a>, <a href="#poetry.package-build_target">build_target</a>, <a href="#poetry.package-build_tools_repo">build_tools_repo</a>,
               <a href="#poetry.package-data_paths">data_paths</a>, <a href="#poetry.package-extra_build_tools">extra_build_tools</a>, <a href="#poetry.package-extra_dependencies">extra_dependencies</a>, <a href="#poetry.package-ignore_dependencies">ignore_dependencies</a>, <a href="#poetry.package-include_paths">include_paths</a>,
               <a href="#poetry.package-install_exclude_globs">install_exclude_globs</a>, <a href="#poetry.package-post_install_patches">post_install_patches</a>, <a href="#poetry.package-pre_build_patches">pre_build_patches</a>, <a href="#poetry.package-precompile">precompile</a>, <a href="#poetry.package-site_hooks">site_hooks</a>,
               <a href="#poetry.package-site_paths">site_paths</a>, <a href="#poetry.package-source">source</a>, <a href="#poetry.package-wheel_library_tags">wheel_library_tags</a>, <a href="#poetry.package-workspace">workspace</a>)
poetry.wheel(<a href="#poetry.wheel-bin_paths">bin_paths</a>, <a href="#poetry.wheel-data_paths">data_paths</a>, <a href="#poetry.wheel-exclude_globs">exclude_globs</a>, <a href="#poetry.wheel-include_paths">include_paths</a>, <a href="#poetry.wheel-match">match</a>, <a href="#poetry.wheel-package">package</a>, <a href="#poetry.wheel-patches">patches</a>,
             <a href="#poetry.wheel-site_paths">site_paths</a>, <a href="#poetry.wheel-source">source</a>, <a href="#poetry.wheel-workspace">workspace</a>)
poetry.environment(<a href="#poetry.environment-cpu">cpu</a>, <a href="#poetry.environment-freethreaded">freethreaded</a>, <a href="#poetry.environment-glibc_version">glibc_version</a>, <a href="#poetry.environment-implementation">implementation</a>, <a href="#poetry.environment-libc">libc</a>, <a href="#poetry.environment-macos_version">macos_version</a>,
                   <a href="#poetry.environment-musl_version">musl_version</a>, <a href="#poetry.environment-os">os</a>, <a href="#poetry.environment-python_versions">python_versions</a>, <a href="#poetry.environment-workspace">workspace</a>)
poetry.workspace(<a href="#poetry.workspace-name">name</a>, <a href="#poetry.workspace-extra_project_files">extra_project_files</a>, <a href="#poetry.workspace-local_wheels">local_wheels</a>, <a href="#poetry.workspace-lock_file">lock_file</a>, <a href="#poetry.workspace-pypi_indexes">pypi_indexes</a>)
</pre>


**TAG CLASSES**

<a id="poetry.repo"></a>

### repo

Override a poetry workspace member's settings.

**Attributes**

| Name  | Description | Type | Mandatory | Default |
| :------------- | :------------- | :------------- | :------------- | :------------- |
| <a id="poetry.repo-name"></a>name |  Override the repo name.   | <a href="https://bazel.build/concepts/labels#target-names">Name</a> | optional |  `""`  |
| <a id="poetry.repo-constraint_values"></a>constraint_values |  A list of constraint values to apply to the generated platform.   | <a href="https://bazel.build/concepts/labels">List of labels</a> | optional |  `[]`  |
| <a id="poetry.repo-dependency_groups"></a>dependency_groups |  A list of target groups to include. E.g. ['default', 'group:foo', '*']. Use 'transitive' to generate aliases for transitively-reachable packages. Defaults to ['default'].   | List of strings | optional |  `["default"]`  |
| <a id="poetry.repo-flags"></a>flags |  Flags applied to this repo's targets via a transition, written like the command line: `--<flag>[=<value>]` (a missing value means `True`), e.g. `--@repo//_variants:extra_x=True` or `--compilation_mode=opt`. Repeat an entry to pass multiple values to a list setting; each entry is one element (no comma splitting). `@repo` labels must be visible to rules_pycross (e.g. repos from this extension); use `settings` for other build settings.   | List of strings | optional |  `[]`  |
| <a id="poetry.repo-platform"></a>platform |  An existing platform target to use directly.   | <a href="https://bazel.build/concepts/labels">Label</a> | optional |  `None`  |
| <a id="poetry.repo-projects"></a>projects |  A list of project names to include. Use ['*'] to include all discovered projects.   | List of strings | optional |  `[]`  |
| <a id="poetry.repo-settings"></a>settings |  Build settings applied to this repo's targets via a transition, as `{label: value}`. Labels resolve relative to the declaring module. List settings split the value on commas. Use `flags` for built-in options.   | <a href="https://bazel.build/rules/lib/dict">Dictionary: Label -> String</a> | optional |  `{}`  |
| <a id="poetry.repo-workspace"></a>workspace |  Name of the workspace this member belongs to.   | String | required |  |

<a id="poetry.package"></a>

### package

Specify package-specific settings.

**Attributes**

| Name  | Description | Type | Mandatory | Default |
| :------------- | :------------- | :------------- | :------------- | :------------- |
| <a id="poetry.package-name"></a>name |  The package key (name or name@version). Can be '*' to apply to all packages in the workspace.   | <a href="https://bazel.build/concepts/labels#target-names">Name</a> | required |  |
| <a id="poetry.package-bin_paths"></a>bin_paths |  Override the auto-detected bin paths.   | List of strings | optional |  `[]`  |
| <a id="poetry.package-build_backend"></a>build_backend |  An explicit pycross build rule name to use for this package (e.g. 'maturin_build'), overriding the rule auto-selected from pyproject.toml's build-backend. The sdist's declared PEP 517 backend is still invoked, and its build-system.requires are still added as build dependencies.   | String | optional |  `""`  |
| <a id="poetry.package-build_mode"></a>build_mode |  How to choose between pre-built wheels and building from source. `auto` (the default): use a matching wheel if there is one, otherwise build the sdist. `always`: always build from source. `never`: never build the sdist; fail if no wheel matches (a `build_target` is still used). Unset (`""`) inherits from the `*` entry, then project defaults (such as `[tool.uv]` `no-binary` / `no-binary-package` / `no-build` / `no-build-package`), then `auto`.   | String | optional |  `""`  |
| <a id="poetry.package-build_target"></a>build_target |  An optional override build target to use when building from source.   | <a href="https://bazel.build/concepts/labels">Label</a> | optional |  `None`  |
| <a id="poetry.package-build_tools_repo"></a>build_tools_repo |  Optional repo to use for resolving sdist build dependencies for this package.   | String | optional |  `""`  |
| <a id="poetry.package-data_paths"></a>data_paths |  Override the auto-detected data paths.   | List of strings | optional |  `[]`  |
| <a id="poetry.package-extra_build_tools"></a>extra_build_tools |  A list of additional package keys to use when building this package from source.   | List of strings | optional |  `[]`  |
| <a id="poetry.package-extra_dependencies"></a>extra_dependencies |  A list of package keys to add to this package's runtime dependencies.   | List of strings | optional |  `[]`  |
| <a id="poetry.package-ignore_dependencies"></a>ignore_dependencies |  A list of package keys to drop from this package's declared dependencies.   | List of strings | optional |  `[]`  |
| <a id="poetry.package-include_paths"></a>include_paths |  Override the auto-detected include paths.   | List of strings | optional |  `[]`  |
| <a id="poetry.package-install_exclude_globs"></a>install_exclude_globs |  A list of globs for files to exclude during installation.   | List of strings | optional |  `[]`  |
| <a id="poetry.package-post_install_patches"></a>post_install_patches |  Deprecated shorthand for `<fmt>.wheel(package = ..., match = "*", patches = ...)`. Patches matching wheels directly (with updated `.dist-info/RECORD`) rather than mutating extracted `site-packages/` after installation.   | <a href="https://bazel.build/concepts/labels">List of labels</a> | optional |  `[]`  |
| <a id="poetry.package-pre_build_patches"></a>pre_build_patches |  A list of patches to apply to the sdist source tree before building.   | <a href="https://bazel.build/concepts/labels">List of labels</a> | optional |  `[]`  |
| <a id="poetry.package-precompile"></a>precompile |  Whether to precompile `.pyc` files when installing this package's wheel (`"auto"`, `"enabled"`, or `"disabled"`). `"auto"` follows the `--@rules_python//python/config_settings:precompile` flag. Defaults to inheriting from `*` if set, or `"auto"`.   | String | optional |  `""`  |
| <a id="poetry.package-site_hooks"></a>site_hooks |  A list of Python code snippets to execute on interpreter startup during builds.   | List of strings | optional |  `[]`  |
| <a id="poetry.package-site_paths"></a>site_paths |  Override the auto-detected top-level importable paths.   | List of strings | optional |  `[]`  |
| <a id="poetry.package-source"></a>source |  Optional lockfile source value (e.g. index or git URL) to disambiguate when multiple packages share the same name@version. Use '*' to apply to all sources of that name@version.   | String | optional |  `""`  |
| <a id="poetry.package-wheel_library_tags"></a>wheel_library_tags |  Optional tags to apply to the generated pycross_wheel_library target.   | List of strings | optional |  `[]`  |
| <a id="poetry.package-workspace"></a>workspace |  The workspace name (optional if inferable).   | String | optional |  `""`  |

<a id="poetry.wheel"></a>

### wheel

Patch or customize matching wheels of a locked package.

**Attributes**

| Name  | Description | Type | Mandatory | Default |
| :------------- | :------------- | :------------- | :------------- | :------------- |
| <a id="poetry.wheel-bin_paths"></a>bin_paths |  Override auto-detected bin paths for matching wheels.   | List of strings | optional |  `[]`  |
| <a id="poetry.wheel-data_paths"></a>data_paths |  Override auto-detected data paths for matching wheels.   | List of strings | optional |  `[]`  |
| <a id="poetry.wheel-exclude_globs"></a>exclude_globs |  Globs of files inside matching wheels to exclude during installation.   | List of strings | optional |  `[]`  |
| <a id="poetry.wheel-include_paths"></a>include_paths |  Override auto-detected include paths for matching wheels.   | List of strings | optional |  `[]`  |
| <a id="poetry.wheel-match"></a>match |  Case-sensitive `fnmatch` glob matched against the wheel filename (e.g. `"*manylinux*"`, `"*win_amd64*"`). Defaults to `"*"` (all wheels of the package, including prebuilt, local, sdist-built, and `build_target` wheels).   | String | optional |  `"*"`  |
| <a id="poetry.wheel-package"></a>package |  The package key (`name` or `name@version`) whose wheel(s) to customize.   | String | required |  |
| <a id="poetry.wheel-patches"></a>patches |  Unified diff patches applied to matching wheel archives (relative to wheel archive root). Prebuilt and local wheels are patched before inspection and `.dist-info/RECORD` is regenerated; sdist-built and `build_target` wheels are patched in a separate action without invalidating sdist compilation.   | <a href="https://bazel.build/concepts/labels">List of labels</a> | optional |  `[]`  |
| <a id="poetry.wheel-site_paths"></a>site_paths |  Override auto-detected top-level site-packages paths for matching wheels.   | List of strings | optional |  `[]`  |
| <a id="poetry.wheel-source"></a>source |  Optional lockfile source value (e.g. index or git URL) to disambiguate when multiple packages share the same `name@version`. Use `"*"` to apply to all sources of that `name@version`.   | String | optional |  `""`  |
| <a id="poetry.wheel-workspace"></a>workspace |  The workspace name (optional if the declaring module defines one workspace). Use `"*"` to apply across all workspaces declared by this module.   | String | optional |  `""`  |

<a id="poetry.environment"></a>

### environment

Declare a concrete target environment for a workspace to prune non-winning wheels, covered sdist fallbacks, and unsatisfiable marker edges/pin rules. When omitted, all locked artifacts remain selectable. When cross-compiling packages built from sdist with native build tools, also declare the exec host environment (using the target Python version and default libc/version).

**Attributes**

| Name  | Description | Type | Mandatory | Default |
| :------------- | :------------- | :------------- | :------------- | :------------- |
| <a id="poetry.environment-cpu"></a>cpu |  Target `@platforms//cpu` constraint name (e.g. `"x86_64"`, `"aarch64"`).   | String | required |  |
| <a id="poetry.environment-freethreaded"></a>freethreaded |  Whether the target interpreter is free-threaded (CPython only, selecting `cpXYt` ABIs).   | Boolean | optional |  `False`  |
| <a id="poetry.environment-glibc_version"></a>glibc_version |  Target glibc version (`"2.X"`) when `os = "linux"` and `libc = "glibc"`. Defaults to the value configured in `pycross.configure_toolchains()`.   | String | optional |  `""`  |
| <a id="poetry.environment-implementation"></a>implementation |  Target Python implementation (`"cpython"` or `"pypy"`).   | String | optional |  `"cpython"`  |
| <a id="poetry.environment-libc"></a>libc |  Linux C library (`"glibc"`, `"musl"`, or `"none"` for bare `linux_<arch>` tags). Defaults to `"glibc"` when `os = "linux"`; invalid on other operating systems.   | String | optional |  `""`  |
| <a id="poetry.environment-macos_version"></a>macos_version |  Target macOS version (`"X.Y"`) when `os = "osx"`. Defaults to the value configured in `pycross.configure_toolchains()`.   | String | optional |  `""`  |
| <a id="poetry.environment-musl_version"></a>musl_version |  Target musl version (`"X.Y"`) when `os = "linux"` and `libc = "musl"`. Defaults to the value configured in `pycross.configure_toolchains()`.   | String | optional |  `""`  |
| <a id="poetry.environment-os"></a>os |  Target `@platforms//os` constraint name (e.g. `"linux"`, `"osx"`, `"windows"`).   | String | required |  |
| <a id="poetry.environment-python_versions"></a>python_versions |  Non-empty list of Python versions (e.g. `["3.12"]` or `["3.12.8"]`) supported on this environment. `X.Y` covers final `X.Y.0+` releases; pass the full string (e.g. `"3.15.0a3"`) when matching prerelease `python_full_version` markers.   | List of strings | required |  |
| <a id="poetry.environment-workspace"></a>workspace |  The workspace name (optional if the declaring module defines one workspace). Use `"*"` to apply across all workspaces declared by this module.   | String | optional |  `""`  |

<a id="poetry.workspace"></a>

### workspace

Declare a poetry workspace from a shared lock file.

**Attributes**

| Name  | Description | Type | Mandatory | Default |
| :------------- | :------------- | :------------- | :------------- | :------------- |
| <a id="poetry.workspace-name"></a>name |  Workspace name. Used to link members to this workspace.   | <a href="https://bazel.build/concepts/labels#target-names">Name</a> | required |  |
| <a id="poetry.workspace-extra_project_files"></a>extra_project_files |  Optional list of extra pyproject.toml files to consider.   | <a href="https://bazel.build/concepts/labels">List of labels</a> | optional |  `[]`  |
| <a id="poetry.workspace-local_wheels"></a>local_wheels |  A list of local .whl files to consider when processing lock files.   | <a href="https://bazel.build/concepts/labels">List of labels</a> | optional |  `[]`  |
| <a id="poetry.workspace-lock_file"></a>lock_file |  The shared lock file for the workspace.   | <a href="https://bazel.build/concepts/labels">Label</a> | required |  |
| <a id="poetry.workspace-pypi_indexes"></a>pypi_indexes |  Simple Repository API (PEP 503/691) index URLs, e.g. `https://pypi.org/simple`. Lock entries without a download URL or per-package index are looked up in each index in order. Defaults to PyPI.   | List of strings | optional |  `[]`  |


