<!-- Generated with Stardoc: http://skydoc.bazel.build -->

This module implements the language-specific toolchain rule.

<a id="pycross_current_py_runtime"></a>

## pycross_current_py_runtime

<pre>
load("@rules_pycross//pycross:toolchain.bzl", "pycross_current_py_runtime")

pycross_current_py_runtime(<a href="#pycross_current_py_runtime-name">name</a>)
</pre>

Forwards the active @bazel_tools//tools/python:toolchain_type py3_runtime as PyRuntimeInfo.

**ATTRIBUTES**


| Name  | Description | Type | Mandatory | Default |
| :------------- | :------------- | :------------- | :------------- | :------------- |
| <a id="pycross_current_py_runtime-name"></a>name |  A unique name for this target.   | <a href="https://bazel.build/concepts/labels#target-names">Name</a> | required |  |


<a id="pycross_hermetic_toolchain"></a>

## pycross_hermetic_toolchain

<pre>
load("@rules_pycross//pycross:toolchain.bzl", "pycross_hermetic_toolchain")

pycross_hermetic_toolchain(<a href="#pycross_hermetic_toolchain-name">name</a>, <a href="#pycross_hermetic_toolchain-exec_interpreter">exec_interpreter</a>, <a href="#pycross_hermetic_toolchain-target_interpreter">target_interpreter</a>)
</pre>



**ATTRIBUTES**


| Name  | Description | Type | Mandatory | Default |
| :------------- | :------------- | :------------- | :------------- | :------------- |
| <a id="pycross_hermetic_toolchain-name"></a>name |  A unique name for this target.   | <a href="https://bazel.build/concepts/labels#target-names">Name</a> | required |  |
| <a id="pycross_hermetic_toolchain-exec_interpreter"></a>exec_interpreter |  The execution Python interpreter (can be PyRuntimeInfo or a toolchain alias).   | <a href="https://bazel.build/concepts/labels">Label</a> | required |  |
| <a id="pycross_hermetic_toolchain-target_interpreter"></a>target_interpreter |  The target Python interpreter (PyRuntimeInfo).   | <a href="https://bazel.build/concepts/labels">Label</a> | required |  |


<a id="PycrossBuildExecRuntimeInfo"></a>

## PycrossBuildExecRuntimeInfo

<pre>
load("@rules_pycross//pycross:toolchain.bzl", "PycrossBuildExecRuntimeInfo")

PycrossBuildExecRuntimeInfo(<a href="#PycrossBuildExecRuntimeInfo-bytecode_cache_tag">bytecode_cache_tag</a>, <a href="#PycrossBuildExecRuntimeInfo-exec_python_files">exec_python_files</a>, <a href="#PycrossBuildExecRuntimeInfo-exec_python_compile_files">exec_python_compile_files</a>,
                            <a href="#PycrossBuildExecRuntimeInfo-exec_python_files_to_run">exec_python_files_to_run</a>, <a href="#PycrossBuildExecRuntimeInfo-exec_python_executable">exec_python_executable</a>,
                            <a href="#PycrossBuildExecRuntimeInfo-exec_python_executable_file">exec_python_executable_file</a>, <a href="#PycrossBuildExecRuntimeInfo-target_python_files">target_python_files</a>,
                            <a href="#PycrossBuildExecRuntimeInfo-target_python_files_to_run">target_python_files_to_run</a>, <a href="#PycrossBuildExecRuntimeInfo-target_python_executable">target_python_executable</a>)
</pre>

Extended information about a (exec, target) Python interpreter pair.

**FIELDS**

| Name  | Description |
| :------------- | :------------- |
| <a id="PycrossBuildExecRuntimeInfo-bytecode_cache_tag"></a>bytecode_cache_tag |  Optional PEP 3147 bytecode cache tag for the target interpreter (e.g. 'cpython-314'), or None.    |
| <a id="PycrossBuildExecRuntimeInfo-exec_python_files"></a>exec_python_files |  A depset containing all files for the exec interpreter.    |
| <a id="PycrossBuildExecRuntimeInfo-exec_python_compile_files"></a>exec_python_compile_files |  A depset containing the subset of exec interpreter files needed for .pyc bytecode compilation.    |
| <a id="PycrossBuildExecRuntimeInfo-exec_python_files_to_run"></a>exec_python_files_to_run |  Optional FilesToRunProvider for the exec interpreter.    |
| <a id="PycrossBuildExecRuntimeInfo-exec_python_executable"></a>exec_python_executable |  The path to the exec Python interpreter, either absolute or relative to execroot.    |
| <a id="PycrossBuildExecRuntimeInfo-exec_python_executable_file"></a>exec_python_executable_file |  Optional File for the exec Python interpreter, or None for a system interpreter_path.    |
| <a id="PycrossBuildExecRuntimeInfo-target_python_files"></a>target_python_files |  A depset containing all files for the target interpreter.    |
| <a id="PycrossBuildExecRuntimeInfo-target_python_files_to_run"></a>target_python_files_to_run |  Optional FilesToRunProvider for the target interpreter.    |
| <a id="PycrossBuildExecRuntimeInfo-target_python_executable"></a>target_python_executable |  The path to the target Python interpreter, either absolute or relative to execroot.    |


<a id="is_compile_interpreter_path_for_testing"></a>

## is_compile_interpreter_path_for_testing

<pre>
load("@rules_pycross//pycross:toolchain.bzl", "is_compile_interpreter_path_for_testing")

is_compile_interpreter_path_for_testing(<a href="#is_compile_interpreter_path_for_testing-path">path</a>)
</pre>

Return True if an interpreter file path should be staged for .pyc compilation.

**PARAMETERS**


| Name  | Description | Default Value |
| :------------- | :------------- | :------------- |
| <a id="is_compile_interpreter_path_for_testing-path"></a>path |  <p align="center"> - </p>   |  none |


