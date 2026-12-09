<!-- Generated with Stardoc: http://skydoc.bazel.build -->

Public API for pycross backend module authors.

This module provides the building blocks needed to implement custom
wheel-building rules and override extensions that integrate with
rules_pycross.

<a id="PycrossExtractedToolInfo"></a>

## PycrossExtractedToolInfo

<pre>
load("@rules_pycross//pycross:backend.bzl", "PycrossExtractedToolInfo")

PycrossExtractedToolInfo(<a href="#PycrossExtractedToolInfo-name">name</a>, <a href="#PycrossExtractedToolInfo-file">file</a>)
</pre>

Extracted tool executable from a wheel package target.

**FIELDS**

| Name  | Description |
| :------------- | :------------- |
| <a id="PycrossExtractedToolInfo-name"></a>name |  str: executable name to place on PATH.    |
| <a id="PycrossExtractedToolInfo-file"></a>file |  File: extracted executable file.    |


<a id="PycrossExtractedWheelInfo"></a>

## PycrossExtractedWheelInfo

<pre>
load("@rules_pycross//pycross:backend.bzl", "PycrossExtractedWheelInfo")

PycrossExtractedWheelInfo(<a href="#PycrossExtractedWheelInfo-site_packages">site_packages</a>, <a href="#PycrossExtractedWheelInfo-venv_manifest">venv_manifest</a>)
</pre>

Information about an extracted (installed) Python wheel.

**FIELDS**

| Name  | Description |
| :------------- | :------------- |
| <a id="PycrossExtractedWheelInfo-site_packages"></a>site_packages |  File (TreeArtifact): The wheel installation root directory containing `site-packages/` (and any `bin/`, `data/`, or `include/` directories).    |
| <a id="PycrossExtractedWheelInfo-venv_manifest"></a>venv_manifest |  File \| None: Per-wheel venv layout manifest produced during installation, used by `pycross_py_binary` and `pycross_py_test` to plan merged virtual environments without reading the wheel TreeArtifact.    |


<a id="PycrossPackageInfo"></a>

## PycrossPackageInfo

<pre>
load("@rules_pycross//pycross:backend.bzl", "PycrossPackageInfo")

PycrossPackageInfo(<a href="#PycrossPackageInfo-package_name">package_name</a>, <a href="#PycrossPackageInfo-package_version">package_version</a>, <a href="#PycrossPackageInfo-site_paths">site_paths</a>, <a href="#PycrossPackageInfo-site_paths_exact">site_paths_exact</a>, <a href="#PycrossPackageInfo-bin_paths">bin_paths</a>,
                   <a href="#PycrossPackageInfo-data_paths">data_paths</a>, <a href="#PycrossPackageInfo-include_paths">include_paths</a>)
</pre>

Information about a Python package (e.g. from a lockfile).

**FIELDS**

| Name  | Description |
| :------------- | :------------- |
| <a id="PycrossPackageInfo-package_name"></a>package_name |  string: The normalized package name.    |
| <a id="PycrossPackageInfo-package_version"></a>package_version |  string: The package version.    |
| <a id="PycrossPackageInfo-site_paths"></a>site_paths |  list of strings: The site-packages paths provided by this package.    |
| <a id="PycrossPackageInfo-site_paths_exact"></a>site_paths_exact |  bool: Whether site_paths is exact (from wheel inspection or explicit annotation) rather than a repo-time sdist guess.    |
| <a id="PycrossPackageInfo-bin_paths"></a>bin_paths |  list of strings: The bin paths provided by this package.    |
| <a id="PycrossPackageInfo-data_paths"></a>data_paths |  list of strings: The data paths provided by this package.    |
| <a id="PycrossPackageInfo-include_paths"></a>include_paths |  list of strings: The include paths provided by this package.    |


<a id="defer_build_error"></a>

## defer_build_error

<pre>
load("@rules_pycross//pycross:backend.bzl", "defer_build_error")

defer_build_error(<a href="#defer_build_error-ctx">ctx</a>, <a href="#defer_build_error-errors">errors</a>)
</pre>

Reports sdist build configuration errors at execution time.

Build rules call this instead of `fail()` when they detect, during analysis,
that a build cannot succeed (e.g. missing build-system packages or tools).
Returning providers backed by a failing action, rather than failing
analysis, keeps analysis-only consumers (aspects, `cquery`) working for
packages that are never actually built, while any real build of the package
still fails with the same message. This mirrors Bazel's validation-action
pattern.


**PARAMETERS**


| Name  | Description | Default Value |
| :------------- | :------------- | :------------- |
| <a id="defer_build_error-ctx"></a>ctx |  The build rule context (must include `COMMON_BUILD_ATTRS`).   |  none |
| <a id="defer_build_error-errors"></a>errors |  list[str], the error messages. Must be non-empty.   |  none |

**RETURNS**

list of providers for the build rule to return.


<a id="encode_build_system_attrs"></a>

## encode_build_system_attrs

<pre>
load("@rules_pycross//pycross:backend.bzl", "encode_build_system_attrs")

encode_build_system_attrs(<a href="#encode_build_system_attrs-tag">tag</a>)
</pre>

Encode override attributes from a tag into a backend_attrs dict.

Serializes every truthy attribute on `tag` (excluding routing keys `name`
and `workspace`), converting `Label` values (including inside lists and
dicts) to strings before JSON encoding. Falsy defaults (`""`, `[]`, `{}`,
`None`, `False`, `0`) are omitted so unset tag attributes do not overwrite
less-specific wildcard overrides during merging.


**PARAMETERS**


| Name  | Description | Default Value |
| :------------- | :------------- | :------------- |
| <a id="encode_build_system_attrs-tag"></a>tag |  A module tag carrying backend override attributes.   |  none |

**RETURNS**

A dict of JSON-encoded backend attribute values.


<a id="extract_cc_layer"></a>

## extract_cc_layer

<pre>
load("@rules_pycross//pycross:backend.bzl", "extract_cc_layer")

extract_cc_layer(<a href="#extract_cc_layer-ctx">ctx</a>, <a href="#extract_cc_layer-native_deps">native_deps</a>, <a href="#extract_cc_layer-copts">copts</a>, <a href="#extract_cc_layer-linkopts">linkopts</a>)
</pre>

Extracts CC toolchain info, headers, and libraries from native deps.

Requires the calling rule to declare:
    - fragments = ["cpp"]
    - toolchains = ["@bazel_tools//tools/cpp:toolchain_type"]
    - _cc_toolchain attr
    - _os_* and _cpu_* constraint attrs


**PARAMETERS**


| Name  | Description | Default Value |
| :------------- | :------------- | :------------- |
| <a id="extract_cc_layer-ctx"></a>ctx |  The rule context.   |  none |
| <a id="extract_cc_layer-native_deps"></a>native_deps |  list[Target], targets providing CcInfo.   |  none |
| <a id="extract_cc_layer-copts"></a>copts |  list[str], extra compiler flags.   |  none |
| <a id="extract_cc_layer-linkopts"></a>linkopts |  list[str], extra linker flags.   |  none |

**RETURNS**

struct(
      config_json = File,      # the serialized CC config
      transitive_files = depset, # all files needed at build time
      make_vars = dict,        # template variables from deps
  )


<a id="extract_wheel_tools"></a>

## extract_wheel_tools

<pre>
load("@rules_pycross//pycross:backend.bzl", "extract_wheel_tools")

extract_wheel_tools(<a href="#extract_wheel_tools-tool_deps">tool_deps</a>, <a href="#extract_wheel_tools-required_names">required_names</a>)
</pre>

Collects aspect-extracted tool executables from grouped tool_deps.

**PARAMETERS**


| Name  | Description | Default Value |
| :------------- | :------------- | :------------- |
| <a id="extract_wheel_tools-tool_deps"></a>tool_deps |  dict[str, list[Target]], targets grouped by `group_tool_deps()`.   |  none |
| <a id="extract_wheel_tools-required_names"></a>required_names |  sequence[str], required tool package names to extract.   |  none |

**RETURNS**

A tuple `(tool_executables, missing_errors)` where `tool_executables` is a
  list of `struct(name, file)` and `missing_errors` is a list of error strings
  for any required tools absent from `tool_deps`.


<a id="get_resource_set"></a>

## get_resource_set

<pre>
load("@rules_pycross//pycross:backend.bzl", "get_resource_set")

get_resource_set(<a href="#get_resource_set-attr">attr</a>)
</pre>

get the resource set as configured by the settings and attrs

**PARAMETERS**


| Name  | Description | Default Value |
| :------------- | :------------- | :------------- |
| <a id="get_resource_set-attr"></a>attr |  the ctx.attr associated with the target   |  none |

**RETURNS**

A struct with:
      - resource_set: the resource_set callback, or None if bazel default
      - cpu: cpu_cores, or 0 if bazel default
      - mem: mem in MB, or 0 if bazel default
      - allow_cpu_overcommit: True if the build tool may use more
        parallelism than the scheduler reservation (False for sizes
        like "serial" that must enforce an exact -j value)
      - parallelism: The final integer number of parallel jobs to run


<a id="get_unzipped_wheel"></a>

## get_unzipped_wheel

<pre>
load("@rules_pycross//pycross:backend.bzl", "get_unzipped_wheel")

get_unzipped_wheel(<a href="#get_unzipped_wheel-target">target</a>)
</pre>

Extracts the site_packages TreeArtifact from a target.

**PARAMETERS**


| Name  | Description | Default Value |
| :------------- | :------------- | :------------- |
| <a id="get_unzipped_wheel-target"></a>target |  Target, must provide PycrossExtractedWheelInfo.   |  none |

**RETURNS**

File (TreeArtifact): the installed site-packages directory.


<a id="group_tool_deps"></a>

## group_tool_deps

<pre>
load("@rules_pycross//pycross:backend.bzl", "group_tool_deps")

group_tool_deps(<a href="#group_tool_deps-tool_deps_list">tool_deps_list</a>)
</pre>

Groups tool_deps by PycrossPackageInfo.package_name.

**PARAMETERS**


| Name  | Description | Default Value |
| :------------- | :------------- | :------------- |
| <a id="group_tool_deps-tool_deps_list"></a>tool_deps_list |  list[Target], targets that may carry PycrossPackageInfo.   |  none |

**RETURNS**

dict[str, list[Target]]: targets keyed by normalized package name.


<a id="make_override_extension"></a>

## make_override_extension

<pre>
load("@rules_pycross//pycross:backend.bzl", "make_override_extension")

make_override_extension(<a href="#make_override_extension-backend_name">backend_name</a>, <a href="#make_override_extension-build_backend">build_backend</a>, <a href="#make_override_extension-override_attrs">override_attrs</a>)
</pre>

Create a module extension for a build-system backend.

**PARAMETERS**


| Name  | Description | Default Value |
| :------------- | :------------- | :------------- |
| <a id="make_override_extension-backend_name"></a>backend_name |  Short name (e.g. "setuptools"). Used to name the generated overrides repo as `<backend_name>_overrides`.   |  none |
| <a id="make_override_extension-build_backend"></a>build_backend |  The build backend identifier string stored in the override JSON (e.g. "setuptools_build").   |  none |
| <a id="make_override_extension-override_attrs"></a>override_attrs |  The tag attribute dict for the `override` tag class.   |  none |

**RETURNS**

A `module_extension` value.


<a id="make_wheel_tool_aspect"></a>

## make_wheel_tool_aspect

<pre>
load("@rules_pycross//pycross:backend.bzl", "make_wheel_tool_aspect")

make_wheel_tool_aspect(<a href="#make_wheel_tool_aspect-tool_names">tool_names</a>)
</pre>

Creates an aspect that extracts named executables from wheel tool_deps.

Assign the returned aspect to a top-level symbol in your `.bzl` file and
attach it to the rule's `tool_deps` attribute so each tool binary is
extracted once per tool target rather than once per sdist build target.


**PARAMETERS**


| Name  | Description | Default Value |
| :------------- | :------------- | :------------- |
| <a id="make_wheel_tool_aspect-tool_names"></a>tool_names |  sequence[str], PEP 503 normalized package/binary names to extract.   |  none |

**RETURNS**

An aspect providing `PycrossExtractedToolInfo` on matching targets.


<a id="merge_backend_overrides"></a>

## merge_backend_overrides

<pre>
load("@rules_pycross//pycross:backend.bzl", "merge_backend_overrides")

merge_backend_overrides(<a href="#merge_backend_overrides-scope">scope</a>, <a href="#merge_backend_overrides-pkg_name">pkg_name</a>, <a href="#merge_backend_overrides-version">version</a>)
</pre>

Merge wildcard, package-specific, and version-specific backend overrides.

Entries are layered from least to most specific: "*", then "name", then
"name@version". Each layer overrides individual fields of the previous ones.
Fields are replaced, not merged (i.e. if both wildcard and specific set copts,
the more specific value wins entirely).


**PARAMETERS**


| Name  | Description | Default Value |
| :------------- | :------------- | :------------- |
| <a id="merge_backend_overrides-scope"></a>scope |  dict mapping override keys ("*", "name", or "name@version") to {backend_name: backend_attrs} dicts.   |  none |
| <a id="merge_backend_overrides-pkg_name"></a>pkg_name |  the normalized package name to look up.   |  none |
| <a id="merge_backend_overrides-version"></a>version |  optional package version; enables "name@version" entries.   |  `""` |

**RETURNS**

A merged dict of {backend_name: backend_attrs}, or empty dict.


<a id="register_bin_extract_action"></a>

## register_bin_extract_action

<pre>
load("@rules_pycross//pycross:backend.bzl", "register_bin_extract_action")

register_bin_extract_action(<a href="#register_bin_extract_action-ctx">ctx</a>, <a href="#register_bin_extract_action-wheel_dir">wheel_dir</a>, <a href="#register_bin_extract_action-binary_name">binary_name</a>)
</pre>

Extracts an executable (native binary or console script) from a wheel's bin/ directory.

**PARAMETERS**


| Name  | Description | Default Value |
| :------------- | :------------- | :------------- |
| <a id="register_bin_extract_action-ctx"></a>ctx |  The rule or aspect context.   |  none |
| <a id="register_bin_extract_action-wheel_dir"></a>wheel_dir |  File, the tree artifact of the installed wheel directory.   |  none |
| <a id="register_bin_extract_action-binary_name"></a>binary_name |  str, name of the binary or console script.   |  none |

**RETURNS**

struct(
      name = str,
      file = File,
  )


<a id="register_pep517_action"></a>

## register_pep517_action

<pre>
load("@rules_pycross//pycross:backend.bzl", "register_pep517_action")

register_pep517_action(<a href="#register_pep517_action-ctx">ctx</a>, <a href="#register_pep517_action-builder">builder</a>, <a href="#register_pep517_action-additional_build_deps">additional_build_deps</a>, <a href="#register_pep517_action-layers">layers</a>, <a href="#register_pep517_action-tool_executables">tool_executables</a>, <a href="#register_pep517_action-extra_files">extra_files</a>,
                       <a href="#register_pep517_action-extra_inputs">extra_inputs</a>, <a href="#register_pep517_action-env">env</a>, <a href="#register_pep517_action-resource_set">resource_set</a>)
</pre>

Registers the PEP 517 wheel build action.

Common attributes (`sdist`, `deps`, `build_deps`, `build_requires`, `tool_deps`,
`site_hooks`, `pre_build_patches`, `config_settings`, `pkg_config_files`) are
extracted directly from `ctx.attr`/`ctx.file`/`ctx.files`. When `build_requires`
is set, version specifiers are validated against `PycrossPackageInfo` versions on
`build_deps`, `additional_build_deps`, and `tool_deps` during analysis.
This avoids repetitive plumbing in each build rule implementation.


**PARAMETERS**


| Name  | Description | Default Value |
| :------------- | :------------- | :------------- |
| <a id="register_pep517_action-ctx"></a>ctx |  The rule context.   |  none |
| <a id="register_pep517_action-builder"></a>builder |  Target, the builder executable.   |  none |
| <a id="register_pep517_action-additional_build_deps"></a>additional_build_deps |  list[Target], extra build-time deps to merge with ctx.attr.build_deps.   |  `[]` |
| <a id="register_pep517_action-layers"></a>layers |  list[struct], CC/Rust environment from extract_*_layer().   |  `[]` |
| <a id="register_pep517_action-tool_executables"></a>tool_executables |  list[struct(name, file)], executables to place on PATH.   |  `[]` |
| <a id="register_pep517_action-extra_files"></a>extra_files |  dict[str, File], files to inject into the sdist directory before building, keyed by their target filename (e.g. "package.json").   |  `{}` |
| <a id="register_pep517_action-extra_inputs"></a>extra_inputs |  list[File], extra inputs to the action.   |  `[]` |
| <a id="register_pep517_action-env"></a>env |  dict[str, str], extra environment variables to pass to the action.   |  `{}` |
| <a id="register_pep517_action-resource_set"></a>resource_set |  function or dict, resource requirements for the action.   |  `None` |

**RETURNS**

struct(
      wheel_dir = File,  # TreeArtifact containing one .whl file
  )


<a id="register_repair_action"></a>

## register_repair_action

<pre>
load("@rules_pycross//pycross:backend.bzl", "register_repair_action")

register_repair_action(<a href="#register_repair_action-ctx">ctx</a>, <a href="#register_repair_action-input_wheel_dir">input_wheel_dir</a>, <a href="#register_repair_action-repair_tool">repair_tool</a>, <a href="#register_repair_action-native_deps">native_deps</a>, <a href="#register_repair_action-target_environment">target_environment</a>,
                       <a href="#register_repair_action-repair_exclude_globs">repair_exclude_globs</a>, <a href="#register_repair_action-repair_deps">repair_deps</a>, <a href="#register_repair_action-resource_set">resource_set</a>)
</pre>

Registers the repairwheel action to bundle native shared libs.

**PARAMETERS**


| Name  | Description | Default Value |
| :------------- | :------------- | :------------- |
| <a id="register_repair_action-ctx"></a>ctx |  The rule context.   |  none |
| <a id="register_repair_action-input_wheel_dir"></a>input_wheel_dir |  File, the input wheel directory TreeArtifact.   |  none |
| <a id="register_repair_action-repair_tool"></a>repair_tool |  Target, the repair_wheel executable.   |  none |
| <a id="register_repair_action-native_deps"></a>native_deps |  list[Target], CcInfo deps whose shared libs to bundle. Shared libraries from `pycross_wheel_cc_import` targets belong to other wheels: repair can find them, but excludes them from the repaired wheel.   |  `[]` |
| <a id="register_repair_action-target_environment"></a>target_environment |  File (optional), the target environment JSON.   |  `None` |
| <a id="register_repair_action-repair_exclude_globs"></a>repair_exclude_globs |  list[str], shared library globs to leave unbundled.   |  `[]` |
| <a id="register_repair_action-repair_deps"></a>repair_deps |  list[Target], optional PyInfo targets (e.g. user-provided repairwheel) whose site-packages are prepended to PYTHONPATH, shadowing the bundled version.   |  `[]` |
| <a id="register_repair_action-resource_set"></a>resource_set |  function or dict, resource requirements for the action.   |  `None` |

**RETURNS**

struct(
      wheel_dir = File,      # tree artifact of repaired wheel contents
  )


<a id="resolve_path_tools"></a>

## resolve_path_tools

<pre>
load("@rules_pycross//pycross:backend.bzl", "resolve_path_tools")

resolve_path_tools(<a href="#resolve_path_tools-ctx">ctx</a>)
</pre>

Resolve path_tools attr into a list of tool executable structs.

Each entry in ``ctx.attr.path_tools`` is either:
- A ``pycross_path_tool`` target (carries ``PycrossPathToolInfo``) — uses
  the custom name from the provider.
- A plain executable target — uses the executable's basename.


**PARAMETERS**


| Name  | Description | Default Value |
| :------------- | :------------- | :------------- |
| <a id="resolve_path_tools-ctx"></a>ctx |  Rule context with a ``path_tools`` label_list attr.   |  none |

**RETURNS**

list[struct]: Each struct has ``name``, ``file``, and ``files_to_run``.


<a id="run_wheel_build"></a>

## run_wheel_build

<pre>
load("@rules_pycross//pycross:backend.bzl", "run_wheel_build")

run_wheel_build(<a href="#run_wheel_build-ctx">ctx</a>, <a href="#run_wheel_build-builder">builder</a>, <a href="#run_wheel_build-additional_build_deps">additional_build_deps</a>, <a href="#run_wheel_build-layers">layers</a>, <a href="#run_wheel_build-tool_executables">tool_executables</a>, <a href="#run_wheel_build-extra_files">extra_files</a>,
                <a href="#run_wheel_build-extra_inputs">extra_inputs</a>, <a href="#run_wheel_build-env">env</a>, <a href="#run_wheel_build-parallelism_env_vars">parallelism_env_vars</a>, <a href="#run_wheel_build-native_deps">native_deps</a>, <a href="#run_wheel_build-repair_deps">repair_deps</a>)
</pre>

Runs the standard PEP 517 build and wheel repair tail for a backend rule.

Computes the action resource set, populates `MAKEFLAGS` and any backend-specific
`parallelism_env_vars` when parallelism is configured, registers the PEP 517 build
and wheel repair actions, and returns `[DefaultInfo, OutputGroupInfo(raw_wheel=...)]`.


**PARAMETERS**


| Name  | Description | Default Value |
| :------------- | :------------- | :------------- |
| <a id="run_wheel_build-ctx"></a>ctx |  The rule context (must declare `COMMON_BUILD_ATTRS` and `REPAIR_BUILD_ATTRS`).   |  none |
| <a id="run_wheel_build-builder"></a>builder |  Target, the PEP 517 builder executable.   |  none |
| <a id="run_wheel_build-additional_build_deps"></a>additional_build_deps |  list[Target], extra build-time Python deps merged with `ctx.attr.build_deps`.   |  `[]` |
| <a id="run_wheel_build-layers"></a>layers |  list[struct], layer configs (e.g. from `extract_cc_layer()`).   |  `[]` |
| <a id="run_wheel_build-tool_executables"></a>tool_executables |  list[struct(name, file)], executables to place on PATH.   |  `[]` |
| <a id="run_wheel_build-extra_files"></a>extra_files |  dict[str, File], files to inject into the sdist directory before building.   |  `{}` |
| <a id="run_wheel_build-extra_inputs"></a>extra_inputs |  list[File], extra inputs to the build action.   |  `[]` |
| <a id="run_wheel_build-env"></a>env |  dict[str, str], extra programmatic environment variables for the build action.   |  `{}` |
| <a id="run_wheel_build-parallelism_env_vars"></a>parallelism_env_vars |  sequence[str], additional env var names (besides `MAKEFLAGS`) to populate with `str(resources.parallelism)` when parallelism > 0.   |  `()` |
| <a id="run_wheel_build-native_deps"></a>native_deps |  optional list[Target], CcInfo deps for repair; defaults to `ctx.attr.native_deps` if present.   |  `None` |
| <a id="run_wheel_build-repair_deps"></a>repair_deps |  list[Target], optional PyInfo targets (e.g. `repairwheel` override) for repair.   |  `[]` |

**RETURNS**

list of providers: `[DefaultInfo, OutputGroupInfo(raw_wheel = ...)]`.


<a id="create_overrides_repo"></a>

## create_overrides_repo

<pre>
load("@rules_pycross//pycross:backend.bzl", "create_overrides_repo")

create_overrides_repo(<a href="#create_overrides_repo-name">name</a>, <a href="#create_overrides_repo-content">content</a>)
</pre>

**ATTRIBUTES**


| Name  | Description | Type | Mandatory | Default |
| :------------- | :------------- | :------------- | :------------- | :------------- |
| <a id="create_overrides_repo-name"></a>name |  A unique name for this repository.   | <a href="https://bazel.build/concepts/labels#target-names">Name</a> | required |  |
| <a id="create_overrides_repo-content"></a>content |  -   | String | optional |  `""`  |


