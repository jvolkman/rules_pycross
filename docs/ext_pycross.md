<!-- Generated with Stardoc: http://skydoc.bazel.build -->

The pycross extension.

<a id="pycross"></a>

## pycross

<pre>
pycross = use_extension("@rules_pycross//pycross/extensions:pycross.bzl", "pycross")
pycross.configure_interpreter(<a href="#pycross.configure_interpreter-python_defs_file">python_defs_file</a>, <a href="#pycross.configure_interpreter-python_interpreter_target">python_interpreter_target</a>)
pycross.configure_toolchains(<a href="#pycross.configure_toolchains-glibc_version">glibc_version</a>, <a href="#pycross.configure_toolchains-macos_version">macos_version</a>, <a href="#pycross.configure_toolchains-musl_version">musl_version</a>, <a href="#pycross.configure_toolchains-platforms">platforms</a>, <a href="#pycross.configure_toolchains-python_versions">python_versions</a>,
                             <a href="#pycross.configure_toolchains-register_toolchains">register_toolchains</a>)
pycross.environment(<a href="#pycross.environment-name">name</a>, <a href="#pycross.environment-cpu">cpu</a>, <a href="#pycross.environment-freethreaded">freethreaded</a>, <a href="#pycross.environment-glibc_version">glibc_version</a>, <a href="#pycross.environment-implementation">implementation</a>, <a href="#pycross.environment-libc">libc</a>, <a href="#pycross.environment-macos_version">macos_version</a>,
                    <a href="#pycross.environment-musl_version">musl_version</a>, <a href="#pycross.environment-os">os</a>, <a href="#pycross.environment-python_versions">python_versions</a>)
</pre>

Configure rules_pycross.


**TAG CLASSES**

<a id="pycross.configure_interpreter"></a>

### configure_interpreter

Configure the Python interpreter used to run rules_pycross's internal repository tools.

**Attributes**

| Name  | Description | Type | Mandatory | Default |
| :------------- | :------------- | :------------- | :------------- | :------------- |
| <a id="pycross.configure_interpreter-python_defs_file"></a>python_defs_file |  A label to a .bzl file that provides py_binary and py_test.   | <a href="https://bazel.build/concepts/labels">Label</a> | optional |  `None`  |
| <a id="pycross.configure_interpreter-python_interpreter_target"></a>python_interpreter_target |  The label to a python executable to use for invoking internal tools.   | <a href="https://bazel.build/concepts/labels">Label</a> | optional |  `None`  |

<a id="pycross.configure_toolchains"></a>

### configure_toolchains

Restrict the Python versions and set platform version constraints.

**Attributes**

| Name  | Description | Type | Mandatory | Default |
| :------------- | :------------- | :------------- | :------------- | :------------- |
| <a id="pycross.configure_toolchains-glibc_version"></a>glibc_version |  The target's glibc version, for Bazel platforms that match the @platforms//os:linux constraint; wheels tagged up to it are accepted. Must be in the format '2.X', and greater than 2.5. For example, if this value is set to 2.15, wheels tagged manylinux_2_5, manylinux_2_6, ..., manylinux_2_15 will be accepted. Sets the default of `@rules_pycross//pycross/settings:glibc_version`.   | String | optional |  `"2.28"`  |
| <a id="pycross.configure_toolchains-macos_version"></a>macos_version |  The target's macOS version, for Bazel platforms that match the @platforms//os:osx constraint; wheels tagged up to it are accepted. Must be in the format 'X.Y' with X >= 10. For example, if this value is set to 12.0, wheels tagged macosx_10_4, macosx_10_5, ..., macosx_11_0, macosx_12_0 will be accepted. Sets the default of `@rules_pycross//pycross/settings:macos_version`.   | String | optional |  `"15.0"`  |
| <a id="pycross.configure_toolchains-musl_version"></a>musl_version |  The target's musl version, for Bazel platforms that match the @platforms//os:linux constraint when @rules_python//python/config_settings:py_linux_libc is set to 'musl'; wheels tagged up to it are accepted. Sets the default of `@rules_pycross//pycross/settings:musl_version`.   | String | optional |  `"1.2"`  |
| <a id="pycross.configure_toolchains-platforms"></a>platforms |  Deprecated: no-op kept for backwards compatibility. Target platforms are determined by Bazel's `--platforms` flag and registered `rules_python` toolchains.   | List of strings | optional |  `[]`  |
| <a id="pycross.configure_toolchains-python_versions"></a>python_versions |  The list of Python versions to support in by default in Pycross builds. These strings will be X.Y or X.Y.Z depending on how versions were registered with rules_python. By default all registered versions are supported.   | List of strings | optional |  `[]`  |
| <a id="pycross.configure_toolchains-register_toolchains"></a>register_toolchains |  Register toolchains for all rules_python-registered interpreters.   | Boolean | optional |  `True`  |

<a id="pycross.environment"></a>

### environment

Declare a target environment (root module only; ignored in dependency modules) so filtered workspaces only create repositories for the winning wheel per declared environment and skip sdist build repositories (`pycross_sdist_repo`) that are covered by wheels in every declared environment. Raw sdist archive repositories stay declared so explicit `:sdist` targets continue to work. Excluded wheel and sdist build branches point to `manual` sentinel targets emitted inside each affected spoke repository that fail at analysis time if a build selects them, so `bazel query` skips downloading excluded wheels and unreferenced covered sdists and `bazel fetch --all` skips downloading excluded wheels without altering wheel selection order or falling back to sdist builds. Workspaces default to `environments = ["*"]` (all declared environments, or unfiltered when none are declared); dependency-module workspaces ignore their own `environments` attribute and inherit the root module's `["*"]` (except `rules_pycross`'s internal `pycross_internal_deps` workspace).

**Attributes**

| Name  | Description | Type | Mandatory | Default |
| :------------- | :------------- | :------------- | :------------- | :------------- |
| <a id="pycross.environment-name"></a>name |  Optional unique name so root-module workspaces can select this environment via `environments = ["<name>"]`. Must not be `"*"`. Unnamed environments are still included when a workspace uses `environments = ["*"]` (the default).   | <a href="https://bazel.build/concepts/labels#target-names">Name</a> | optional |  `""`  |
| <a id="pycross.environment-cpu"></a>cpu |  Target `@platforms//cpu` constraint name (e.g. `"x86_64"`, `"aarch64"`).   | String | required |  |
| <a id="pycross.environment-freethreaded"></a>freethreaded |  Whether the target interpreter is free-threaded (`"yes"` or `"no"`; CPython only, selecting `cpXYt` ABIs).   | String | optional |  `"no"`  |
| <a id="pycross.environment-glibc_version"></a>glibc_version |  Maximum glibc version (`"2.X"`) accepted when `os = "linux"` and `libc = "glibc"` (wheels tagged up to `2.X` match, keeping the highest-priority compatible wheel). Defaults to the value configured in `pycross.configure_toolchains()`.   | String | optional |  `""`  |
| <a id="pycross.environment-implementation"></a>implementation |  Target Python implementation (`"cpython"` or `"pypy"`).   | String | optional |  `"cpython"`  |
| <a id="pycross.environment-libc"></a>libc |  Linux C library (`"glibc"` or `"musl"`). Defaults to `"glibc"` when `os = "linux"`; invalid on other operating systems.   | String | optional |  `""`  |
| <a id="pycross.environment-macos_version"></a>macos_version |  Maximum macOS version (`"X.Y"`) accepted when `os = "osx"` (wheels tagged up to `X.Y` match, keeping the highest-priority compatible wheel). Defaults to the value configured in `pycross.configure_toolchains()`.   | String | optional |  `""`  |
| <a id="pycross.environment-musl_version"></a>musl_version |  Maximum musl version (`"X.Y"`) accepted when `os = "linux"` and `libc = "musl"` (wheels tagged up to `X.Y` match, keeping the highest-priority compatible wheel). Defaults to the value configured in `pycross.configure_toolchains()`.   | String | optional |  `""`  |
| <a id="pycross.environment-os"></a>os |  Target `@platforms//os` constraint name (e.g. `"linux"`, `"osx"`, `"windows"`).   | String | required |  |
| <a id="pycross.environment-python_versions"></a>python_versions |  Non-empty list of Python versions (e.g. `["3.12"]` or `["3.12.8"]`) supported on this environment. Only the `X.Y` major and minor components affect PEP 425 wheel-tag selection.   | List of strings | required |  |


