"""Analysis tests for `pycross_py_binary`, `pycross_py_test`, and wheel manifests."""

load("@rules_python//python:defs.bzl", "py_binary", "py_library")
load("@rules_python//python:py_executable_info.bzl", "PyExecutableInfo")
load("@rules_python//python:py_info.bzl", "PyInfo")
load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:truth.bzl", "matching")
load("@rules_testing//lib:util.bzl", "util")
load("//pycross:defs.bzl", "PycrossExtractedWheelInfo", "pycross_py_binary", "pycross_py_test", "pycross_wheel_library")

# buildifier: disable=bzl-visibility
load("//pycross/private:proxy.bzl", "pycross_library_proxy")

_VENVS_SITE_PACKAGES = str(Label("@rules_python//python/config_settings:venvs_site_packages"))

# Aspect that walks `actual`, `deps`, and `data` to inspect the actual
# configured `PyInfo.imports` of stock `py_binary` helper targets reachable
# through direct `data` or transitive `py_library.data`.
_DataBinImportsInfo = provider(
    doc = "Collected PyInfo.imports for stock py_binary helpers in data attrs.",
    fields = ["by_name"],
)

def _inspect_data_bins_aspect_impl(target, ctx):
    found = {}
    for attr_name in ("actual", "deps", "data"):
        if hasattr(ctx.rule.attr, attr_name) and getattr(ctx.rule.attr, attr_name):
            raw = getattr(ctx.rule.attr, attr_name)
            items = raw if type(raw) == "list" else [raw]
            for item in items:
                if type(item) == "Target" and _DataBinImportsInfo in item:
                    found.update(item[_DataBinImportsInfo].by_name)
    if target.label.name.endswith("_stock_data_bin") or target.label.name.endswith("_transitive_data_bin"):
        found[target.label.name] = target[PyInfo].imports.to_list()
    return [_DataBinImportsInfo(by_name = found)]

_inspect_data_bins_aspect = aspect(
    implementation = _inspect_data_bins_aspect_impl,
    attr_aspects = ["actual", "deps", "data"],
)

def _actions_by_mnemonic(target, mnemonic):
    return [a for a in target.actions if a.mnemonic == mnemonic]

def _test_wheel_library_emits_manifest(name):
    util.helper_target(
        native.filegroup,
        name = name + "_whl",
        srcs = ["test-1.0-py3-none-any.whl"],
    )
    util.helper_target(
        pycross_wheel_library,
        name = name + "_subject",
        wheel = name + "_whl",
        package_name = "demo-pkg",
        package_version = "1.0.0",
        site_paths = ["demo_pkg"],
    )
    analysis_test(
        name = name,
        target = name + "_subject",
        impl = _test_wheel_library_emits_manifest_impl,
    )

def _test_wheel_library_emits_manifest_impl(env, target):
    info = target[PycrossExtractedWheelInfo]
    env.expect.that_bool(info.venv_manifest != None).equals(True)
    env.expect.that_str(info.venv_manifest.basename).contains(".venv_manifest.txt")
    action = env.expect.that_target(target).action_generating(info.site_packages.short_path)
    env.expect.that_collection(action.actual.outputs.to_list()).contains(info.venv_manifest)

def _test_pycross_py_binary_strips_under_venvs_site_packages_yes(name):
    util.helper_target(
        native.filegroup,
        name = name + "_whl",
        srcs = ["test-1.0-py3-none-any.whl"],
    )
    util.helper_target(
        pycross_wheel_library,
        name = name + "_wheel",
        wheel = name + "_whl",
        package_name = "demo-pkg",
        package_version = "1.0.0",
        site_paths = ["demo_pkg"],
    )
    util.helper_target(
        py_library,
        name = name + "_first_party",
        srcs = ["dummy_main.py"],
        imports = ["custom_import_dir"],
        deps = [name + "_wheel"],
    )
    util.helper_target(
        pycross_py_binary,
        name = name + "_subject",
        srcs = ["dummy_main.py"],
        main = "dummy_main.py",
        deps = [name + "_first_party"],
    )
    analysis_test(
        name = name,
        target = name + "_subject",
        impl = _test_pycross_py_binary_strips_under_venvs_site_packages_yes_impl,
        config_settings = {
            _VENVS_SITE_PACKAGES: "yes",
        },
    )

def _test_pycross_py_binary_strips_under_venvs_site_packages_yes_impl(env, target):
    py_info = target[PyInfo]

    # Wheel venv symlinks must be stripped so the inner py_binary never builds
    # analysis-time wheel symlinks, while first-party imports are preserved.
    env.expect.that_collection(py_info.venv_symlinks.to_list()).contains_exactly([])
    env.expect.that_collection(py_info.imports.to_list()).contains_predicate(
        matching.str_endswith("custom_import_dir"),
    )
    env.expect.that_collection(_actions_by_mnemonic(target, "PycrossMakeVenvPlan")).has_size(1)

def _test_pycross_py_binary_no_wheels(name):
    util.helper_target(
        pycross_py_binary,
        name = name + "_subject",
        srcs = ["dummy_main.py"],
        main = "dummy_main.py",
        interpreter_args = ["-O"],
    )
    analysis_test(
        name = name,
        target = name + "_subject",
        impl = _test_pycross_py_binary_no_wheels_impl,
    )

def _test_pycross_py_binary_no_wheels_impl(env, target):
    env.expect.that_collection(_actions_by_mnemonic(target, "PycrossMakeVenvPlan")).has_size(0)
    env.expect.that_collection(_actions_by_mnemonic(target, "PycrossMakeVenvTar")).has_size(0)
    og = target[OutputGroupInfo]
    env.expect.that_bool(hasattr(og, "python_venv_plan")).equals(False)
    env.expect.that_bool(hasattr(og, "python_venv_symlinks_tar")).equals(False)

    launch_actions = [
        a
        for a in target.actions
        if a.mnemonic == "FileWrite" and any([o.basename.endswith(".launch_info") for o in a.outputs.to_list()])
    ]
    env.expect.that_collection(launch_actions).has_size(1)
    env.expect.that_str(launch_actions[0].content).contains("stage2_bootstrap=")
    env.expect.that_str(launch_actions[0].content).contains("venv_plan=\n")
    env.expect.that_str(launch_actions[0].content).contains("interpreter_arg=-O\n")

def _test_pycross_py_binary_transitive_wheels_and_data_isolation(name):
    util.helper_target(
        native.filegroup,
        name = name + "_whl_a",
        srcs = ["a-1.0-py3-none-any.whl"],
    )
    util.helper_target(
        native.filegroup,
        name = name + "_whl_b",
        srcs = ["b-2.0-py3-none-any.whl"],
    )
    util.helper_target(
        pycross_wheel_library,
        name = name + "_wheel_a",
        wheel = name + "_whl_a",
        package_name = "pkg-a",
        package_version = "1.0.0",
    )
    util.helper_target(
        pycross_wheel_library,
        name = name + "_wheel_b",
        wheel = name + "_whl_b",
        package_name = "pkg-b",
        package_version = "2.0.0",
    )
    util.helper_target(
        pycross_library_proxy,
        name = name + "_proxy_b",
        actual = name + "_wheel_b",
    )

    # Stock py_binary in transitive py_library.data AND direct subject.data.
    util.helper_target(
        py_binary,
        name = name + "_transitive_data_bin",
        srcs = ["dummy_main.py"],
        main = "dummy_main.py",
        deps = [name + "_wheel_a"],
    )
    util.helper_target(
        py_binary,
        name = name + "_stock_data_bin",
        srcs = ["dummy_main.py"],
        main = "dummy_main.py",
        deps = [name + "_wheel_a"],
    )
    util.helper_target(
        py_library,
        name = name + "_mid_lib",
        srcs = ["dummy_main.py"],
        data = [name + "_transitive_data_bin"],
        deps = [
            name + "_wheel_a",
            name + "_proxy_b",
        ],
    )
    util.helper_target(
        pycross_py_binary,
        name = name + "_subject",
        srcs = ["dummy_main.py"],
        main = "dummy_main.py",
        deps = [name + "_mid_lib"],
        data = [name + "_stock_data_bin"],
        env = {"DATA_BIN": "$(rootpath :" + name + "_stock_data_bin)"},
    )
    analysis_test(
        name = name,
        target = name + "_subject",
        extra_target_under_test_aspects = [_inspect_data_bins_aspect],
        impl = _test_pycross_py_binary_transitive_wheels_and_data_isolation_impl,
    )

def _test_pycross_py_binary_transitive_wheels_and_data_isolation_impl(env, target):
    # PycrossMakeVenvPlan must receive ONLY the .venv_manifest.txt files,
    # never the wheel TreeArtifact directories.
    plan_actions = _actions_by_mnemonic(target, "PycrossMakeVenvPlan")
    env.expect.that_collection(plan_actions).has_size(1)
    plan_inputs = [f for f in plan_actions[0].inputs.to_list()]
    plan_input_names = [f.basename for f in plan_inputs]
    env.expect.that_collection(plan_input_names).contains_predicate(
        matching.str_endswith("_wheel_a.venv_manifest.txt"),
    )
    env.expect.that_collection(plan_input_names).contains_predicate(
        matching.str_endswith("_wheel_b.venv_manifest.txt"),
    )
    env.expect.that_collection([f.basename for f in plan_inputs if f.is_directory]).contains_exactly([])

    # Backing wheel TreeArtifacts MUST be in runfiles, and NO wheel site-packages
    # paths may leak into PyInfo.imports.
    env.expect.that_target(target).runfiles().contains_predicate(
        matching.str_endswith("_wheel_a"),
    )
    env.expect.that_target(target).runfiles().contains_predicate(
        matching.str_endswith("_wheel_b"),
    )
    env.expect.that_collection(target[PyInfo].imports.to_list()).not_contains_predicate(
        matching.str_endswith("/site-packages"),
    )

    # Verify BOTH direct `data` AND transitive `py_library.data` stock py_binary
    # targets (inspected through `subject`'s own configured dep graph!) retain
    # their normal wheel PyInfo.imports untouched.
    data_bins = target[_DataBinImportsInfo].by_name
    env.expect.that_collection(data_bins.keys()).has_size(2)
    for _bin_name, bin_imports in data_bins.items():
        env.expect.that_collection(bin_imports).contains_predicate(
            matching.str_endswith("_wheel_a/site-packages"),
        )

    # Lazy PycrossMakeVenvTar and OutputGroupInfo groups are present.
    tar_actions = _actions_by_mnemonic(target, "PycrossMakeVenvTar")
    env.expect.that_collection(tar_actions).has_size(1)
    og = target[OutputGroupInfo]
    env.expect.that_bool(hasattr(og, "python_venv_plan")).equals(True)
    env.expect.that_bool(hasattr(og, "python_venv_symlinks_tar")).equals(True)

    # RunEnvironmentInfo expanded $(rootpath ...).
    run_env = target[RunEnvironmentInfo].environment
    env.expect.that_str(run_env["DATA_BIN"]).contains("_stock_data_bin")

    # Launch info references the generated venv plan.
    launch_actions = [
        a
        for a in target.actions
        if a.mnemonic == "FileWrite" and any([o.basename.endswith(".launch_info") for o in a.outputs.to_list()])
    ]
    env.expect.that_collection(launch_actions).has_size(1)
    env.expect.that_str(launch_actions[0].content).contains(".venv_plan.txt\n")

def _test_pycross_py_test_providers(name):
    util.helper_target(
        native.filegroup,
        name = name + "_whl",
        srcs = ["test-1.0-py3-none-any.whl"],
    )
    util.helper_target(
        pycross_wheel_library,
        name = name + "_wheel",
        wheel = name + "_whl",
        package_name = "pkg-test",
        package_version = "1.0.0",
    )
    util.helper_target(
        pycross_py_test,
        name = name + "_subject",
        srcs = ["dummy_main.py"],
        main = "dummy_main.py",
        deps = select({"//conditions:default": [name + "_wheel"]}),
        env = select({"//conditions:default": {"SELECTED_VAR": "ok"}}),
        config_settings = {
            Label("@rules_python//python/config_settings:bootstrap_impl"): "system_python",
        },
        size = "small",
    )
    analysis_test(
        name = name,
        target = name + "_subject",
        impl = _test_pycross_py_test_providers_impl,
    )

def _test_pycross_py_test_providers_impl(env, target):
    env.expect.that_target(target).has_provider(PyInfo)
    env.expect.that_target(target).has_provider(PyExecutableInfo)
    env.expect.that_target(target).has_provider(RunEnvironmentInfo)
    env.expect.that_str(target[RunEnvironmentInfo].environment["SELECTED_VAR"]).equals("ok")
    env.expect.that_bool(hasattr(target[OutputGroupInfo], "python_venv_plan")).equals(True)
    env.expect.that_bool(hasattr(target[OutputGroupInfo], "python_venv_symlinks_tar")).equals(True)

def pycross_py_executable_test_suite(name):
    test_suite(
        name = name,
        tests = [
            _test_wheel_library_emits_manifest,
            _test_pycross_py_binary_strips_under_venvs_site_packages_yes,
            _test_pycross_py_binary_no_wheels,
            _test_pycross_py_binary_transitive_wheels_and_data_isolation,
            _test_pycross_py_test_providers,
        ],
    )
