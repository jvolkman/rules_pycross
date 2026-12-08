"""Analysis tests for internal py_binary tool defaults."""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")

def _assert_no_implicit_init_py(env, target):
    implicit_inits = [
        f
        for f in target[DefaultInfo].default_runfiles.empty_filenames.to_list()
        if f.endswith("__init__.py")
    ]
    env.expect.that_collection(implicit_inits).contains_exactly([])

def _test_wheel_installer_no_implicit_init_py(name):
    analysis_test(
        name = name,
        target = "//pycross/private/tools:wheel_installer",
        impl = _assert_no_implicit_init_py,
    )

def _test_pep517_builder_no_implicit_init_py(name):
    analysis_test(
        name = name,
        target = "//pycross/private/build/tools:pep517_builder",
        impl = _assert_no_implicit_init_py,
    )

def _test_venv_plan_maker_no_implicit_init_py(name):
    analysis_test(
        name = name,
        target = "//pycross/private/tools:venv_plan_maker",
        impl = _assert_no_implicit_init_py,
    )

def internal_tools_test_suite(name):
    test_suite(
        name = name,
        tests = [
            _test_wheel_installer_no_implicit_init_py,
            _test_pep517_builder_no_implicit_init_py,
            _test_venv_plan_maker_no_implicit_init_py,
        ],
    )
