<!-- Generated with Stardoc: http://skydoc.bazel.build -->

The pycross extension.

<a id="pycross"></a>

## pycross

<pre>
pycross = use_extension("@rules_pycross//pycross/extensions:pycross.bzl", "pycross")
pycross.configure_interpreter(<a href="#pycross.configure_interpreter-python_defs_file">python_defs_file</a>, <a href="#pycross.configure_interpreter-python_interpreter_target">python_interpreter_target</a>)
pycross.configure_toolchains(<a href="#pycross.configure_toolchains-glibc_version">glibc_version</a>, <a href="#pycross.configure_toolchains-macos_version">macos_version</a>, <a href="#pycross.configure_toolchains-musl_version">musl_version</a>, <a href="#pycross.configure_toolchains-platforms">platforms</a>, <a href="#pycross.configure_toolchains-python_versions">python_versions</a>,
                             <a href="#pycross.configure_toolchains-register_toolchains">register_toolchains</a>)
pycross.register_provider_adapter(<a href="#pycross.register_provider_adapter-name">name</a>, <a href="#pycross.register_provider_adapter-adapter_bzl">adapter_bzl</a>, <a href="#pycross.register_provider_adapter-wheel_metadata_hook_bzl">wheel_metadata_hook_bzl</a>)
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

<a id="pycross.register_provider_adapter"></a>

### register_provider_adapter

Register a provider adapter (e.g. for an alternate Python ruleset) to emit/merge extra providers on wheel libraries and proxies.

**Attributes**

| Name  | Description | Type | Mandatory | Default |
| :------------- | :------------- | :------------- | :------------- | :------------- |
| <a id="pycross.register_provider_adapter-name"></a>name |  Unique adapter name (e.g. 'rules_py').   | <a href="https://bazel.build/concepts/labels#target-names">Name</a> | required |  |
| <a id="pycross.register_provider_adapter-adapter_bzl"></a>adapter_bzl |  Label of a .bzl file exporting `ADAPTER`.   | <a href="https://bazel.build/concepts/labels">Label</a> | required |  |
| <a id="pycross.register_provider_adapter-wheel_metadata_hook_bzl"></a>wheel_metadata_hook_bzl |  Optional label of a lightweight .bzl file exporting `derive_wheel_metadata` for repo-time wheel/sdist metadata derivation.   | <a href="https://bazel.build/concepts/labels">Label</a> | optional |  `None`  |


