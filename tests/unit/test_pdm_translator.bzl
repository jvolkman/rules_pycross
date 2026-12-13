"""Tests for the Starlark PDM translator."""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:truth.bzl", "matching")
load("@rules_testing//lib:util.bzl", "util")

# buildifier: disable=bzl-visibility
load("//pycross/private:lock_resolver.bzl", "resolve", "resolve_workspace")

# buildifier: disable=bzl-visibility
load("//pycross/private:pdm_lock_model.bzl", "discover_pdm_all_members", "translate_pdm")

# buildifier: disable=bzl-visibility
load("//pycross/private:pin_resolver.bzl", "resolve_pin_rules")

# buildifier: disable=bzl-visibility
load("//pycross/private:translator_project.bzl", "read_project_dicts_for_testing")

# buildifier: disable=bzl-visibility
load("//pycross/private/thin_repo:selects.bzl", "compile_pin_plan")

def _lock_model(
        projects = ["*"],
        dependency_groups = ["default"]):
    return struct(
        projects = projects,
        dependency_groups = dependency_groups,
    )

def _minimal_project(deps = None):
    return {
        "project": {
            "name": "my-app",
            "version": "0.1.0",
            "dependencies": deps or ["requests==2.31.0"],
        },
    }

def _minimal_lock(packages, lock_version = "4.3"):
    return {
        "metadata": {"lock_version": lock_version},
        "package": packages,
    }

def _whl(name, sha256 = "1234"):
    return {"file": name, "hash": "sha256:" + sha256}

# --- test_minimal_lock ---

# buildifier: disable=unused-variable
def _test_pdm_minimal_lock_impl(env, target):
    project = _minimal_project()
    lock = _minimal_lock([{
        "name": "requests",
        "version": "2.31.0",
        "files": [_whl("requests-2.31.0-py3-none-any.whl", "12345")],
    }])
    result = translate_pdm(project, lock, _lock_model())

    env.expect.that_collection(result["packages"].keys()).contains_exactly(["requests@2.31.0"])
    pkg = result["packages"]["requests@2.31.0"]
    env.expect.that_str(pkg["name"]).equals("requests")
    env.expect.that_str(pkg["version"]).equals("2.31.0")

    files = pkg["files"]
    env.expect.that_collection(files).has_size(1)
    env.expect.that_str(files[0]["package_name"]).equals("requests")
    env.expect.that_str(files[0]["package_version"]).equals("2.31.0")

def _test_pdm_minimal_lock(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_pdm_minimal_lock_impl)

# --- test_package_with_groups ---

# buildifier: disable=unused-variable
def _test_pdm_package_with_groups_default_only_impl(env, target):
    project = {
        "project": {
            "name": "my-app",
            "version": "0.1.0",
            "dependencies": ["requests==2.31.0"],
        },
        "dependency-groups": {
            "dev": ["pytest==7.0.0"],
        },
    }
    lock = _minimal_lock([
        {
            "name": "requests",
            "version": "2.31.0",
            "files": [_whl("requests-2.31.0-py3-none-any.whl", "123")],
        },
        {
            "name": "pytest",
            "version": "7.0.0",
            "files": [_whl("pytest-7.0.0-py3-none-any.whl", "abc")],
        },
    ])

    # Default group only: pytest should not be pinned
    result = translate_pdm(project, lock, _lock_model())
    env.expect.that_collection(result["pins"].keys()).contains_exactly(["requests"])

def _test_pdm_package_with_groups_default_only(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_pdm_package_with_groups_default_only_impl)

# buildifier: disable=unused-variable
def _test_pdm_package_with_groups_dev_included_impl(env, target):
    project = {
        "project": {
            "name": "my-app",
            "version": "0.1.0",
            "dependencies": ["requests==2.31.0"],
        },
        "dependency-groups": {
            "dev": ["pytest==7.0.0"],
        },
    }
    lock = _minimal_lock([
        {
            "name": "requests",
            "version": "2.31.0",
            "files": [_whl("requests-2.31.0-py3-none-any.whl", "123")],
        },
        {
            "name": "pytest",
            "version": "7.0.0",
            "files": [_whl("pytest-7.0.0-py3-none-any.whl", "abc")],
        },
    ])

    # Dev group included: both should be pinned
    result = translate_pdm(project, lock, _lock_model(dependency_groups = ["default", "group:dev"]))
    env.expect.that_collection(result["pins"].keys()).contains_at_least(["requests", "pytest"])

def _test_pdm_package_with_groups_dev_included(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_pdm_package_with_groups_dev_included_impl)

# --- test_conditional_dependency ---

# buildifier: disable=unused-variable
def _test_pdm_conditional_dependency_impl(env, target):
    project = _minimal_project(deps = ["a==1.0"])
    lock = _minimal_lock([
        {
            "name": "a",
            "version": "1.0",
            "files": [_whl("a-1.0-py3-none-any.whl", "a")],
            "dependencies": ["b==2.0; python_version >= '3.10'"],
        },
        {
            "name": "b",
            "version": "2.0",
            "files": [_whl("b-2.0-py3-none-any.whl", "b")],
        },
    ])
    result = translate_pdm(project, lock, _lock_model())
    pkg_a = result["packages"]["a@1.0"]
    dep_b = pkg_a["dependencies"][0]
    env.expect.that_str(dep_b["name"]).equals("b")
    env.expect.that_str(dep_b["marker"]).contains("python_version")

def _test_pdm_conditional_dependency(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_pdm_conditional_dependency_impl)

# --- test_cross_platform_files ---

# buildifier: disable=unused-variable
def _test_pdm_cross_platform_files_impl(env, target):
    project = _minimal_project(deps = ["a==1.0"])
    lock = _minimal_lock([{
        "name": "a",
        "version": "1.0",
        "files": [
            _whl("a-1.0-cp39-cp39-macosx_10_9_x86_64.whl", "mac"),
            _whl("a-1.0-cp39-cp39-manylinux1_x86_64.whl", "lin"),
        ],
    }])
    result = translate_pdm(project, lock, _lock_model())
    pkg_a = result["packages"]["a@1.0"]
    env.expect.that_int(len(pkg_a["files"])).equals(2)
    file_names = [f["name"] for f in pkg_a["files"]]
    env.expect.that_collection(file_names).contains("a-1.0-cp39-cp39-macosx_10_9_x86_64.whl")

def _test_pdm_cross_platform_files(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_pdm_cross_platform_files_impl)

# --- test_local_editable_package ---

# buildifier: disable=unused-variable
def _test_pdm_local_editable_package_impl(env, target):
    project = _minimal_project(deps = ["localpkg"])
    lock = _minimal_lock([{
        "name": "localpkg",
        "version": "1.0",
        "path": ".",
    }])
    result = translate_pdm(project, lock, _lock_model())

    # Local/editable packages should be elided
    env.expect.that_collection(result["packages"].keys()).has_size(0)

def _test_pdm_local_editable_package(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_pdm_local_editable_package_impl)

# --- test_file_hashes ---

# buildifier: disable=unused-variable
def _test_pdm_file_hashes_impl(env, target):
    project = _minimal_project(deps = ["a==1.0"])
    lock = _minimal_lock([{
        "name": "a",
        "version": "1.0",
        "files": [_whl("a-1.0-py3-none-any.whl", "myhash123")],
    }])
    result = translate_pdm(project, lock, _lock_model())
    pkg_a = result["packages"]["a@1.0"]
    env.expect.that_str(pkg_a["files"][0]["sha256"]).equals("myhash123")

def _test_pdm_file_hashes(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_pdm_file_hashes_impl)

# --- test_extras_in_markers ---

# buildifier: disable=unused-variable
def _test_pdm_extras_in_markers_impl(env, target):
    project = _minimal_project(deps = ["a==1.0"])
    lock = _minimal_lock([
        {
            "name": "a",
            "version": "1.0",
            "files": [_whl("a-1.0-py3-none-any.whl", "a")],
            "dependencies": ["b==2.0; extra == 'testing'"],
        },
        {
            "name": "b",
            "version": "2.0",
            "files": [_whl("b-2.0-py3-none-any.whl", "b")],
        },
    ])
    result = translate_pdm(project, lock, _lock_model())
    pkg_a = result["packages"]["a@1.0"]
    dep_b = pkg_a["dependencies"][0]
    env.expect.that_str(dep_b["marker"]).contains("extra")

def _test_pdm_extras_in_markers(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_pdm_extras_in_markers_impl)

# --- test_extra_dependency ---

# buildifier: disable=unused-variable
def _test_pdm_extra_dependency_impl(env, target):
    project = _minimal_project(deps = ["a==1.0"])
    lock = _minimal_lock([
        {
            "name": "a",
            "version": "1.0",
            "files": [_whl("a-1.0-py3-none-any.whl", "a")],
            "dependencies": ["b[test]==2.0"],
        },
        {
            "name": "b",
            "version": "2.0",
            "extras": ["test"],
            "files": [_whl("b-2.0-py3-none-any.whl", "b")],
        },
    ])
    result = translate_pdm(project, lock, _lock_model())
    pkg_a = result["packages"]["a@1.0"]
    dep_b = pkg_a["dependencies"][0]
    env.expect.that_str(dep_b["name"]).equals("b[test]")

def _test_pdm_extra_dependency(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_pdm_extra_dependency_impl)

# --- test_pdm_resolution_forks ---

# buildifier: disable=unused-variable
def _test_pdm_resolution_forks_impl(env, target):
    """Test PDM multi-target lock files with different versions per environment."""
    project = {
        "project": {
            "name": "my-app",
            "version": "0.1.0",
            "requires-python": ">=3.9",
            "dependencies": [
                "greenlet>=2.0,<3.3; python_version < '3.10'",
                "greenlet>=3.5; python_version >= '3.10'",
            ],
        },
    }
    lock = {
        "metadata": {"lock_version": "4.5"},
        "package": [
            {
                "name": "greenlet",
                "version": "3.2.5",
                "requires_python": ">=3.9",
                "groups": ["default"],
                "marker": "python_version < \"3.10\" and python_version >= \"3.9\"",
                "files": [_whl("greenlet-3.2.5-cp39-cp39-manylinux2014_x86_64.whl", "aaaa")],
            },
            {
                "name": "greenlet",
                "version": "3.5.3",
                "requires_python": ">=3.10",
                "groups": ["default"],
                "marker": "python_version >= \"3.10\"",
                "files": [_whl("greenlet-3.5.3-cp310-cp310-manylinux_2_24_x86_64.whl", "bbbb")],
            },
        ],
    }
    result = translate_pdm(project, lock, _lock_model())

    # Both versions should be present as separate packages
    env.expect.that_collection(result["packages"].keys()).contains_exactly(["greenlet@3.2.5", "greenlet@3.5.3"])

    # Pinned specs should carry conditional marker rules that resolve per Python version
    m_325 = 'python_version < "3.10" and python_version >= "3.9"'
    m_353 = 'python_version >= "3.10"'
    env.expect.that_dict(result["fork_markers"]).contains_exactly({
        "greenlet@3.2.5": m_325,
        "greenlet@3.5.3": m_353,
    })
    resolvers = {}
    plan = compile_pin_plan(result["pins"]["greenlet"], {}, resolvers)
    spec = resolvers[plan.resolver]
    env.expect.that_str(plan.slots[int(resolve_pin_rules(spec.rules, [], "", {"python_version": "3.9"}).value)]).equals("greenlet@3.2.5")
    env.expect.that_str(plan.slots[int(resolve_pin_rules(spec.rules, [], "", {"python_version": "3.10"}).value)]).equals("greenlet@3.5.3")

def _test_pdm_resolution_forks(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_pdm_resolution_forks_impl)

# --- test_pdm_root_dependency_markers ---

# buildifier: disable=unused-variable
def _test_pdm_root_dependency_markers_impl(env, target):
    project = _minimal_project(deps = [
        "foo==1.0 ; sys_platform == \"linux\"",
        "bar==2.0",
    ])
    lock = _minimal_lock([
        {
            "name": "foo",
            "version": "1.0",
            "files": [_whl("foo-1.0-py3-none-any.whl")],
        },
        {
            "name": "bar",
            "version": "2.0",
            "files": [_whl("bar-2.0-py3-none-any.whl")],
        },
    ])
    result = translate_pdm(project, lock, _lock_model())

    env.expect.that_collection(result["pins"]["foo"]).contains_exactly([
        {"marker": 'sys_platform == "linux"', "target": "foo@1.0"},
    ])
    env.expect.that_str(result["pins"]["bar"]).equals("bar@2.0")

def _test_pdm_root_dependency_markers(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_pdm_root_dependency_markers_impl)

# --- test_pdm_git_dependency ---

# buildifier: disable=unused-variable
def _test_pdm_git_dependency_impl(env, target):
    project = _minimal_project(deps = ["sampleproject @ git+https://github.com/pypa/sampleproject.git@main"])
    lock = _minimal_lock([{
        "name": "sampleproject",
        "version": "4.0.0",
        "git": "https://github.com/pypa/sampleproject.git",
        "ref": "main",
        "revision": "621e4974ca25ce531773def586ba3ed8e736b3fc",
        "subdirectory": "src/pkg",
    }])
    result = translate_pdm(project, lock, _lock_model())
    pkg = result["packages"]["sampleproject@4.0.0"]
    env.expect.that_str(pkg["source_dir"]).equals("src/pkg")
    env.expect.that_str(pkg["files"][0]["name"]).equals("sampleproject-4.0.0.tar.gz")
    env.expect.that_collection(pkg["files"][0]["urls"]).contains_exactly([
        "git+https://github.com/pypa/sampleproject.git#621e4974ca25ce531773def586ba3ed8e736b3fc",
    ])

def _test_pdm_git_dependency(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_pdm_git_dependency_impl)

# --- test_pdm_transitive_include_group_and_root_extra_pin ---

# buildifier: disable=unused-variable
def _test_pdm_transitive_include_group_and_root_extra_pin_impl(env, target):
    project = {
        "project": {
            "name": "my-app",
            "dependencies": [
                "requests[socks]==2.32.3",
                "flex",
                'flex>=2.0 ; python_version >= "3.10"',
            ],
        },
        # Diamond include-group DAG: all -> [dev, extra-g, tail], dev -> [extra-g, leaf], extra-g -> [leaf].
        "dependency-groups": {
            "leaf": [],
            "extra-g": [{"include-group": "leaf"}],
            "dev": [{"include-group": "extra-g"}, {"include-group": "leaf"}],
            "tail": ["ruff==0.5.0"],
            "all": [{"include-group": "dev"}, {"include-group": "extra-g"}, {"include-group": "tail"}],
        },
    }
    lock = _minimal_lock([
        {
            "name": "requests",
            "version": "2.32.3",
            "extras": ["socks"],
            "dependencies": ['pysocks==1.7.1 ; extra == "socks"'],
            "files": [_whl("requests-2.32.3-py3-none-any.whl", "r")],
        },
        {
            "name": "pysocks",
            "version": "1.7.1",
            "files": [_whl("PySocks-1.7.1-py3-none-any.whl", "p")],
        },
        {
            "name": "flex",
            "version": "1.5.0",
            "files": [_whl("flex-1.5.0-py3-none-any.whl", "f")],
        },
        {
            "name": "ruff",
            "version": "0.5.0",
            "files": [_whl("ruff-0.5.0-py3-none-any.whl", "u")],
        },
    ])
    model = struct(
        projects = ["*"],
        dependency_groups = ["default", "group:all"],
        testonly_groups = ["group:all"],
        non_testonly_groups = [],
        wildcard_testonly = False,
    )
    result = translate_pdm(project, lock, model)
    env.expect.that_collection(result["pins"].keys()).contains_exactly(["flex", "requests", "requests[socks]", "ruff"])
    env.expect.that_str(result["pins"]["flex"]).equals("flex@1.5.0")
    env.expect.that_str(result["pins"]["requests[socks]"]).equals("requests[socks]@2.32.3")
    env.expect.that_collection(result["testonly_pins"]).contains_exactly(["ruff"])

def _test_pdm_transitive_include_group_and_root_extra_pin(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_pdm_transitive_include_group_and_root_extra_pin_impl)

# --- test_pdm_multi_project_workspace ---

# buildifier: disable=unused-variable
def _test_pdm_multi_project_workspace_impl(env, target):
    root_label = Label("//:pyproject.toml")
    proj_a_label = Label("//:project_a/pyproject.toml")
    proj_b_label = Label("//:project_b/pyproject.toml")
    files = {
        str(root_label): '[project]\nname = "workspace-root"\nrequires-python = ">=3.10"\n',
        str(proj_a_label): '[project]\nname = "project-a"\ndependencies = ["six>=1.17.0", "regex>=2024.11.6"]\n',
        str(proj_b_label): '[project]\nname = "project-b"\ndependencies = ["attrs>=24.2.0", "regex>=2024.10.0"]\n',
    }
    rctx = struct(
        path = lambda label: struct(exists = str(label) in files, label = str(label)),
        read = lambda path: files[path.label],
    )
    all_dicts = read_project_dicts_for_testing(
        rctx,
        [proj_a_label, root_label, proj_b_label],
        Label("//:pdm.lock"),
        _lock_model(projects = ["*"]),
    )
    env.expect.that_collection([d["project"]["name"] for d in all_dicts]).contains_exactly([
        "workspace-root",
        "project-a",
        "project-b",
    ]).in_order()

    subset_dicts = read_project_dicts_for_testing(
        rctx,
        [root_label, proj_a_label, proj_b_label],
        Label("//:pdm.lock"),
        _lock_model(projects = ["project-a", "project-b"]),
    )
    env.expect.that_collection([d["project"]["name"] for d in subset_dicts]).contains_exactly([
        "project-a",
        "project-b",
    ]).in_order()

    lock = _minimal_lock([
        {"name": "six", "version": "1.17.0", "files": [_whl("six-1.17.0-py2.py3-none-any.whl", "1")]},
        {"name": "attrs", "version": "24.2.0", "files": [_whl("attrs-24.2.0-py3-none-any.whl", "2")]},
        {"name": "regex", "version": "2024.11.6", "files": [_whl("regex-2024.11.6-py3-none-any.whl", "3")]},
    ])
    result = translate_pdm(all_dicts, lock, _lock_model(projects = ["*"]))
    env.expect.that_collection(result["pins"].keys()).contains_exactly(["attrs", "regex", "six"])

def _test_pdm_multi_project_workspace(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_pdm_multi_project_workspace_impl)

# --- test_pdm_forked_transitive_dep ---

# buildifier: disable=unused-variable
def _test_pdm_forked_transitive_dep_impl(env, target):
    project = _minimal_project(deps = ["app==1.0.0"])
    lock = _minimal_lock([
        {
            "name": "app",
            "version": "1.0.0",
            "dependencies": ["lib>=1.0"],
            "files": [_whl("app-1.0.0-py3-none-any.whl", "a")],
        },
        {
            "name": "lib",
            "version": "1.5.0",
            "marker": 'python_version < "3.10"',
            "files": [_whl("lib-1.5.0-py3-none-any.whl", "1")],
        },
        {
            "name": "lib",
            "version": "2.0.0",
            "marker": 'python_version >= "3.10"',
            "files": [_whl("lib-2.0.0-py3-none-any.whl", "2")],
        },
    ])
    result = translate_pdm(project, lock, _lock_model())
    edges = {d["name"] + "@" + d["version"]: d["marker"] for d in result["packages"]["app@1.0.0"]["dependencies"]}
    env.expect.that_dict(edges).contains_exactly({
        "lib@1.5.0": 'python_version < "3.10"',
        "lib@2.0.0": 'python_version >= "3.10"',
    })

def _test_pdm_forked_transitive_dep(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_pdm_forked_transitive_dep_impl)

# --- test_pdm_extra_package_entry_markers ---

# buildifier: disable=unused-variable
def _test_pdm_extra_package_entry_markers_impl(env, target):
    project = _minimal_project(deps = ["foo[bar,qux]==1.0", "foo[solo]==1.0"])
    lock = _minimal_lock([
        {
            "name": "foo",
            "version": "1.0",
            "dependencies": ["base-dep==1.0"],
            "files": [_whl("foo-1.0-py3-none-any.whl", "f")],
        },
        {
            "name": "foo",
            "version": "1.0",
            "extras": ["solo"],
            "dependencies": [
                "foo==1.0",
                "solo-dep==1.0",
                'solo-win==1.0 ; sys_platform == "win32"',
            ],
            "files": [_whl("foo-1.0-py3-none-any.whl", "f")],
        },
        {
            "name": "foo",
            "version": "1.0",
            "extras": ["bar", "qux"],
            "dependencies": [
                "foo==1.0",
                "combo-dep==1.0",
                'combo-py310==1.0 ; python_version >= "3.10"',
                'explicit-bar==1.0 ; extra == "bar"',
            ],
            "files": [_whl("foo-1.0-py3-none-any.whl", "f")],
        },
        {"name": "base-dep", "version": "1.0", "files": [_whl("base_dep-1.0-py3-none-any.whl", "1")]},
        {"name": "solo-dep", "version": "1.0", "files": [_whl("solo_dep-1.0-py3-none-any.whl", "2")]},
        {"name": "solo-win", "version": "1.0", "files": [_whl("solo_win-1.0-py3-none-any.whl", "3")]},
        {"name": "combo-dep", "version": "1.0", "files": [_whl("combo_dep-1.0-py3-none-any.whl", "4")]},
        {"name": "combo-py310", "version": "1.0", "files": [_whl("combo_py310-1.0-py3-none-any.whl", "5")]},
        {"name": "explicit-bar", "version": "1.0", "files": [_whl("explicit_bar-1.0-py3-none-any.whl", "6")]},
    ])
    result = translate_pdm(project, lock, _lock_model())
    base_edges = {d["name"]: d["marker"] for d in result["packages"]["foo@1.0"]["dependencies"]}
    env.expect.that_dict(base_edges).contains_exactly({
        "base-dep": "",
    })
    solo_edges = {d["name"]: d["marker"] for d in result["packages"]["foo[solo]@1.0"]["dependencies"]}
    env.expect.that_dict(solo_edges).contains_exactly({
        "foo": "",
        "solo-dep": "",
        "solo-win": 'sys_platform == "win32"',
    })
    bar_edges = {d["name"]: d["marker"] for d in result["packages"]["foo[bar]@1.0"]["dependencies"]}
    env.expect.that_dict(bar_edges).contains_exactly({
        "foo": "",
        "combo-dep": "",
        "combo-py310": 'python_version >= "3.10"',
        "explicit-bar": "",
    })
    qux_edges = {d["name"]: d["marker"] for d in result["packages"]["foo[qux]@1.0"]["dependencies"]}
    env.expect.that_dict(qux_edges).contains_exactly({
        "foo": "",
        "combo-dep": "",
        "combo-py310": 'python_version >= "3.10"',
    })

def _test_pdm_extra_package_entry_markers(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_pdm_extra_package_entry_markers_impl)

# buildifier: disable=unused-variable
def _test_discover_pdm_all_members_impl(env, target):
    lock_toml = "\n".join([
        "[[package]]",
        'name = "app-a"',
        'version = "0.1.0"',
        "editable = true",
        'path = "apps/a"',
        "[[package]]",
        'name = "ext-lib"',
        'version = "0.1.0"',
        "editable = true",
        'path = "../../libs/ext"',
        "[[package]]",
        'name = "non-string-path"',
        'version = "0.1.0"',
        "editable = true",
        "path = true",
        "[[package]]",
        'name = "non-editable"',
        'version = "0.1.0"',
        'path = "vendor/pkg"',
        "[[package]]",
        'name = "six"',
        'version = "1.17.0"',
    ])
    mctx = struct(
        path = lambda _lbl: struct(exists = True),
        read = lambda _path: lock_toml,
    )
    members = discover_pdm_all_members(mctx, Label("//:pdm.lock"))
    env.expect.that_collection([(m.name, m.path) for m in members]).contains_exactly([
        ("app-a", "apps/a"),
    ]).in_order()

    # Standalone pdm.lock with no editable members falls back to a root member.
    standalone_mctx = struct(
        path = lambda _lbl: struct(exists = True),
        read = lambda _path: '[[package]]\nname = "six"\nversion = "1.17.0"\n',
    )
    standalone_members = discover_pdm_all_members(standalone_mctx, Label("//:pdm.lock"))
    env.expect.that_collection([(m.name, m.path) for m in standalone_members]).contains_exactly([
        ("root", ""),
    ]).in_order()

def _test_discover_pdm_all_members(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_discover_pdm_all_members_impl)

# buildifier: disable=unused-variable
def _test_pdm_workspace_cache_matches_standalone_impl(env, target):
    """Cached multi-member PDM translation and resolve_workspace match standalone runs exactly."""
    proj_a = {
        "project": {
            "name": "app-a",
            "version": "0.1.0",
            "dependencies": ['forked>=1.0 ; sys_platform == "linux"', "local-lib==0.1.0"],
        },
        "dependency-groups": {"test": ["pytest==8.0.0"]},
    }
    proj_b = {
        "project": {
            "name": "app-b",
            "version": "0.1.0",
            "dependencies": ["forked>=1.0", "helper[opt]==1.0.0"],
        },
    }
    lock = _minimal_lock([
        {"name": "local-lib", "version": "0.1.0", "path": "libs/local", "dependencies": ["core==1.0.0"]},
        {"name": "core", "version": "1.0.0", "files": [_whl("core-1.0.0-py3-none-any.whl", "0")]},
        {"name": "forked", "version": "1.0.0", "marker": 'python_version < "3.11"', "files": [_whl("forked-1.0.0-py3-none-any.whl", "1")]},
        {"name": "forked", "version": "2.0.0", "marker": 'python_version >= "3.11"', "files": [_whl("forked-2.0.0-py3-none-any.whl", "2")]},
        {"name": "pytest", "version": "8.0.0", "files": [_whl("pytest-8.0.0-py3-none-any.whl", "3")]},
        {
            "name": "helper",
            "version": "1.0.0",
            "dependencies": ['opt-dep==1.0.0 ; extra == "opt"'],
            "files": [_whl("helper-1.0.0-py3-none-any.whl", "4")],
        },
        {"name": "opt-dep", "version": "1.0.0", "files": [_whl("opt_dep-1.0.0-py3-none-any.whl", "5")]},
    ])
    model_a = struct(
        projects = ["app-a"],
        dependency_groups = ["default", "group:test"],
        testonly_groups = ["group:test"],
        non_testonly_groups = ["default"],
        wildcard_testonly = False,
    )
    model_b = _lock_model(projects = ["app-b"])
    model_all = _lock_model(projects = ["*"], dependency_groups = ["*"])

    cases = [
        ("app_a", [proj_a], model_a, True, True),
        ("app_b", [proj_b], model_b, False, False),
        ("ws__build", [proj_a, proj_b], model_all, True, False),
    ]

    ws_cache = {}
    cached_raw = {}
    member_entries = []
    for repo_name, projects, model, inc_trans, trans_testonly in cases:
        cached = translate_pdm(projects, lock, model, workspace_cache = ws_cache)
        cached_raw[repo_name] = cached
        member_entries.append(struct(
            name = repo_name,
            lock_model_data = cached,
            include_transitive = inc_trans,
            transitive_testonly = trans_testonly,
        ))

    env.expect.that_bool(ws_cache.get("shared_packages", False)).equals(True)

    standalone_raw = {}
    for repo_name, projects, model, _inc_trans, _trans_testonly in cases:
        standalone = translate_pdm(projects, lock, model)
        env.expect.that_str(json.encode(cached_raw[repo_name])).equals(json.encode(standalone))
        standalone_raw[repo_name] = standalone

    hoisted_resolved = resolve_workspace(member_entries, shared_packages = True)
    for repo_name, _projects, _model, inc_trans, trans_testonly in cases:
        standalone_res = resolve(
            standalone_raw[repo_name],
            include_transitive = inc_trans,
            transitive_testonly = trans_testonly,
        )
        expected_dict = {
            "packages": standalone_res.packages,
            "pins": standalone_res.pins,
            "remote_files": standalone_res.remote_files,
            "cycle_groups": standalone_res.cycle_groups,
            "variants": standalone_res.variants,
            "testonly_pins": standalone_res.testonly_pins,
        }
        env.expect.that_str(json.encode(hoisted_resolved[repo_name])).equals(json.encode(expected_dict))

def _test_pdm_workspace_cache_matches_standalone(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_pdm_workspace_cache_matches_standalone_impl)

# buildifier: disable=unused-variable
def _test_pdm_file_missing_hash_impl(env, target):
    project = _minimal_project(deps = ["pkg==1.0.0"])
    lock = _minimal_lock([
        {
            "name": "pkg",
            "version": "1.0.0",
            "files": [{"file": "pkg-1.0.0-py3-none-any.whl"}],
        },
    ])
    result = translate_pdm(project, lock, _lock_model())
    files = result["packages"]["pkg@1.0.0"]["files"]
    env.expect.that_int(len(files)).equals(1)
    env.expect.that_str(files[0]["name"]).equals("pkg-1.0.0-py3-none-any.whl")
    env.expect.that_str(files[0]["sha256"]).equals("")

def _test_pdm_file_missing_hash(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_pdm_file_missing_hash_impl)

# buildifier: disable=unused-variable
def _test_pdm_versionless_local_package_impl(env, target):
    project = _minimal_project(deps = ["local-lib"])
    lock = _minimal_lock([
        {
            "name": "local-lib",
            "editable": True,
            "path": "libs/local",
            "dependencies": ["core==1.0.0"],
        },
        {
            "name": "core",
            "version": "1.0.0",
            "files": [_whl("core-1.0.0-py3-none-any.whl", "1")],
        },
    ])
    result = translate_pdm(project, lock, _lock_model())
    env.expect.that_collection(result["pins"].keys()).contains_exactly(["core"])
    env.expect.that_str(result["pins"]["core"]).equals("core@1.0.0")
    env.expect.that_collection(result["packages"].keys()).contains_exactly(["core@1.0.0"])

def _test_pdm_versionless_local_package(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_pdm_versionless_local_package_impl)

def _pdm_versionless_non_local_subject_impl(_ctx):
    project = _minimal_project(deps = ["broken"])
    lock = _minimal_lock([
        {
            "name": "broken",
            "files": [_whl("broken-1.0.0-py3-none-any.whl", "1")],
        },
    ])
    translate_pdm(project, lock, _lock_model())
    return []

_pdm_versionless_non_local_subject = rule(implementation = _pdm_versionless_non_local_subject_impl)

def _test_pdm_versionless_non_local_fails_impl(env, target):
    env.expect.that_target(target).failures().contains_predicate(
        matching.contains("Package 'broken' in pdm.lock is missing a 'version' field"),
    )

def _test_pdm_versionless_non_local_fails(name):
    util.helper_target(_pdm_versionless_non_local_subject, name = name + "_subject")
    analysis_test(
        name = name,
        target = name + "_subject",
        expect_failure = True,
        impl = _test_pdm_versionless_non_local_fails_impl,
    )

# buildifier: disable=unused-variable
def _test_pdm_unforked_marker_not_tied_to_other_fork_impl(env, target):
    """An unforked package reached from a local member stays unconditional even if its marker matches another package's fork."""
    project = _minimal_project(["local-lib"])
    lock = _minimal_lock([
        {
            "name": "local-lib",
            "version": "0.1.0",
            "path": "./local-lib",
            "dependencies": [
                "forked",
                'exceptiongroup; python_version < "3.11"',
            ],
        },
        {
            "name": "forked",
            "version": "1.0.0",
            "marker": 'python_version < "3.11"',
            "files": [_whl("forked-1.0.0-py3-none-any.whl", "111")],
        },
        {
            "name": "forked",
            "version": "2.0.0",
            "marker": 'python_version >= "3.11"',
            "files": [_whl("forked-2.0.0-py3-none-any.whl", "222")],
        },
        {
            "name": "exceptiongroup",
            "version": "1.2.0",
            "marker": 'python_version < "3.11"',
            "files": [_whl("exceptiongroup-1.2.0-py3-none-any.whl", "333")],
        },
    ])
    result = translate_pdm(project, lock, _lock_model())
    env.expect.that_collection(result["pins"]["forked"]).contains_exactly([
        {"marker": 'python_version < "3.11"', "target": "forked@1.0.0"},
        {"marker": 'python_version >= "3.11"', "target": "forked@2.0.0"},
    ])
    env.expect.that_collection(result["pins"]["exceptiongroup"]).contains_exactly([
        {"marker": 'python_version < "3.11"', "target": "exceptiongroup@1.2.0"},
    ])

def _test_pdm_unforked_marker_not_tied_to_other_fork(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_pdm_unforked_marker_not_tied_to_other_fork_impl)

# --- test_pdm_460_extra_markers ---

# buildifier: disable=unused-variable
def _test_pdm_460_extra_markers_impl(env, target):
    """PDM 4.6.0 (pdm#2638) retains extra markers on multi-extra entries so each extra resolves cleanly."""
    lock = _minimal_lock(
        [
            {
                "name": "foo",
                "version": "1.0",
                "dependencies": ["base-dep==1.0"],
                "files": [_whl("foo-1.0-py3-none-any.whl", "f")],
            },
            {
                "name": "foo",
                "version": "1.0",
                "extras": ["bar", "qux", "My_Extra"],
                "dependencies": [
                    "foo==1.0",
                    'bar-dep==1.0; extra == "bar"',
                    'qux-dep==1.0; extra == "qux" and python_version >= "3.10"',
                    'shared>=1.0; extra == "bar"',
                    'shared>=2.0; extra == "qux"',
                    'combo==1.0; extra == "bar" or extra == "qux"',
                    'cond==1.0; (extra == "bar" and os_name == "nt") or (extra == "qux" and os_name == "posix")',
                    'rev-dep==1.0; "bar" == extra',
                    'norm-dep==1.0; extra == "my-extra"',
                    'lit-dep==1.0; platform_version == "extra-1" and extra == "bar"',
                    'unrelated==1.0; extra == "other"',
                ],
                "files": [_whl("foo-1.0-py3-none-any.whl", "f")],
            },
            {"name": "base-dep", "version": "1.0", "files": [_whl("base_dep-1.0-py3-none-any.whl", "1")]},
            {"name": "bar-dep", "version": "1.0", "files": [_whl("bar_dep-1.0-py3-none-any.whl", "2")]},
            {"name": "qux-dep", "version": "1.0", "files": [_whl("qux_dep-1.0-py3-none-any.whl", "3")]},
            {"name": "shared", "version": "2.0", "files": [_whl("shared-2.0-py3-none-any.whl", "4")]},
            {"name": "combo", "version": "1.0", "files": [_whl("combo-1.0-py3-none-any.whl", "5")]},
            {"name": "cond", "version": "1.0", "files": [_whl("cond-1.0-py3-none-any.whl", "6")]},
            {"name": "rev-dep", "version": "1.0", "files": [_whl("rev_dep-1.0-py3-none-any.whl", "7")]},
            {"name": "norm-dep", "version": "1.0", "files": [_whl("norm_dep-1.0-py3-none-any.whl", "8")]},
            {"name": "lit-dep", "version": "1.0", "files": [_whl("lit_dep-1.0-py3-none-any.whl", "9")]},
            {"name": "unrelated", "version": "1.0", "files": [_whl("unrelated-1.0-py3-none-any.whl", "a")]},
        ],
        lock_version = "4.6.0",
    )

    raw_bar = translate_pdm(_minimal_project(deps = ["foo[bar]==1.0"]), lock, _lock_model())
    raw_qux = translate_pdm(_minimal_project(deps = ["foo[qux]==1.0"]), lock, _lock_model())
    raw_base = translate_pdm(_minimal_project(deps = ["foo==1.0"]), lock, _lock_model())
    raw_norm = translate_pdm(_minimal_project(deps = ["foo[My_Extra]==1.0"]), lock, _lock_model())

    env.expect.that_dict({d["name"]: d["marker"] for d in raw_bar["packages"]["foo@1.0"]["dependencies"]}).contains_exactly({
        "base-dep": "",
    })
    env.expect.that_dict({d["name"]: d["marker"] for d in raw_bar["packages"]["foo[bar]@1.0"]["dependencies"]}).contains_exactly({
        "foo": "",
        "bar-dep": "",
        "shared": "",
        "combo": "",
        "cond": 'os_name == "nt"',
        "rev-dep": "",
        "lit-dep": 'platform_version == "extra-1"',
    })
    env.expect.that_dict({d["name"]: d["marker"] for d in raw_qux["packages"]["foo[qux]@1.0"]["dependencies"]}).contains_exactly({
        "foo": "",
        "qux-dep": 'python_version >= "3.10"',
        "shared": "",
        "combo": "",
        "cond": 'os_name == "posix"',
    })
    env.expect.that_dict({d["name"]: d["marker"] for d in raw_norm["packages"]["foo[my-extra]@1.0"]["dependencies"]}).contains_exactly({
        "foo": "",
        "norm-dep": "",
    })

    # Per-repo reachability stays isolated to only the requested extra.
    res_bar = resolve(raw_bar, include_transitive = True)
    env.expect.that_collection(res_bar.pins.keys()).contains_exactly([
        "foo",
        "foo[bar]",
        "base-dep",
        "bar-dep",
        "shared",
        "combo",
        "cond",
        "rev-dep",
        "lit-dep",
    ])
    res_qux = resolve(raw_qux, include_transitive = True)
    env.expect.that_collection(res_qux.pins.keys()).contains_exactly([
        "foo",
        "foo[qux]",
        "base-dep",
        "qux-dep",
        "shared",
        "combo",
        "cond",
    ])
    res_base = resolve(raw_base, include_transitive = True)
    env.expect.that_collection(res_base.pins.keys()).contains_exactly([
        "foo",
        "base-dep",
    ])

def _test_pdm_460_extra_markers(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_pdm_460_extra_markers_impl)

# --- test_pdm_self_referencing_extra ---

# buildifier: disable=unused-variable
def _test_pdm_self_referencing_extra_impl(env, target):
    """Self-referencing extras like `foo[all] -> foo[bar]` resolve without being dropped."""
    base_pkgs = [
        {
            "name": "foo",
            "version": "1.0",
            "dependencies": ["base-dep==1.0"],
            "files": [_whl("foo-1.0-py3-none-any.whl", "f")],
        },
        {"name": "base-dep", "version": "1.0", "files": [_whl("base_dep-1.0-py3-none-any.whl", "1")]},
        {"name": "bar-dep", "version": "1.0", "files": [_whl("bar_dep-1.0-py3-none-any.whl", "2")]},
    ]
    separate_lock = _minimal_lock(
        base_pkgs + [
            {
                "name": "foo",
                "version": "1.0",
                "extras": ["all"],
                "dependencies": ["foo==1.0", 'foo[bar]; extra == "all"', 'foo[all]; extra == "all"'],
                "files": [_whl("foo-1.0-py3-none-any.whl", "f")],
            },
            {
                "name": "foo",
                "version": "1.0",
                "extras": ["bar"],
                "dependencies": ["foo==1.0", 'bar-dep==1.0; extra == "bar"'],
                "files": [_whl("foo-1.0-py3-none-any.whl", "f")],
            },
        ],
        lock_version = "4.6.0",
    )
    combined_lock = _minimal_lock(
        base_pkgs + [
            {
                "name": "foo",
                "version": "1.0",
                "extras": ["all", "bar"],
                "dependencies": [
                    "foo==1.0",
                    'foo[bar]; extra == "all"',
                    'bar-dep==1.0; extra == "bar"',
                ],
                "files": [_whl("foo-1.0-py3-none-any.whl", "f")],
            },
        ],
        lock_version = "4.6.0",
    )

    for lock in (separate_lock, combined_lock):
        raw = translate_pdm(_minimal_project(deps = ["foo[all]==1.0"]), lock, _lock_model())
        env.expect.that_dict({d["name"]: d["marker"] for d in raw["packages"]["foo[all]@1.0"]["dependencies"]}).contains_exactly({
            "foo": "",
            "foo[bar]": "",
        })
        env.expect.that_dict({d["name"]: d["marker"] for d in raw["packages"]["foo[bar]@1.0"]["dependencies"]}).contains_exactly({
            "foo": "",
            "bar-dep": "",
        })
        res = resolve(raw, include_transitive = True)
        env.expect.that_collection(res.pins.keys()).contains_exactly([
            "foo",
            "foo[all]",
            "base-dep",
            "bar-dep",
        ])

def _test_pdm_self_referencing_extra(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_pdm_self_referencing_extra_impl)

# --- test_pdm_forked_package_with_extras ---

# buildifier: disable=unused-variable
def _test_pdm_forked_package_with_extras_impl(env, target):
    """Multi-target forked packages with extras keep markers and pin self-extras to their own version."""
    lock = _minimal_lock(
        [
            # Place extra entries before base entries to verify order independence.
            {
                "name": "foo",
                "version": "1.0",
                "extras": ["all", "bar"],
                "marker": 'python_version < "3.11"',
                "dependencies": ["foo==1.0", 'foo[bar]; extra == "all"', 'bar-dep==1.0; extra == "bar"'],
                "files": [_whl("foo-1.0-py3-none-any.whl", "1")],
            },
            {
                "name": "foo",
                "version": "1.0",
                "marker": 'python_version < "3.11"',
                "files": [_whl("foo-1.0-py3-none-any.whl", "1")],
            },
            {
                "name": "foo",
                "version": "2.0",
                "extras": ["all", "bar"],
                "marker": 'python_version >= "3.11"',
                "dependencies": ["foo==2.0", 'foo[bar]; extra == "all"', 'bar-dep==2.0; extra == "bar"'],
                "files": [_whl("foo-2.0-py3-none-any.whl", "2")],
            },
            {
                "name": "foo",
                "version": "2.0",
                "marker": 'python_version >= "3.11"',
                "files": [_whl("foo-2.0-py3-none-any.whl", "2")],
            },
            {
                "name": "bar-dep",
                "version": "1.0",
                "marker": 'python_version < "3.11"',
                "files": [_whl("bar_dep-1.0-py3-none-any.whl", "3")],
            },
            {
                "name": "bar-dep",
                "version": "2.0",
                "marker": 'python_version >= "3.11"',
                "files": [_whl("bar_dep-2.0-py3-none-any.whl", "4")],
            },
        ],
        lock_version = "4.6.0",
    )

    raw = translate_pdm(_minimal_project(deps = ["foo[all]"]), lock, _lock_model())
    env.expect.that_collection(raw["pins"]["foo[all]"]).contains_exactly([
        {"marker": 'python_version < "3.11"', "target": "foo[all]@1.0"},
        {"marker": 'python_version >= "3.11"', "target": "foo[all]@2.0"},
    ])
    env.expect.that_dict({d["name"] + "@" + d["version"]: d["marker"] for d in raw["packages"]["foo[all]@1.0"]["dependencies"]}).contains_exactly({
        "foo@1.0": "",
        "foo[bar]@1.0": "",
    })
    env.expect.that_dict({d["name"] + "@" + d["version"]: d["marker"] for d in raw["packages"]["foo[all]@2.0"]["dependencies"]}).contains_exactly({
        "foo@2.0": "",
        "foo[bar]@2.0": "",
    })

def _test_pdm_forked_package_with_extras(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_pdm_forked_package_with_extras_impl)

# --- test_pdm_local_editable_with_extras ---

# buildifier: disable=unused-variable
def _test_pdm_local_editable_with_extras_impl(env, target):
    """Local editable entries with extras deduplicate in member discovery and expand cleanly."""
    lock_toml = "\n".join([
        "[[package]]",
        'name = "local-lib"',
        'version = "0.1.0"',
        "editable = true",
        'path = "libs/local"',
        "[[package]]",
        'name = "local-lib"',
        'version = "0.1.0"',
        'extras = ["opt"]',
        "editable = true",
        'path = "libs/local"',
    ])
    fake_mctx = struct(
        path = lambda _lbl: struct(exists = True),
        read = lambda _path: lock_toml,
    )
    members = discover_pdm_all_members(fake_mctx, Label("//:pdm.lock"))
    env.expect.that_collection([(m.name, m.path) for m in members]).contains_exactly([
        ("local-lib", "libs/local"),
    ])

    lock = _minimal_lock(
        [
            {
                "name": "local-lib",
                "version": "0.1.0",
                "editable": True,
                "path": "libs/local",
                "dependencies": ["base-dep==1.0", "third[bar]==1.0"],
            },
            {
                "name": "local-lib",
                "version": "0.1.0",
                "extras": ["opt"],
                "editable": True,
                "path": "libs/local",
                "dependencies": ["local-lib==0.1.0", 'opt-dep==1.0; extra == "opt"'],
            },
            {
                "name": "third",
                "version": "1.0",
                "files": [_whl("third-1.0-py3-none-any.whl", "t")],
            },
            {
                "name": "third",
                "version": "1.0",
                "extras": ["bar"],
                "dependencies": ["third==1.0", 'bar-dep==1.0; extra == "bar"'],
                "files": [_whl("third-1.0-py3-none-any.whl", "t")],
            },
            {"name": "base-dep", "version": "1.0", "files": [_whl("base_dep-1.0-py3-none-any.whl", "1")]},
            {"name": "opt-dep", "version": "1.0", "files": [_whl("opt_dep-1.0-py3-none-any.whl", "2")]},
            {"name": "bar-dep", "version": "1.0", "files": [_whl("bar_dep-1.0-py3-none-any.whl", "3")]},
        ],
        lock_version = "4.6.0",
    )

    bare_res = translate_pdm(_minimal_project(deps = ["local-lib"]), lock, _lock_model())
    env.expect.that_collection(bare_res["pins"].keys()).contains_exactly(["base-dep", "third[bar]"])
    env.expect.that_str(bare_res["pins"]["third[bar]"]).equals("third[bar]@1.0")

    opt_res = translate_pdm(_minimal_project(deps = ["local-lib[opt]"]), lock, _lock_model())
    env.expect.that_collection(opt_res["pins"].keys()).contains_exactly(["base-dep", "opt-dep", "third[bar]"])
    env.expect.that_str(opt_res["pins"]["opt-dep"]).equals("opt-dep@1.0")

def _test_pdm_local_editable_with_extras(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_pdm_local_editable_with_extras_impl)

# --- Test suite ---

def pdm_translator_test_suite(name):
    test_suite(
        name = name,
        tests = [
            _test_pdm_minimal_lock,
            _test_pdm_package_with_groups_default_only,
            _test_pdm_package_with_groups_dev_included,
            _test_pdm_conditional_dependency,
            _test_pdm_cross_platform_files,
            _test_pdm_local_editable_package,
            _test_pdm_file_hashes,
            _test_pdm_extras_in_markers,
            _test_pdm_extra_dependency,
            _test_pdm_resolution_forks,
            _test_pdm_root_dependency_markers,
            _test_pdm_git_dependency,
            _test_pdm_transitive_include_group_and_root_extra_pin,
            _test_pdm_multi_project_workspace,
            _test_pdm_forked_transitive_dep,
            _test_pdm_extra_package_entry_markers,
            _test_discover_pdm_all_members,
            _test_pdm_workspace_cache_matches_standalone,
            _test_pdm_file_missing_hash,
            _test_pdm_versionless_local_package,
            _test_pdm_versionless_non_local_fails,
            _test_pdm_unforked_marker_not_tied_to_other_fork,
            _test_pdm_460_extra_markers,
            _test_pdm_self_referencing_extra,
            _test_pdm_forked_package_with_extras,
            _test_pdm_local_editable_with_extras,
        ],
    )
