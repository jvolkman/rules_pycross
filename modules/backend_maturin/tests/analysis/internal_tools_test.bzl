"""Analysis tests for internal py_binary tool defaults."""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")

def _assert_no_implicit_init_py(env, target):
    implicit_inits = [
        f
        for f in target[DefaultInfo].default_runfiles.empty_filenames.to_list()
        if f.endswith("__init__.py")
    ]
    env.expect.that_collection(implicit_inits).contains_exactly([])

def _test_generate_cargo_lock_no_implicit_init_py(name):
    analysis_test(
        name = name,
        target = "//private/tools:generate_cargo_lock",
        impl = _assert_no_implicit_init_py,
    )

def _test_maturin_builder_no_implicit_init_py(name):
    analysis_test(
        name = name,
        target = "//private/tools:maturin_builder",
        impl = _assert_no_implicit_init_py,
    )

def _test_setuptools_rust_builder_no_implicit_init_py(name):
    analysis_test(
        name = name,
        target = "//private/tools:setuptools_rust_builder",
        impl = _assert_no_implicit_init_py,
    )

def internal_tools_test_suite(name):
    test_suite(
        name = name,
        tests = [
            _test_generate_cargo_lock_no_implicit_init_py,
            _test_maturin_builder_no_implicit_init_py,
            _test_setuptools_rust_builder_no_implicit_init_py,
        ],
    )
