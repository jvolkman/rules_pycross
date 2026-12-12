"""Unit tests for rules_py wheel layout derivation."""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:util.bzl", "util")
load("//private:wheel_layout.bzl", "derive_wheel_layout", "derive_wheel_metadata", "filter_wheel_layout")

def _subject(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    return name + "_subject"

# buildifier: disable=unused-variable
def _test_regular_and_namespace_layout_impl(env, target):
    layout = derive_wheel_layout(
        site_files = [
            "pkg/__init__.py",
            "pkg/mod.py",
            "ns/sub/leaf/__init__.py",
            "ns/sub/leaf/_native.cpython-313-x86_64-linux-gnu.so",
            "top_mod.py",
            "Demo_App-1.0.0.dist-info/METADATA",
        ],
        data_files = [
            "share/demo/data.txt",
            "../invalid/escape.txt",
        ],
        console_scripts = ["demo=pkg.mod:main"],
    )
    env.expect.that_collection(layout["top_levels"]).contains_exactly([
        "Demo_App-1.0.0.dist-info",
        "ns",
        "pkg",
        "top_mod.py",
    ])
    env.expect.that_collection(layout["top_level_dirs"]).contains_exactly(["ns", "pkg"])
    env.expect.that_collection(layout["namespace_top_levels"]).contains_exactly(["ns"])
    env.expect.that_collection(layout["namespace_entries"]).contains_exactly(["ns/sub/leaf"])
    env.expect.that_collection(layout["namespace_dirs"]).contains_exactly(["ns/sub"])
    env.expect.that_collection(layout["regular_roots"]).contains_exactly(["ns/sub/leaf"])
    env.expect.that_collection(layout["native_roots"]).contains_exactly(["ns", "ns/sub", "ns/sub/leaf"])
    env.expect.that_collection(layout["data_files"]).contains_exactly(["share/demo/data.txt"])
    env.expect.that_collection(layout["console_scripts"]).contains_exactly(["demo=pkg.mod:main"])

def _test_regular_and_namespace_layout(name):
    analysis_test(
        name = name,
        target = _subject(name),
        impl = _test_regular_and_namespace_layout_impl,
    )

# buildifier: disable=unused-variable
def _test_derive_metadata_exclude_globs_reclassifies_namespace_impl(env, target):
    # Excluding pkg/__init__.py at repo time reclassifies pkg from regular to namespace.
    layout = derive_wheel_metadata(
        {
            "raw_site_files": [
                "pkg/__init__.py",
                "pkg/sub/__init__.py",
                "pkg/sub/mod.py",
                "demo-1.0.0.dist-info/METADATA",
            ],
            "raw_data_files": [
                "share/keep.txt",
                "share/drop.txt",
            ],
            "console_scripts": ["cli=pkg.sub.mod:main"],
        },
        install_exclude_globs = [
            "pkg/__init__.py",
            "demo-1.0.0.data/data/share/drop.txt",
        ],
        package_name = "demo",
        package_version = "1.0.0",
    )
    env.expect.that_collection(layout["namespace_top_levels"]).contains_exactly(["pkg"])
    env.expect.that_collection(layout["regular_roots"]).contains_exactly(["pkg/sub"])
    env.expect.that_collection(layout["data_files"]).contains_exactly(["share/keep.txt"])
    env.expect.that_collection(layout["console_scripts"]).contains_exactly(["cli=pkg.sub.mod:main"])

def _test_derive_metadata_exclude_globs_reclassifies_namespace(name):
    analysis_test(
        name = name,
        target = _subject(name),
        impl = _test_derive_metadata_exclude_globs_reclassifies_namespace_impl,
    )

# buildifier: disable=unused-variable
def _test_sdist_metadata_console_scripts_only_impl(env, target):
    layout = derive_wheel_metadata({"console_scripts": ["sdist-cli=pkg:run"]})
    env.expect.that_dict(layout).contains_exactly({"console_scripts": ["sdist-cli=pkg:run"]})
    env.expect.that_dict(derive_wheel_metadata({})).contains_exactly({})

def _test_sdist_metadata_console_scripts_only(name):
    analysis_test(
        name = name,
        target = _subject(name),
        impl = _test_sdist_metadata_console_scripts_only_impl,
    )

# buildifier: disable=unused-variable
def _test_filter_wheel_layout_normalizes_dist_info_impl(env, target):
    filtered = filter_wheel_layout(
        {
            "top_levels": ["Demo_App-1.0.0.dist-info", "drop_mod.py", "pkg"],
            "top_level_dirs": ["pkg"],
            "data_files": ["share/keep.txt", "share/drop.txt"],
        },
        dist_info_dir = "demo_app-1.0.0.dist-info",
        package_name = "Demo-App",
        package_version = "1.0.0",
        exclude_globs = ["drop_mod.py", "demo_app-1.0.0.data/data/share/drop.txt"],
    )
    env.expect.that_collection(filtered["top_levels"]).contains_exactly([
        "demo_app-1.0.0.dist-info",
        "pkg",
    ])
    env.expect.that_collection(filtered["data_files"]).contains_exactly(["share/keep.txt"])

def _test_filter_wheel_layout_normalizes_dist_info(name):
    analysis_test(
        name = name,
        target = _subject(name),
        impl = _test_filter_wheel_layout_normalizes_dist_info_impl,
    )

def wheel_layout_test_suite(name):
    test_suite(
        name = name,
        tests = [
            _test_regular_and_namespace_layout,
            _test_derive_metadata_exclude_globs_reclassifies_namespace,
            _test_sdist_metadata_console_scripts_only,
            _test_filter_wheel_layout_normalizes_dist_info,
        ],
    )
