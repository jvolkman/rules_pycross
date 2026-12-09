<!-- Generated with Stardoc: http://skydoc.bazel.build -->

Setuptools build backend for rules_pycross.

<a id="setuptools_build"></a>

## setuptools_build

<pre>
load("@rules_pycross//pycross/backends:setuptools.bzl", "setuptools_build")

setuptools_build(<a href="#setuptools_build-name">name</a>, <a href="#setuptools_build-deps">deps</a>, <a href="#setuptools_build-data">data</a>, <a href="#setuptools_build-build_deps">build_deps</a>, <a href="#setuptools_build-build_env">build_env</a>, <a href="#setuptools_build-build_requires">build_requires</a>, <a href="#setuptools_build-config_settings">config_settings</a>, <a href="#setuptools_build-copts">copts</a>,
                 <a href="#setuptools_build-linkopts">linkopts</a>, <a href="#setuptools_build-native_deps">native_deps</a>, <a href="#setuptools_build-path_tools">path_tools</a>, <a href="#setuptools_build-pkg_config_files">pkg_config_files</a>, <a href="#setuptools_build-post_build_hooks">post_build_hooks</a>,
                 <a href="#setuptools_build-pre_build_hooks">pre_build_hooks</a>, <a href="#setuptools_build-pre_build_patches">pre_build_patches</a>, <a href="#setuptools_build-repair_exclude_globs">repair_exclude_globs</a>, <a href="#setuptools_build-required_build_packages">required_build_packages</a>,
                 <a href="#setuptools_build-resource_size">resource_size</a>, <a href="#setuptools_build-sdist">sdist</a>, <a href="#setuptools_build-site_hooks">site_hooks</a>, <a href="#setuptools_build-source_dir">source_dir</a>, <a href="#setuptools_build-target_environment">target_environment</a>, <a href="#setuptools_build-tool_deps">tool_deps</a>,
                 <a href="#setuptools_build-whldir_name">whldir_name</a>)
</pre>



**ATTRIBUTES**


| Name  | Description | Type | Mandatory | Default |
| :------------- | :------------- | :------------- | :------------- | :------------- |
| <a id="setuptools_build-name"></a>name |  A unique name for this target.   | <a href="https://bazel.build/concepts/labels#target-names">Name</a> | required |  |
| <a id="setuptools_build-deps"></a>deps |  Runtime dependencies of the package, available on the build's Python path.   | <a href="https://bazel.build/concepts/labels">List of labels</a> | optional |  `[]`  |
| <a id="setuptools_build-data"></a>data |  Additional data and dependencies used by the build. These files are made available in the sandbox and can be referenced via $(location) in build_env and config_settings values.   | <a href="https://bazel.build/concepts/labels">List of labels</a> | optional |  `[]`  |
| <a id="setuptools_build-build_deps"></a>build_deps |  Build-time Python packages (e.g. `build-system.requires`), available on the build's Python path.   | <a href="https://bazel.build/concepts/labels">List of labels</a> | optional |  `[]`  |
| <a id="setuptools_build-build_env"></a>build_env |  Environment variables passed to the sdist build. Values are subject to $(location) expansion.   | <a href="https://bazel.build/rules/lib/core/dict">Dictionary: String -> String</a> | optional |  `{}`  |
| <a id="setuptools_build-build_requires"></a>build_requires |  PEP 508 requirement strings from `pyproject.toml`'s `build-system.requires`, used to warn when a resolved build dependency version does not satisfy its version specifier.   | List of strings | optional |  `[]`  |
| <a id="setuptools_build-config_settings"></a>config_settings |  PEP 517 `config_settings` passed to the build backend. Values are subject to $(location) expansion.   | <a href="https://bazel.build/rules/lib/core/dict">Dictionary: String -> List of strings</a> | optional |  `{}`  |
| <a id="setuptools_build-copts"></a>copts |  Extra C/C++ compiler flags, appended after the toolchain flags.   | List of strings | optional |  `[]`  |
| <a id="setuptools_build-linkopts"></a>linkopts |  Extra linker flags, appended after the toolchain flags and `native_deps` linkopts.   | List of strings | optional |  `[]`  |
| <a id="setuptools_build-native_deps"></a>native_deps |  C/C++ libraries whose headers, libraries, and transitive linkopts are made available to the build. On POSIX toolchains, transitive `linkopts` and `additional_linker_inputs` are forwarded verbatim to sdist links (both extension `.so`/`.dylib` links and feature-probe executables) before the rule's own `linkopts`. Native MSVC builds skip the POSIX compiler wrapper and do not forward them. Binary-only flags incompatible with Python extensions (such as `-Wl,-z,defs` / `--no-undefined`, symbol-hiding version scripts, or `-static`) are not filtered and will fail extension or cdylib links, matching `cc_binary(linkshared = True)`; fix those flags on the `cc_library` or pass a target without them.   | <a href="https://bazel.build/concepts/labels">List of labels</a> | optional |  `[]`  |
| <a id="setuptools_build-path_tools"></a>path_tools |  A list of binary targets placed on PATH during the build. Targets can be raw executables or pycross_path_tool targets.   | <a href="https://bazel.build/concepts/labels">List of labels</a> | optional |  `[]`  |
| <a id="setuptools_build-pkg_config_files"></a>pkg_config_files |  pkg-config `.pc` files made available to the build (e.g. from `pycross_cc_pkg_config`).   | <a href="https://bazel.build/concepts/labels">List of labels</a> | optional |  `[]`  |
| <a id="setuptools_build-post_build_hooks"></a>post_build_hooks |  Executables to run after the wheel is built. Each hook receives PYCROSS_WHEEL_FILE pointing to the built wheel.   | <a href="https://bazel.build/concepts/labels">List of labels</a> | optional |  `[]`  |
| <a id="setuptools_build-pre_build_hooks"></a>pre_build_hooks |  Executables to run before building the wheel. Each hook receives PYCROSS_CONFIG_SETTINGS_FILE and PYCROSS_ENV_VARS_FILE environment variables pointing to JSON files it may read and modify (set an env key to null in PYCROSS_ENV_VARS_FILE to unset it).   | <a href="https://bazel.build/concepts/labels">List of labels</a> | optional |  `[]`  |
| <a id="setuptools_build-pre_build_patches"></a>pre_build_patches |  Patch files to apply to the sdist source tree before building.   | <a href="https://bazel.build/concepts/labels">List of labels</a> | optional |  `[]`  |
| <a id="setuptools_build-repair_exclude_globs"></a>repair_exclude_globs |  Shared library globs to exclude from wheel repair; assumed provided at runtime.   | List of strings | optional |  `[]`  |
| <a id="setuptools_build-required_build_packages"></a>required_build_packages |  PEP 503 normalized names of packages required by build-system.requires. Used to validate that all needed build tools are present in build_deps or tool_deps.   | List of strings | optional |  `[]`  |
| <a id="setuptools_build-resource_size"></a>resource_size |  Set the approximate size of this build, which controls two things:<br><br>1. The Bazel scheduler reservation, so large builds don't all run at once. 2. The parallelism passed to the underlying build system via environment    variables (CMAKE_BUILD_PARALLEL_LEVEL, GNUMAKEFLAGS, NINJA_JOBS, etc.).<br><br>Build tool parallelism is set to the scheduler reservation plus a small overcommit (default +2, matching ninja's ncpus+2 convention). This hides I/O latency and lets configure_make targets — whose configure phase is always serial — make better use of their allocation during the parallel make phase. The overcommit can be tuned with @rules_pycross//pycross/settings:parallelism_overcommit.<br><br>Each size maps to a cpu and mem value that can be overridden per-size. See @rules_pycross//pycross/settings:size_{size}_{cpu\|mem}.<br><br>The `serial` size is special: it fixes cpu=1 with no overcommit, for packages that are known-broken under parallel builds.   | String | optional |  `"default"`  |
| <a id="setuptools_build-sdist"></a>sdist |  The sdist archive to build.   | <a href="https://bazel.build/concepts/labels">Label</a> | required |  |
| <a id="setuptools_build-site_hooks"></a>site_hooks |  Python code snippets to execute on interpreter startup during builds.   | List of strings | optional |  `[]`  |
| <a id="setuptools_build-source_dir"></a>source_dir |  Subdirectory within the sdist source tree to build.   | String | optional |  `""`  |
| <a id="setuptools_build-target_environment"></a>target_environment |  The target environment mapping JSON (resolved dynamically via alias filegroup).   | <a href="https://bazel.build/concepts/labels">Label</a> | optional |  `"@rules_pycross//pycross/private:default_target_platform"`  |
| <a id="setuptools_build-tool_deps"></a>tool_deps |  Python build tool packages (`setuptools` and `wheel`). The generated `@<repo>//_backend` macro fills these in from the lock file.   | <a href="https://bazel.build/concepts/labels">List of labels</a> | optional |  `[]`  |
| <a id="setuptools_build-whldir_name"></a>whldir_name |  Name for the output .whldir TreeArtifact directory (e.g., 'numpy-1.24.0.whldir'). If empty, defaults to '{name}.whldir'.   | String | optional |  `""`  |


<a id="setuptools"></a>

## setuptools

<pre>
setuptools = use_extension("@rules_pycross//pycross/backends:setuptools.bzl", "setuptools")
setuptools.override(<a href="#setuptools.override-name">name</a>, <a href="#setuptools.override-data">data</a>, <a href="#setuptools.override-build_env">build_env</a>, <a href="#setuptools.override-config_settings">config_settings</a>, <a href="#setuptools.override-copts">copts</a>, <a href="#setuptools.override-linkopts">linkopts</a>, <a href="#setuptools.override-native_deps">native_deps</a>,
                    <a href="#setuptools.override-path_tools">path_tools</a>, <a href="#setuptools.override-post_build_hooks">post_build_hooks</a>, <a href="#setuptools.override-pre_build_hooks">pre_build_hooks</a>, <a href="#setuptools.override-repair_exclude_globs">repair_exclude_globs</a>, <a href="#setuptools.override-tool_deps">tool_deps</a>,
                    <a href="#setuptools.override-workspace">workspace</a>)
</pre>


**TAG CLASSES**

<a id="setuptools.override"></a>

### override

Specify setuptools-specific package overrides.

**Attributes**

| Name  | Description | Type | Mandatory | Default |
| :------------- | :------------- | :------------- | :------------- | :------------- |
| <a id="setuptools.override-name"></a>name |  The package name, `name@version`, or '*' to apply to all packages built with this backend. For a package `name@version`, matching entries are layered from least to most specific (`*`, then `name`, then `name@version`); each field set by a more specific entry replaces the less specific value. The version must match a locked version exactly.   | <a href="https://bazel.build/concepts/labels#target-names">Name</a> | required |  |
| <a id="setuptools.override-data"></a>data |  Additional data and dependencies used by the build.   | <a href="https://bazel.build/concepts/labels">List of labels</a> | optional |  `[]`  |
| <a id="setuptools.override-build_env"></a>build_env |  Extra environment variables passed to the sdist build.   | <a href="https://bazel.build/rules/lib/core/dict">Dictionary: String -> String</a> | optional |  `{}`  |
| <a id="setuptools.override-config_settings"></a>config_settings |  Setup configuration arguments.   | <a href="https://bazel.build/rules/lib/core/dict">Dictionary: String -> List of strings</a> | optional |  `{}`  |
| <a id="setuptools.override-copts"></a>copts |  Extra C++ compiler options.   | List of strings | optional |  `[]`  |
| <a id="setuptools.override-linkopts"></a>linkopts |  Extra linker options.   | List of strings | optional |  `[]`  |
| <a id="setuptools.override-native_deps"></a>native_deps |  CC dependencies to link against.   | <a href="https://bazel.build/concepts/labels">List of labels</a> | optional |  `[]`  |
| <a id="setuptools.override-path_tools"></a>path_tools |  A list of binary targets placed on PATH during the build, under their basename. Wrap a target in `pycross_path_tool` to give it a different name on PATH.   | <a href="https://bazel.build/concepts/labels">List of labels</a> | optional |  `[]`  |
| <a id="setuptools.override-post_build_hooks"></a>post_build_hooks |  Executables to run after the wheel is built.   | <a href="https://bazel.build/concepts/labels">List of labels</a> | optional |  `[]`  |
| <a id="setuptools.override-pre_build_hooks"></a>pre_build_hooks |  Executables to run before building the wheel.   | <a href="https://bazel.build/concepts/labels">List of labels</a> | optional |  `[]`  |
| <a id="setuptools.override-repair_exclude_globs"></a>repair_exclude_globs |  Shared library globs to exclude from wheel repair; assumed provided at runtime.   | List of strings | optional |  `[]`  |
| <a id="setuptools.override-tool_deps"></a>tool_deps |  Overrides for the backend's tool packages, keyed by tool package name (e.g. `{"cmake": "@other//cmake:pkg"}`). Each entry replaces the auto-detected default for that tool, or adds it if the tool is not in the lock. Keys must be one of the backend's tool packages (or `repairwheel`), and each value must be a pycross package target for that package.   | Dictionary: String -> Label | optional |  `{}`  |
| <a id="setuptools.override-workspace"></a>workspace |  The workspace whose packages this override applies to.   | String | required |  |


