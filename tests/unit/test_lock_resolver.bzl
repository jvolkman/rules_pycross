"""Tests for lock_resolver"""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:truth.bzl", "matching")
load("@rules_testing//lib:util.bzl", "util")

# buildifier: disable=bzl-visibility
load("//pycross/private:lock_resolver.bzl", "resolve", "resolve_workspace")

def _make_file(name, sha256 = "1234"):
    return {"name": name, "sha256": sha256}

def _make_dep(name, version, marker = "", key = None):
    d = {"name": name, "version": version, "marker": marker}
    if key:
        d["key"] = key
    return d

def _make_pkg(name, version, files, deps = None, source = None):
    pkg = {
        "name": name,
        "version": version,
        "dependencies": deps or [],
        "files": files,
    }
    if source:
        pkg["source"] = source
    return pkg

def _resolve_failure_subject_impl(ctx):
    lock_model_data = json.decode(ctx.attr.lock_model_data)
    annotations_data = json.decode(ctx.attr.annotations_data) if ctx.attr.annotations_data else None

    resolve(
        lock_model_data = lock_model_data,
        annotations_data = annotations_data,
    )
    return []

_resolve_failure_subject = rule(
    implementation = _resolve_failure_subject_impl,
    attrs = {
        "lock_model_data": attr.string(),
        "annotations_data": attr.string(default = ""),
    },
)

# buildifier: disable=unused-variable
def _test_basic_resolution_impl(env, target):
    lock_model_data = {
        "packages": {
            "foo@1.0": {
                "name": "foo",
                "version": "1.0",
                "dependencies": [],
                "files": [
                    {
                        "name": "foo-1.0.tar.gz",
                        "sha256": "12345",
                        "package_name": "foo",
                        "package_version": "1.0",
                    },
                ],
            },
        },
        "pins": {
            "foo": "foo@1.0",
        },
    }

    res = resolve(lock_model_data)

    env.expect.that_collection(res.pins.keys()).contains_exactly(["foo"])
    env.expect.that_collection(res.packages.keys()).contains_exactly(["foo@1.0"])

    # Verify file metadata is preserved in remote_files
    file_key = "foo-1.0.tar.gz/12345"
    env.expect.that_collection(res.remote_files.keys()).contains_exactly([file_key])
    f = res.remote_files[file_key]
    env.expect.that_str(f["package_name"]).equals("foo")
    env.expect.that_str(f["package_version"]).equals("1.0")

def _test_basic_resolution(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_basic_resolution_impl)

# buildifier: disable=unused-variable
def _test_create_transitive_aliases_with_extras_impl(env, target):
    lock_model_data = {
        "packages": {
            "selenium@1.0": {
                "name": "selenium",
                "version": "1.0",
                "dependencies": [
                    {"name": "urllib3[socks]", "version": "2.2.3"},
                ],
                "files": [{"name": "selenium-1.0.tar.gz", "sha256": "selenium123"}],
            },
            "urllib3@2.2.3": {
                "name": "urllib3",
                "version": "2.2.3",
                "dependencies": [],
                "files": [{"name": "urllib3-2.2.3.tar.gz", "sha256": "123"}],
            },
        },
        "pins": {
            "selenium": "selenium@1.0",
        },
    }

    res = resolve(lock_model_data, include_transitive = True)

    # Should have alias for urllib3 because it is resolved (transitively) and has only one version.
    env.expect.that_collection(res.pins.keys()).contains_exactly(["selenium", "urllib3"])
    env.expect.that_str(res.pins["urllib3"]).equals("urllib3@2.2.3")

def _test_create_transitive_aliases_with_extras(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_create_transitive_aliases_with_extras_impl)

# buildifier: disable=unused-variable
def _test_extra_build_tools_override_impl(env, target):
    lock_model_data = {
        "packages": {
            "foo@1.0": {
                "name": "foo",
                "version": "1.0",
                "dependencies": [],
                "files": [{"name": "foo-1.0.tar.gz", "sha256": "123"}],
            },
            "bar@1.0": {
                "name": "bar",
                "version": "1.0",
                "dependencies": [],
                "files": [{"name": "bar-1.0.tar.gz", "sha256": "456"}],
            },
            "baz@1.0": {
                "name": "baz",
                "version": "1.0",
                "dependencies": [],
                "files": [{"name": "baz-1.0.tar.gz", "sha256": "789"}],
            },
        },
        "pins": {
            "foo": "foo@1.0",
        },
    }

    annotations_data = {
        "*": {
            "extra_build_tools": ["baz@1.0"],
        },
        "foo": {
            "extra_build_tools": ["bar@1.0"],
        },
    }

    res = resolve(
        lock_model_data,
        annotations_data = annotations_data,
    )

    foo_pkg = res.packages["foo@1.0"]
    env.expect.that_collection(foo_pkg["extra_build_tools"]).contains_exactly(["bar@1.0"])
    env.expect.that_collection(res.packages["bar@1.0"]["extra_build_tools"]).contains_exactly(["baz@1.0"])

    # ignore_dependencies applies to declared runtime deps and does not drop inherited wildcard extra_build_tools.
    lock_with_runtime_dep = {
        "packages": {
            "foo@1.0": _make_pkg("foo", "1.0", [_make_file("foo-1.0.tar.gz")], deps = [_make_dep("bar", "1.0")]),
            "bar@1.0": _make_pkg("bar", "1.0", [_make_file("bar-1.0.tar.gz")]),
            "baz@1.0": _make_pkg("baz", "1.0", [_make_file("baz-1.0.tar.gz")]),
        },
        "pins": {"foo": "foo@1.0"},
    }
    res_ignored = resolve(
        lock_with_runtime_dep,
        annotations_data = {
            "*": {"extra_build_tools": ["baz@1.0"]},
            "foo": {"ignore_dependencies": ["bar", "baz"]},
        },
    )
    env.expect.that_collection(res_ignored.packages["foo@1.0"]["marker_dependencies"]).contains_exactly([])
    env.expect.that_collection(res_ignored.packages["foo@1.0"]["extra_build_tools"]).contains_exactly(["baz@1.0"])
    env.expect.that_collection(res_ignored.packages["bar@1.0"]["extra_build_tools"]).contains_exactly(["baz@1.0"])

# buildifier: disable=unused-variable
def _test_ungated_fallback_impl(env, target):
    """Build tools repos get an unconditional branch for pins that only have variant branches."""
    lock_model_data = {
        "packages": {
            "setuptools@75.8.0": _make_pkg("setuptools", "75.8.0", [_make_file("setuptools-75.8.0-py3-none-any.whl")]),
            "six@1.16.0": _make_pkg("six", "1.16.0", [_make_file("six-1.16.0-py2.py3-none-any.whl")]),
            "six@1.17.0": _make_pkg("six", "1.17.0", [_make_file("six-1.17.0-py2.py3-none-any.whl")]),
            "idna@3.10": _make_pkg("idna", "3.10", [_make_file("idna-3.10-py3-none-any.whl")]),
        },
        "pins": {
            # A direct dependency of one conflicting project only.
            "setuptools": [{"target": "setuptools@75.8.0", "variant": "package_a"}],
            # Different versions per variant: the fallback is the highest.
            "six": [
                {"target": "six@1.16.0", "variant": "package_a"},
                {"target": "six@1.17.0", "variant": "package_b"},
            ],
            # Already unconditional: unchanged.
            "idna": "idna@3.10",
        },
        "variants": [{"items": [{"package": "a", "kind": "project"}, {"package": "b", "kind": "project"}]}],
    }
    res = resolve(lock_model_data, ungated_fallback = True)
    env.expect.that_collection(res.pins["setuptools"]).contains_exactly([
        {"target": "setuptools@75.8.0", "variant": "package_a"},
        {"target": "setuptools@75.8.0", "fallback": True},
    ])
    env.expect.that_collection(res.pins["six"]).contains_exactly([
        {"target": "six@1.16.0", "variant": "package_a"},
        {"target": "six@1.17.0", "variant": "package_b"},
        {"target": "six@1.17.0", "fallback": True},
    ])
    env.expect.that_str(res.pins["idna"]).equals("idna@3.10")

    # Other repos keep variant-only pins, so an unselected variant still fails clearly.
    res = resolve(lock_model_data)
    env.expect.that_collection(res.pins["setuptools"]).contains_exactly([
        {"target": "setuptools@75.8.0", "variant": "package_a"},
    ])

def _test_ungated_fallback(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_ungated_fallback_impl)

def _test_extra_build_tools_override(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_extra_build_tools_override_impl)

# buildifier: disable=unused-variable
def _test_extra_dependencies_impl(env, target):
    lock_model_data = {
        "packages": {
            "foo@1.0": _make_pkg("foo", "1.0", [_make_file("foo-1.0.tar.gz")]),
            "bar@1.0": _make_pkg("bar", "1.0", [_make_file("bar-1.0.tar.gz")]),
        },
        "pins": {
            "foo": "foo@1.0",
        },
    }

    annotations_data = {
        "foo": {
            "extra_dependencies": ["bar@1.0"],
        },
    }

    res = resolve(lock_model_data, annotations_data = annotations_data)
    pkg = res.packages["foo@1.0"]

    # bar is added as an unconditional (empty-marker) runtime dependency of foo:
    # the additive counterpart to ignore_dependencies.
    env.expect.that_collection([md["key"] for md in pkg["marker_dependencies"]]).contains_exactly(["bar@1.0"])
    env.expect.that_str(pkg["marker_dependencies"][0]["marker"]).equals("")

    # ...and it is pulled into the resolved closure even though nothing else requires it.
    env.expect.that_collection(res.packages.keys()).contains_exactly(["foo@1.0", "bar@1.0"])

def _test_extra_dependencies(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_extra_dependencies_impl)

# buildifier: disable=unused-variable
def _test_synthesized_deps_impl(env, target):
    lock_model_data = {
        "packages": {
            "foo@1.0": {
                "name": "foo",
                "version": "1.0",
                "dependencies": [],
                "files": [{"name": "foo-1.0.tar.gz", "sha256": "123"}],
            },
        },
        "pins": {
            "foo[extra]": "foo[extra]@1.0",
        },
    }

    # foo[extra]@1.0 is NOT in packages, so it should be synthesized.
    res = resolve(lock_model_data)

    env.expect.that_collection(res.packages.keys()).contains_exactly(["foo@1.0", "foo[extra]@1.0"])

    extra_pkg = res.packages["foo[extra]@1.0"]

    # It should depend on the base package
    env.expect.that_collection([d["key"] for d in extra_pkg["marker_dependencies"]]).contains("foo@1.0")

def _test_synthesized_deps(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_synthesized_deps_impl)

# buildifier: disable=unused-variable
def _test_multi_extra_pins_impl(env, target):
    lock_model_data = {
        "packages": {
            "foo@1.0": _make_pkg("foo", "1.0", [_make_file("foo-1.0.tar.gz")]),
        },
        "pins": {
            "foo[bar]": "foo[bar]@1.0",
            "foo[baz]": "foo[baz]@1.0",
        },
    }

    res = resolve(lock_model_data)

    # Both extras survive as distinct pins rather than collapsing to a single
    # "foo" entry, which would silently drop all but the last extra.
    env.expect.that_collection(res.pins.keys()).contains_at_least(["foo[bar]", "foo[baz]"])

def _test_multi_extra_pins(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_multi_extra_pins_impl)

# buildifier: disable=unused-variable
def _test_cycle_two_nodes_impl(env, target):
    lock_model_data = {
        "packages": {
            "a@1.0": {
                "name": "a",
                "version": "1.0",
                "dependencies": [{"name": "b", "version": "1.0"}],
                "files": [{"name": "a-1.0.tar.gz", "sha256": "a123"}],
            },
            "b@1.0": {
                "name": "b",
                "version": "1.0",
                "dependencies": [{"name": "a", "version": "1.0"}],
                "files": [{"name": "b-1.0.tar.gz", "sha256": "b123"}],
            },
        },
        "pins": {
            "a": "a@1.0",
        },
    }

    res = resolve(lock_model_data)

    env.expect.that_collection(res.cycle_groups.keys()).has_size(1)
    group_name = res.cycle_groups.keys()[0]
    env.expect.that_collection(res.cycle_groups[group_name]).contains_exactly(["a@1.0", "b@1.0"])

def _test_cycle_two_nodes(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_cycle_two_nodes_impl)

# buildifier: disable=unused-variable
def _test_cycle_via_extra_impl(env, target):
    lock_model_data = {
        "packages": {
            "foo@1.0": _make_pkg("foo", "1.0", [_make_file("foo-1.0.tar.gz")], deps = [_make_dep("depA[test]", "1.0")]),
            "depA@1.0": _make_pkg("depA", "1.0", [_make_file("depA-1.0.tar.gz")], deps = [_make_dep("depB", "1.0", marker = "extra == 'test'")]),
            "depB@1.0": _make_pkg("depB", "1.0", [_make_file("depB-1.0.tar.gz")], deps = [_make_dep("depA[test]", "1.0")]),
        },
        "pins": {
            "foo": "foo@1.0",
        },
    }

    res = resolve(lock_model_data)

    # We expect a cycle involving depA[test]@1.0, depB@1.0, and depA@1.0
    # Let's see what we get.
    env.expect.that_collection(res.cycle_groups.keys()).has_size(1)
    if len(res.cycle_groups.keys()) > 0:
        group_name = res.cycle_groups.keys()[0]

        # In Python, the cycle members were the keys.
        # Let's see if depA[test]@1.0 is in it.
        env.expect.that_collection(res.cycle_groups[group_name]).contains("depA[test]@1.0")

def _test_cycle_via_extra(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_cycle_via_extra_impl)

# buildifier: disable=unused-variable
def _test_cycle_three_nodes_impl(env, target):
    lock_model_data = {
        "packages": {
            "a@1.0": _make_pkg("a", "1.0", [_make_file("a-1.0.tar.gz")], deps = [_make_dep("b", "1.0")]),
            "b@1.0": _make_pkg("b", "1.0", [_make_file("b-1.0.tar.gz")], deps = [_make_dep("c", "1.0")]),
            "c@1.0": _make_pkg("c", "1.0", [_make_file("c-1.0.tar.gz")], deps = [_make_dep("a", "1.0")]),
        },
        "pins": {
            "a": "a@1.0",
            "b": "b@1.0",
            "c": "c@1.0",
        },
    }

    res = resolve(lock_model_data)

    pkg_a = res.packages["a@1.0"]
    pkg_b = res.packages["b@1.0"]
    pkg_c = res.packages["c@1.0"]

    env.expect.that_bool(pkg_a["cycle_group"] != None).equals(True)
    group = pkg_a["cycle_group"]

    env.expect.that_str(pkg_b["cycle_group"]).equals(group)
    env.expect.that_str(pkg_c["cycle_group"]).equals(group)

    env.expect.that_collection(res.cycle_groups[group]).has_size(3)
    env.expect.that_collection(res.cycle_groups[group]).contains_exactly(["a@1.0", "b@1.0", "c@1.0"])

def _test_cycle_three_nodes(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_cycle_three_nodes_impl)

# buildifier: disable=unused-variable
def _test_no_cycles_impl(env, target):
    lock_model_data = {
        "packages": {
            "a@1.0": _make_pkg("a", "1.0", [_make_file("a-1.0.tar.gz")], deps = [_make_dep("b", "1.0")]),
            "b@1.0": _make_pkg("b", "1.0", [_make_file("b-1.0.tar.gz")], deps = [_make_dep("c", "1.0")]),
            "c@1.0": _make_pkg("c", "1.0", [_make_file("c-1.0.tar.gz")]),
        },
        "pins": {
            "a": "a@1.0",
        },
    }

    res = resolve(lock_model_data)

    for pkg in res.packages.values():
        env.expect.that_bool(pkg.get("cycle_group") == None).equals(True)

    env.expect.that_collection(res.cycle_groups.keys()).has_size(0)

def _test_no_cycles(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_no_cycles_impl)

# buildifier: disable=unused-variable
def _test_cycle_group_naming_stable_impl(env, target):
    lock_model_data = {
        "packages": {
            "a@1.0": _make_pkg("a", "1.0", [_make_file("a-1.0.tar.gz")], deps = [_make_dep("b", "1.0")]),
            "b@1.0": _make_pkg("b", "1.0", [_make_file("b-1.0.tar.gz")], deps = [_make_dep("a", "1.0")]),
        },
        "pins": {
            "a": "a@1.0",
            "b": "b@1.0",
        },
    }

    res1 = resolve(lock_model_data)
    res2 = resolve(lock_model_data)

    group1 = res1.packages["a@1.0"]["cycle_group"]
    group2 = res2.packages["a@1.0"]["cycle_group"]

    env.expect.that_str(group1).equals(group2)
    env.expect.that_str(group1).contains("group_")

def _test_cycle_group_naming_stable(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_cycle_group_naming_stable_impl)

# buildifier: disable=unused-variable
def _test_multiple_disconnected_cycles_impl(env, target):
    lock_model_data = {
        "packages": {
            "a@1.0": _make_pkg("a", "1.0", [_make_file("a-1.0.tar.gz")], deps = [_make_dep("b", "1.0")]),
            "b@1.0": _make_pkg("b", "1.0", [_make_file("b-1.0.tar.gz")], deps = [_make_dep("a", "1.0")]),
            "x@1.0": _make_pkg("x", "1.0", [_make_file("x-1.0.tar.gz")], deps = [_make_dep("y", "1.0")]),
            "y@1.0": _make_pkg("y", "1.0", [_make_file("y-1.0.tar.gz")], deps = [_make_dep("x", "1.0")]),
        },
        "pins": {
            "a": "a@1.0",
            "b": "b@1.0",
            "x": "x@1.0",
            "y": "y@1.0",
        },
    }

    res = resolve(lock_model_data)

    pkg_a = res.packages["a@1.0"]
    pkg_x = res.packages["x@1.0"]

    group_ab = pkg_a["cycle_group"]
    group_xy = pkg_x["cycle_group"]

    env.expect.that_bool(group_ab != None).equals(True)
    env.expect.that_bool(group_xy != None).equals(True)

    env.expect.that_bool(group_ab == group_xy).equals(False)

    env.expect.that_collection(res.cycle_groups.keys()).has_size(2)

def _test_multiple_disconnected_cycles(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_multiple_disconnected_cycles_impl)

# buildifier: disable=unused-variable
def _test_cycle_eight_member_hub_and_spoke_impl(env, target):
    lock_model_data = {
        "packages": {
            "packaging@1.0": _make_pkg("packaging", "1.0", [_make_file("packaging-1.0.tar.gz")]),
            "jinja2@1.0": _make_pkg("jinja2", "1.0", [_make_file("jinja2-1.0.tar.gz")]),
            "attrs@1.0": _make_pkg("attrs", "1.0", [_make_file("attrs-1.0.tar.gz")]),
            "airflow@2.0": _make_pkg(
                "airflow",
                "2.0",
                [_make_file("airflow-2.0.tar.gz")],
                deps = [_make_dep("airflow-core", "2.0"), _make_dep("task-sdk", "2.0")],
            ),
            "airflow-core@2.0": _make_pkg(
                "airflow-core",
                "2.0",
                [_make_file("airflow_core-2.0.tar.gz")],
                deps = [
                    _make_dep("provider-compat", "2.0"),
                    _make_dep("provider-io", "2.0"),
                    _make_dep("provider-sql", "2.0"),
                    _make_dep("provider-smtp", "2.0"),
                    _make_dep("provider-standard", "2.0"),
                    _make_dep("task-sdk", "2.0"),
                    _make_dep("packaging", "1.0"),
                    _make_dep("jinja2", "1.0"),
                ],
            ),
            "task-sdk@2.0": _make_pkg(
                "task-sdk",
                "2.0",
                [_make_file("task_sdk-2.0.tar.gz")],
                deps = [_make_dep("airflow-core", "2.0"), _make_dep("attrs", "1.0")],
            ),
            "provider-compat@2.0": _make_pkg(
                "provider-compat",
                "2.0",
                [_make_file("provider_compat-2.0.tar.gz")],
                deps = [_make_dep("airflow", "2.0")],
            ),
            "provider-io@2.0": _make_pkg(
                "provider-io",
                "2.0",
                [_make_file("provider_io-2.0.tar.gz")],
                deps = [_make_dep("airflow", "2.0")],
            ),
            "provider-sql@2.0": _make_pkg(
                "provider-sql",
                "2.0",
                [_make_file("provider_sql-2.0.tar.gz")],
                deps = [_make_dep("airflow", "2.0")],
            ),
            "provider-smtp@2.0": _make_pkg(
                "provider-smtp",
                "2.0",
                [_make_file("provider_smtp-2.0.tar.gz")],
                deps = [_make_dep("airflow", "2.0"), _make_dep("provider-compat", "2.0")],
            ),
            "provider-standard@2.0": _make_pkg(
                "provider-standard",
                "2.0",
                [_make_file("provider_standard-2.0.tar.gz")],
                deps = [_make_dep("airflow", "2.0")],
            ),
        },
        "pins": {
            "airflow": "airflow@2.0",
        },
    }

    res = resolve(lock_model_data)

    cycle_members = [
        "airflow@2.0",
        "airflow-core@2.0",
        "task-sdk@2.0",
        "provider-compat@2.0",
        "provider-io@2.0",
        "provider-sql@2.0",
        "provider-smtp@2.0",
        "provider-standard@2.0",
    ]

    pkg_airflow = res.packages["airflow@2.0"]
    group = pkg_airflow["cycle_group"]
    env.expect.that_bool(group != None).equals(True)

    for member in cycle_members:
        pkg = res.packages[member]
        env.expect.that_str(pkg["cycle_group"]).equals(group)

    env.expect.that_collection(res.cycle_groups[group]).has_size(8)

    for leaf in ["packaging@1.0", "jinja2@1.0", "attrs@1.0"]:
        pkg = res.packages[leaf]
        env.expect.that_bool(pkg.get("cycle_group") == None).equals(True)

def _test_cycle_eight_member_hub_and_spoke(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_cycle_eight_member_hub_and_spoke_impl)

# buildifier: disable=unused-variable
def _test_cycle_with_non_cycle_tail_impl(env, target):
    lock_model_data = {
        "packages": {
            "a@1.0": _make_pkg("a", "1.0", [_make_file("a-1.0.tar.gz")], deps = [_make_dep("b", "1.0")]),
            "b@1.0": _make_pkg("b", "1.0", [_make_file("b-1.0.tar.gz")], deps = [_make_dep("c", "1.0")]),
            "c@1.0": _make_pkg(
                "c",
                "1.0",
                [_make_file("c-1.0.tar.gz")],
                deps = [_make_dep("a", "1.0"), _make_dep("d", "1.0")],
            ),
            "d@1.0": _make_pkg("d", "1.0", [_make_file("d-1.0.tar.gz")], deps = [_make_dep("e", "1.0")]),
            "e@1.0": _make_pkg("e", "1.0", [_make_file("e-1.0.tar.gz")], deps = [_make_dep("f", "1.0")]),
            "f@1.0": _make_pkg("f", "1.0", [_make_file("f-1.0.tar.gz")], deps = [_make_dep("g", "1.0")]),
            "g@1.0": _make_pkg("g", "1.0", [_make_file("g-1.0.tar.gz")]),
        },
        "pins": {
            "a": "a@1.0",
        },
    }

    res = resolve(lock_model_data)

    pkg_a = res.packages["a@1.0"]
    group = pkg_a["cycle_group"]
    env.expect.that_bool(group != None).equals(True)

    env.expect.that_str(res.packages["b@1.0"]["cycle_group"]).equals(group)
    env.expect.that_str(res.packages["c@1.0"]["cycle_group"]).equals(group)

    env.expect.that_collection(res.cycle_groups[group]).has_size(3)

    for tail in ["d@1.0", "e@1.0", "f@1.0", "g@1.0"]:
        pkg = res.packages[tail]
        env.expect.that_bool(pkg.get("cycle_group") == None).equals(True)

def _test_cycle_with_non_cycle_tail(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_cycle_with_non_cycle_tail_impl)

# buildifier: disable=unused-variable
def _test_conditional_cycle_union_semantics_impl(env, target):
    lock_model_data = {
        "packages": {
            "a@1.0": _make_pkg("a", "1.0", [_make_file("a-1.0.tar.gz")], deps = [_make_dep("b", "1.0")]),
            "b@1.0": _make_pkg(
                "b",
                "1.0",
                [_make_file("b-1.0.tar.gz")],
                deps = [_make_dep("a", "1.0", marker = "sys_platform == 'linux'")],
            ),
        },
        "pins": {
            "a": "a@1.0",
            "b": "b@1.0",
        },
    }

    res = resolve(lock_model_data)

    pkg_a = res.packages["a@1.0"]
    group = pkg_a["cycle_group"]
    env.expect.that_bool(group != None).equals(True)

    env.expect.that_str(res.packages["b@1.0"]["cycle_group"]).equals(group)

def _test_conditional_cycle_union_semantics(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_conditional_cycle_union_semantics_impl)

# buildifier: disable=unused-variable
def _test_interconnected_cycles_impl(env, target):
    lock_model_data = {
        "packages": {
            "a@1.0": _make_pkg("a", "1.0", [_make_file("a-1.0.tar.gz")], deps = [_make_dep("b", "1.0")]),
            "b@1.0": _make_pkg(
                "b",
                "1.0",
                [_make_file("b-1.0.tar.gz")],
                deps = [_make_dep("c", "1.0"), _make_dep("e", "1.0")],
            ),
            "c@1.0": _make_pkg("c", "1.0", [_make_file("c-1.0.tar.gz")], deps = [_make_dep("d", "1.0")]),
            "d@1.0": _make_pkg("d", "1.0", [_make_file("d-1.0.tar.gz")], deps = [_make_dep("b", "1.0")]),
            "e@1.0": _make_pkg("e", "1.0", [_make_file("e-1.0.tar.gz")], deps = [_make_dep("f", "1.0")]),
            "f@1.0": _make_pkg(
                "f",
                "1.0",
                [_make_file("f-1.0.tar.gz")],
                deps = [_make_dep("e", "1.0"), _make_dep("g", "1.0")],
            ),
            "g@1.0": _make_pkg("g", "1.0", [_make_file("g-1.0.tar.gz")]),
        },
        "pins": {
            "a": "a@1.0",
        },
    }

    res = resolve(lock_model_data)

    pkg_b = res.packages["b@1.0"]
    group_bcd = pkg_b["cycle_group"]
    env.expect.that_bool(group_bcd != None).equals(True)

    env.expect.that_str(res.packages["c@1.0"]["cycle_group"]).equals(group_bcd)
    env.expect.that_str(res.packages["d@1.0"]["cycle_group"]).equals(group_bcd)

    pkg_e = res.packages["e@1.0"]
    group_ef = pkg_e["cycle_group"]
    env.expect.that_bool(group_ef != None).equals(True)

    env.expect.that_str(res.packages["f@1.0"]["cycle_group"]).equals(group_ef)

    env.expect.that_bool(group_bcd == group_ef).equals(False)

    env.expect.that_bool(res.packages["a@1.0"].get("cycle_group") == None).equals(True)
    env.expect.that_bool(res.packages["g@1.0"].get("cycle_group") == None).equals(True)

def _test_interconnected_cycles(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_interconnected_cycles_impl)

# buildifier: disable=unused-variable
def _test_no_cycles_diamond_impl(env, target):
    lock_model_data = {
        "packages": {
            "a@1.0": _make_pkg(
                "a",
                "1.0",
                [_make_file("a-1.0.tar.gz")],
                deps = [_make_dep("b", "1.0"), _make_dep("c", "1.0")],
            ),
            "b@1.0": _make_pkg("b", "1.0", [_make_file("b-1.0.tar.gz")], deps = [_make_dep("d", "1.0")]),
            "c@1.0": _make_pkg("c", "1.0", [_make_file("c-1.0.tar.gz")], deps = [_make_dep("d", "1.0")]),
            "d@1.0": _make_pkg("d", "1.0", [_make_file("d-1.0.tar.gz")]),
        },
        "pins": {
            "a": "a@1.0",
        },
    }

    res = resolve(lock_model_data)

    for pkg in res.packages.values():
        env.expect.that_bool(pkg.get("cycle_group") == None).equals(True)

    env.expect.that_collection(res.cycle_groups.keys()).has_size(0)

def _test_no_cycles_diamond(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_no_cycles_diamond_impl)

# buildifier: disable=unused-variable
def _test_self_loop_impl(env, target):
    lock_model_data = {
        "packages": {
            "a@1.0": _make_pkg("a", "1.0", [_make_file("a-1.0.tar.gz")], deps = [_make_dep("a", "1.0")]),
        },
        "pins": {
            "a": "a@1.0",
        },
    }

    res = resolve(lock_model_data)

    pkg_a = res.packages["a@1.0"]
    env.expect.that_bool(pkg_a.get("cycle_group") == None).equals(True)
    env.expect.that_collection(res.cycle_groups.keys()).has_size(0)

def _test_self_loop(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_self_loop_impl)

# buildifier: disable=unused-variable
def _test_unpinned_cycle_still_emitted_impl(env, target):
    lock_model_data = {
        "packages": {
            "a@1.0": _make_pkg("a", "1.0", [_make_file("a-1.0.tar.gz")]),
            "x@1.0": _make_pkg("x", "1.0", [_make_file("x-1.0.tar.gz")], deps = [_make_dep("y", "1.0")]),
            "y@1.0": _make_pkg("y", "1.0", [_make_file("y-1.0.tar.gz")], deps = [_make_dep("z", "1.0")]),
            "z@1.0": _make_pkg("z", "1.0", [_make_file("z-1.0.tar.gz")], deps = [_make_dep("x", "1.0")]),
        },
        "pins": {
            "a": "a@1.0",
        },
    }

    res = resolve(lock_model_data)

    env.expect.that_collection(res.packages.keys()).contains("a@1.0")
    env.expect.that_collection(res.packages.keys()).contains_at_least(["x@1.0", "y@1.0", "z@1.0"])

    env.expect.that_collection(res.cycle_groups.keys()).has_size(1)

    for pkg_key, pkg in res.packages.items():
        if pkg_key in ["x@1.0", "y@1.0", "z@1.0"]:
            env.expect.that_bool(pkg.get("cycle_group") != None).equals(True)
        else:
            env.expect.that_bool(pkg.get("cycle_group") == None).equals(True)

def _test_unpinned_cycle_still_emitted(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_unpinned_cycle_still_emitted_impl)

# buildifier: disable=unused-variable
def _test_partially_pinned_cycle_impl(env, target):
    lock_model_data = {
        "packages": {
            "a@1.0": _make_pkg("a", "1.0", [_make_file("a-1.0.tar.gz")], deps = [_make_dep("b", "1.0")]),
            "b@1.0": _make_pkg("b", "1.0", [_make_file("b-1.0.tar.gz")], deps = [_make_dep("c", "1.0")]),
            "c@1.0": _make_pkg("c", "1.0", [_make_file("c-1.0.tar.gz")], deps = [_make_dep("d", "1.0")]),
            "d@1.0": _make_pkg("d", "1.0", [_make_file("d-1.0.tar.gz")], deps = [_make_dep("a", "1.0")]),
        },
        "pins": {
            "a": "a@1.0",
        },
    }

    res = resolve(lock_model_data)

    pkg_a = res.packages["a@1.0"]
    group = pkg_a["cycle_group"]
    env.expect.that_bool(group != None).equals(True)

    for member in ["b@1.0", "c@1.0", "d@1.0"]:
        pkg = res.packages[member]
        env.expect.that_str(pkg["cycle_group"]).equals(group)

    env.expect.that_collection(res.cycle_groups[group]).has_size(4)

def _test_partially_pinned_cycle(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_partially_pinned_cycle_impl)

# buildifier: disable=unused-variable
def _test_version_isolation_impl(env, target):
    lock_model_data = {
        "packages": {
            "foo@1.0": _make_pkg("foo", "1.0", [_make_file("foo-1.0.tar.gz")], deps = [_make_dep("bar", "1.0")]),
            "bar@1.0": _make_pkg("bar", "1.0", [_make_file("bar-1.0.tar.gz")], deps = [_make_dep("foo", "1.0")]),
            "foo@2.0": _make_pkg("foo", "2.0", [_make_file("foo-2.0.tar.gz")], deps = [_make_dep("baz", "1.0")]),
            "baz@1.0": _make_pkg("baz", "1.0", [_make_file("baz-1.0.tar.gz")]),
        },
        "pins": {
            "foo": "foo@1.0",  # In Starlark pins might be simple or dictionary, let's see how we handle multiple versions.
            # The python test had pins = {"foo": {"": "foo@1.0", "v2": "foo@2.0"}}
            # Let's see if we can just pin both as separate keys if needed, or if resolve supports multiple versions of same pin name.
            # In Starlark `res.pins` keys are package names.
            # Let's try to pin both versions.
        },
    }

    # Wait, how does Starlark resolve handle pins dictionary?
    # Let's check test_create_transitive_aliases_with_extras_impl
    # "pins": {"selenium": "selenium@1.0"}
    # Let's look at python test_version_isolation again.
    # pins = {canonicalize_name("foo"): {"": PackageKey.from_parts(...), "v2": PackageKey.from_parts(...)}}
    # In Starlark lock_model_data pins can be dictionary of package_name -> version_key OR package_name -> {extra -> version_key}
    # Let's try to simulate this.
    lock_model_data = {
        "packages": {
            "foo@1.0": _make_pkg("foo", "1.0", [_make_file("foo-1.0.tar.gz")], deps = [_make_dep("bar", "1.0")]),
            "bar@1.0": _make_pkg("bar", "1.0", [_make_file("bar-1.0.tar.gz")], deps = [_make_dep("foo", "1.0")]),
            "foo@2.0": _make_pkg("foo", "2.0", [_make_file("foo-2.0.tar.gz")], deps = [_make_dep("baz", "1.0")]),
            "baz@1.0": _make_pkg("baz", "1.0", [_make_file("baz-1.0.tar.gz")]),
        },
        "pins": {
            "foo": [
                {"target": "foo@1.0"},
                {"target": "foo@2.0", "variant": "v2"},
            ],
        },
    }

    res = resolve(lock_model_data)

    pkg_foo1 = res.packages["foo@1.0"]
    group = pkg_foo1["cycle_group"]
    env.expect.that_bool(group != None).equals(True)

    env.expect.that_str(res.packages["bar@1.0"]["cycle_group"]).equals(group)

    pkg_foo2 = res.packages["foo@2.0"]
    env.expect.that_bool(pkg_foo2.get("cycle_group") == None).equals(True)

    env.expect.that_bool(res.packages["baz@1.0"].get("cycle_group") == None).equals(True)

def _test_version_isolation(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_version_isolation_impl)

# buildifier: disable=unused-variable
def _test_cross_platform_marker_cycle_impl(env, target):
    lock_model_data = {
        "packages": {
            "a@1.0": _make_pkg(
                "a",
                "1.0",
                [_make_file("a-1.0.tar.gz")],
                deps = [_make_dep("b", "1.0", marker = "sys_platform == 'linux'")],
            ),
            "b@1.0": _make_pkg(
                "b",
                "1.0",
                [_make_file("b-1.0.tar.gz")],
                deps = [_make_dep("a", "1.0", marker = "sys_platform == 'win32'")],
            ),
        },
        "pins": {
            "a": "a@1.0",
            "b": "b@1.0",
        },
    }

    res = resolve(lock_model_data)

    pkg_a = res.packages["a@1.0"]
    group = pkg_a["cycle_group"]
    env.expect.that_bool(group != None).equals(True)

    env.expect.that_str(res.packages["b@1.0"]["cycle_group"]).equals(group)

def _test_cross_platform_marker_cycle(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_cross_platform_marker_cycle_impl)

# buildifier: disable=unused-variable
def _test_extras_basic_impl(env, target):
    lock_model_data = {
        "packages": {
            "foo[test]@1.0": _make_pkg(
                "foo[test]",
                "1.0",
                [_make_file("foo-1.0.tar.gz")],
                deps = [
                    _make_dep("depA", "1.0"),
                    _make_dep("depB", "1.0", marker = "extra == 'test'"),
                ],
            ),
            "depA@1.0": _make_pkg("depA", "1.0", [_make_file("depA-1.0.tar.gz")]),
            "depB@1.0": _make_pkg("depB", "1.0", [_make_file("depB-1.0.tar.gz")]),
        },
        "pins": {
            "foo[test]": "foo[test]@1.0",
        },
    }

    res = resolve(lock_model_data)
    pkg = res.packages["foo[test]@1.0"]

    env.expect.that_collection(pkg["marker_dependencies"]).has_size(2)
    keys = [md["key"] for md in pkg["marker_dependencies"]]
    env.expect.that_collection(keys).contains("depA@1.0")
    env.expect.that_collection(keys).contains("depB@1.0")

def _test_extras_basic(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_extras_basic_impl)

# buildifier: disable=unused-variable
def _test_extras_with_env_markers_impl(env, target):
    lock_model_data = {
        "packages": {
            "foo[test]@1.0": _make_pkg(
                "foo[test]",
                "1.0",
                [_make_file("foo-1.0.tar.gz")],
                deps = [
                    _make_dep("depC", "1.0", marker = "extra == 'test' and sys_platform == 'linux'"),
                ],
            ),
            "depC@1.0": _make_pkg("depC", "1.0", [_make_file("depC-1.0.tar.gz")]),
        },
        "pins": {
            "foo[test]": "foo[test]@1.0",
        },
    }

    res = resolve(lock_model_data)
    pkg = res.packages["foo[test]@1.0"]

    env.expect.that_collection(pkg["marker_dependencies"]).has_size(1)
    md = pkg["marker_dependencies"][0]
    env.expect.that_str(md["key"]).equals("depC@1.0")
    env.expect.that_str(md["marker"]).contains("sys_platform")
    env.expect.that_str(md["marker"]).contains("extra == 'test'")

def _test_extras_with_env_markers(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_extras_with_env_markers_impl)

# buildifier: disable=unused-variable
def _test_extras_no_extras_impl(env, target):
    lock_model_data = {
        "packages": {
            "foo@1.0": _make_pkg(
                "foo",
                "1.0",
                [_make_file("foo-1.0.tar.gz")],
                deps = [_make_dep("depA", "1.0")],
            ),
            "depA@1.0": _make_pkg("depA", "1.0", [_make_file("depA-1.0.tar.gz")]),
        },
        "pins": {
            "foo": "foo@1.0",
        },
    }

    res = resolve(lock_model_data)
    pkg = res.packages["foo@1.0"]

    env.expect.that_collection(pkg["marker_dependencies"]).has_size(1)
    env.expect.that_str(pkg["marker_dependencies"][0]["key"]).equals("depA@1.0")
    env.expect.that_bool(pkg["marker_dependencies"][0].get("marker") == "").equals(True)  # Starlark uses empty string for no marker?
    # Let's check _make_dep default marker is ""
    # In Starlark `resolve`, if marker is empty it might be omitted or empty string.
    # Let's check test_unconditional_and_conditional_deps_impl
    # "unconditional = [md for md in pkg["marker_dependencies"] if not md["marker"]]"
    # So it might be empty or None.

def _test_extras_no_extras(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_extras_no_extras_impl)

# buildifier: disable=unused-variable
def _test_extras_multiple_impl(env, target):
    deps = [
        _make_dep("depA", "1.0"),
        _make_dep("pytest", "7.0", marker = "extra == 'test'"),
        _make_dep("black", "22.0", marker = "extra == 'dev'"),
    ]

    lock_model_data = {
        "packages": {
            "foo[test]@1.0": _make_pkg("foo[test]", "1.0", [_make_file("foo-1.0.tar.gz")], deps = deps),
            "foo[dev]@1.0": _make_pkg("foo[dev]", "1.0", [_make_file("foo-1.0.tar.gz")], deps = deps),
            "depA@1.0": _make_pkg("depA", "1.0", [_make_file("depA-1.0.tar.gz")]),
            "pytest@7.0": _make_pkg("pytest", "7.0", [_make_file("pytest-7.0.tar.gz")]),
            "black@22.0": _make_pkg("black", "22.0", [_make_file("black-22.0.tar.gz")]),
        },
        "pins": {
            "foo": [
                {"target": "foo[test]@1.0", "variant": "test"},
                {"target": "foo[dev]@1.0", "variant": "dev"},
            ],
        },
    }

    res = resolve(lock_model_data)

    for pkg_key in ["foo[test]@1.0", "foo[dev]@1.0"]:
        pkg = res.packages[pkg_key]
        env.expect.that_collection(pkg["marker_dependencies"]).has_size(3)

        test_markers = {md["key"]: md.get("marker", "") for md in pkg["marker_dependencies"]}

        env.expect.that_str(test_markers.get("depA@1.0", "missing")).equals("")
        env.expect.that_str(test_markers.get("pytest@7.0", "missing")).equals("extra == 'test'")
        env.expect.that_str(test_markers.get("black@22.0", "missing")).equals("extra == 'dev'")

def _test_extras_multiple(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_extras_multiple_impl)

# buildifier: disable=unused-variable
def _test_single_package_single_env_impl(env, target):
    lock_model_data = {
        "packages": {
            "foo@1.0": _make_pkg("foo", "1.0", [_make_file("foo-1.0-cp310-cp310-manylinux_2_17_x86_64.whl")]),
        },
        "pins": {
            "foo": "foo@1.0",
        },
    }
    res = resolve(lock_model_data)
    pkg = res.packages["foo@1.0"]

    env.expect.that_collection(pkg["wheel_candidates"]).has_size(1)
    env.expect.that_str(pkg["wheel_candidates"][0]["filename"]).equals("foo-1.0-cp310-cp310-manylinux_2_17_x86_64.whl")

def _test_single_package_single_env(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_single_package_single_env_impl)

# buildifier: disable=unused-variable
def _test_wheel_candidates_include_all_wheels_impl(env, target):
    lock_model_data = {
        "packages": {
            "foo@1.0": _make_pkg(
                "foo",
                "1.0",
                [
                    _make_file("foo-1.0-cp310-cp310-manylinux2014_x86_64.whl"),
                    _make_file("foo-1.0-cp310-cp310-manylinux_2_17_x86_64.whl"),
                ],
            ),
        },
        "pins": {
            "foo": "foo@1.0",
        },
    }
    res = resolve(lock_model_data)
    pkg = res.packages["foo@1.0"]

    env.expect.that_collection(pkg["wheel_candidates"]).has_size(2)
    filenames = [c["filename"] for c in pkg["wheel_candidates"]]
    env.expect.that_collection(filenames).contains("foo-1.0-cp310-cp310-manylinux2014_x86_64.whl")
    env.expect.that_collection(filenames).contains("foo-1.0-cp310-cp310-manylinux_2_17_x86_64.whl")

def _test_wheel_candidates_include_all_wheels(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_wheel_candidates_include_all_wheels_impl)

# buildifier: disable=unused-variable
def _test_wheel_candidates_with_build_tags_impl(env, target):
    lock_model_data = {
        "packages": {
            "foo@1.0": _make_pkg(
                "foo",
                "1.0",
                [
                    _make_file("foo-1.0-1-cp310-cp310-manylinux_2_17_x86_64.whl"),
                    _make_file("foo-1.0-2-cp310-cp310-manylinux_2_17_x86_64.whl"),
                    _make_file("foo-1.0-cp310-cp310-manylinux_2_17_x86_64.whl"),
                ],
            ),
        },
        "pins": {
            "foo": "foo@1.0",
        },
    }
    res = resolve(lock_model_data)
    pkg = res.packages["foo@1.0"]

    env.expect.that_collection(pkg["wheel_candidates"]).has_size(3)
    filenames = [c["filename"] for c in pkg["wheel_candidates"]]
    env.expect.that_collection(filenames).contains("foo-1.0-2-cp310-cp310-manylinux_2_17_x86_64.whl")

def _test_wheel_candidates_with_build_tags(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_wheel_candidates_with_build_tags_impl)

# buildifier: disable=unused-variable
def _test_wheel_preferred_over_sdist_impl(env, target):
    lock_model_data = {
        "packages": {
            "foo@1.0": _make_pkg(
                "foo",
                "1.0",
                [
                    _make_file("foo-1.0-cp310-cp310-manylinux_2_17_x86_64.whl"),
                    _make_file("foo-1.0.tar.gz"),
                ],
            ),
        },
        "pins": {
            "foo": "foo@1.0",
        },
    }
    res = resolve(lock_model_data)
    pkg = res.packages["foo@1.0"]

    env.expect.that_collection(pkg["wheel_candidates"]).has_size(1)
    env.expect.that_str(pkg["wheel_candidates"][0]["filename"]).equals("foo-1.0-cp310-cp310-manylinux_2_17_x86_64.whl")

def _test_wheel_preferred_over_sdist(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_wheel_preferred_over_sdist_impl)

# buildifier: disable=unused-variable
def _test_all_wheels_become_candidates_impl(env, target):
    lock_model_data = {
        "packages": {
            "foo@1.0": _make_pkg(
                "foo",
                "1.0",
                [
                    _make_file("foo-1.0-cp310-cp310-macosx_10_9_x86_64.whl"),
                    _make_file("foo-1.0.tar.gz"),
                ],
            ),
        },
        "pins": {
            "foo": "foo@1.0",
        },
    }
    res = resolve(lock_model_data)
    pkg = res.packages["foo@1.0"]

    env.expect.that_collection(pkg["wheel_candidates"]).has_size(1)
    env.expect.that_str(pkg["wheel_candidates"][0]["filename"]).equals("foo-1.0-cp310-cp310-macosx_10_9_x86_64.whl")

def _test_all_wheels_become_candidates(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_all_wheels_become_candidates_impl)

# buildifier: disable=unused-variable
def _test_wheel_only_no_sdist_impl(env, target):
    lock_model_data = {
        "packages": {
            "foo@1.0": _make_pkg(
                "foo",
                "1.0",
                [_make_file("foo-1.0-cp310-cp310-macosx_10_9_x86_64.whl")],
            ),
        },
        "pins": {
            "foo": "foo@1.0",
        },
    }
    res = resolve(lock_model_data)
    pkg = res.packages["foo@1.0"]

    env.expect.that_collection(pkg["wheel_candidates"]).has_size(1)
    env.expect.that_bool(pkg["sdist_file"] == None).equals(True)

def _test_wheel_only_no_sdist(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_wheel_only_no_sdist_impl)

# buildifier: disable=unused-variable
def _test_pure_python_wheel_is_candidate_impl(env, target):
    lock_model_data = {
        "packages": {
            "foo@1.0": _make_pkg(
                "foo",
                "1.0",
                [_make_file("foo-1.0-py3-none-any.whl")],
            ),
        },
        "pins": {
            "foo": "foo@1.0",
        },
    }
    res = resolve(lock_model_data)
    pkg = res.packages["foo@1.0"]

    env.expect.that_collection(pkg["wheel_candidates"]).has_size(1)
    env.expect.that_str(pkg["wheel_candidates"][0]["filename"]).equals("foo-1.0-py3-none-any.whl")

def _test_pure_python_wheel_is_candidate(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_pure_python_wheel_is_candidate_impl)

# buildifier: disable=unused-variable
def _test_multi_platform_wheels_all_candidates_impl(env, target):
    lock_model_data = {
        "packages": {
            "foo@1.0": _make_pkg(
                "foo",
                "1.0",
                [
                    _make_file("foo-1.0-cp310-cp310-manylinux_2_17_x86_64.whl"),
                    _make_file("foo-1.0-cp310-cp310-macosx_10_9_x86_64.whl"),
                ],
            ),
        },
        "pins": {
            "foo": "foo@1.0",
        },
    }
    res = resolve(lock_model_data)
    pkg = res.packages["foo@1.0"]

    env.expect.that_collection(pkg["wheel_candidates"]).has_size(2)
    filenames = [c["filename"] for c in pkg["wheel_candidates"]]
    env.expect.that_collection(filenames).contains("foo-1.0-cp310-cp310-manylinux_2_17_x86_64.whl")
    env.expect.that_collection(filenames).contains("foo-1.0-cp310-cp310-macosx_10_9_x86_64.whl")

def _test_multi_platform_wheels_all_candidates(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_multi_platform_wheels_all_candidates_impl)

# buildifier: disable=unused-variable
def _test_unconditional_and_conditional_deps_impl(env, target):
    lock_model_data = {
        "packages": {
            "foo@1.0": _make_pkg(
                "foo",
                "1.0",
                [_make_file("foo-1.0.tar.gz")],
                deps = [
                    _make_dep("depA", "1.0"),
                    _make_dep("depB", "1.0", marker = "sys_platform == 'linux'"),
                ],
            ),
            "depA@1.0": _make_pkg("depA", "1.0", [_make_file("depA-1.0.tar.gz")]),
            "depB@1.0": _make_pkg("depB", "1.0", [_make_file("depB-1.0.tar.gz")]),
        },
        "pins": {
            "foo": "foo@1.0",
        },
    }
    res = resolve(lock_model_data)
    pkg = res.packages["foo@1.0"]

    env.expect.that_collection(pkg["marker_dependencies"]).has_size(2)

    unconditional = [md for md in pkg["marker_dependencies"] if not md["marker"]]
    conditional = [md for md in pkg["marker_dependencies"] if md["marker"]]

    env.expect.that_collection(unconditional).has_size(1)
    env.expect.that_str(unconditional[0]["key"]).equals("depA@1.0")

    env.expect.that_collection(conditional).has_size(1)
    env.expect.that_str(conditional[0]["key"]).equals("depB@1.0")
    env.expect.that_str(conditional[0]["marker"]).contains("sys_platform")

def _test_unconditional_and_conditional_deps(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_unconditional_and_conditional_deps_impl)

# buildifier: disable=unused-variable
def _test_marker_preserved_impl(env, target):
    lock_model_data = {
        "packages": {
            "foo@1.0": _make_pkg(
                "foo",
                "1.0",
                [_make_file("foo-1.0.tar.gz")],
                deps = [_make_dep("depA", "1.0", marker = "sys_platform == 'linux'")],
            ),
            "depA@1.0": _make_pkg("depA", "1.0", [_make_file("depA-1.0.tar.gz")]),
        },
        "pins": {
            "foo": "foo@1.0",
        },
    }
    res = resolve(lock_model_data)
    pkg = res.packages["foo@1.0"]

    env.expect.that_collection(pkg["marker_dependencies"]).has_size(1)
    env.expect.that_str(pkg["marker_dependencies"][0]["key"]).equals("depA@1.0")
    env.expect.that_str(pkg["marker_dependencies"][0]["marker"]).contains("sys_platform")

def _test_marker_preserved(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_marker_preserved_impl)

# buildifier: disable=unused-variable
def _test_ignore_dependencies_impl(env, target):
    lock_model_data = {
        "packages": {
            "foo@1.0": _make_pkg("foo", "1.0", [_make_file("foo-1.0.tar.gz")], deps = [_make_dep("depA", "1.0")]),
            "depA@1.0": _make_pkg("depA", "1.0", [_make_file("depA-1.0.tar.gz")]),
        },
        "pins": {
            "foo": "foo@1.0",
        },
    }

    annotations_data = {
        "foo": {
            "ignore_dependencies": ["depA"],
        },
    }

    res = resolve(lock_model_data, annotations_data = annotations_data)
    pkg = res.packages["foo@1.0"]

    env.expect.that_collection(pkg["marker_dependencies"]).has_size(0)

def _test_ignore_dependencies(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_ignore_dependencies_impl)

# buildifier: disable=unused-variable
def _test_multi_version_dep_resolution_impl(env, target):
    lock_model_data = {
        "packages": {
            "foo@1.0": _make_pkg(
                "foo",
                "1.0",
                [_make_file("foo-1.0.tar.gz")],
                deps = [
                    _make_dep("depA", "1.0", marker = "sys_platform == 'linux'"),
                    _make_dep("depA", "2.0", marker = "sys_platform == 'darwin'"),
                ],
            ),
            "depA@1.0": _make_pkg("depA", "1.0", [_make_file("depA-1.0.tar.gz")]),
            "depA@2.0": _make_pkg("depA", "2.0", [_make_file("depA-2.0.tar.gz")]),
        },
        "pins": {
            "foo": "foo@1.0",
        },
    }
    res = resolve(lock_model_data)
    pkg = res.packages["foo@1.0"]

    env.expect.that_collection(pkg["marker_dependencies"]).has_size(2)
    keys = [md["key"] for md in pkg["marker_dependencies"]]
    env.expect.that_collection(keys).contains("depA@1.0")
    env.expect.that_collection(keys).contains("depA@2.0")

def _test_multi_version_dep_resolution(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_multi_version_dep_resolution_impl)

# buildifier: disable=unused-variable
def _test_extra_build_tools_impl(env, target):
    lock_model_data = {
        "packages": {
            "foo@1.0": _make_pkg("foo", "1.0", [_make_file("foo-1.0.tar.gz")]),
            "setuptools@60.0": _make_pkg("setuptools", "60.0", [_make_file("setuptools-60.0.tar.gz")]),
        },
        "pins": {
            "foo": "foo@1.0",
        },
    }

    res = resolve(lock_model_data, annotations_data = {"*": {"extra_build_tools": ["setuptools@60.0"]}})
    pkg = res.packages["foo@1.0"]

    env.expect.that_collection(pkg["extra_build_tools"]).has_size(1)
    env.expect.that_str(pkg["extra_build_tools"][0]).equals("setuptools@60.0")

def _test_extra_build_tools(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_extra_build_tools_impl)

# buildifier: disable=unused-variable
def _test_build_deps_not_duplicated_impl(env, target):
    lock_model_data = {
        "packages": {
            "foo@1.0": _make_pkg(
                "foo",
                "1.0",
                [_make_file("foo-1.0.tar.gz")],
                deps = [_make_dep("setuptools", "60.0")],
            ),
            "setuptools@60.0": _make_pkg("setuptools", "60.0", [_make_file("setuptools-60.0.tar.gz")]),
        },
        "pins": {
            "foo": "foo@1.0",
        },
    }

    res = resolve(lock_model_data, annotations_data = {"*": {"extra_build_tools": ["setuptools@60.0"]}})
    pkg = res.packages["foo@1.0"]

    env.expect.that_collection(pkg["extra_build_tools"]).has_size(0)

def _test_build_deps_not_duplicated(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_build_deps_not_duplicated_impl)

# buildifier: disable=unused-variable
def _test_local_wheel_override_impl(env, target):
    lock_model_data = {
        "packages": {
            "foo@1.0": _make_pkg("foo", "1.0", [_make_file("foo-1.0-cp310-cp310-manylinux_2_17_x86_64.whl")]),
        },
        "pins": {"foo": "foo@1.0"},
    }
    local_wheels = {"foo-1.0-cp310-cp310-manylinux_2_17_x86_64.whl": "@//path:wheel"}

    res = resolve(lock_model_data, local_wheels = local_wheels)
    pkg = res.packages["foo@1.0"]

    env.expect.that_collection(pkg["wheel_candidates"]).has_size(1)
    env.expect.that_str(pkg["wheel_candidates"][0]["file_reference"]["label"]).equals("@//path:wheel")

def _test_local_wheel_override(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_local_wheel_override_impl)

# buildifier: disable=unused-variable
def _test_always_build_annotation_impl(env, target):
    lock_model_data = {
        "packages": {
            "foo@1.0": _make_pkg(
                "foo",
                "1.0",
                [
                    _make_file("foo-1.0-cp310-cp310-manylinux_2_17_x86_64.whl"),
                    _make_file("foo-1.0.tar.gz"),
                ],
            ),
        },
        "pins": {"foo": "foo@1.0"},
    }
    annotations_data = {
        "foo": {
            "build_mode": "always",
        },
    }

    res = resolve(lock_model_data, annotations_data = annotations_data)
    pkg = res.packages["foo@1.0"]

    env.expect.that_bool(pkg["sdist_file"] != None).equals(True)
    env.expect.that_str(pkg["sdist_file"]["key"]).contains("foo-1.0.tar.gz")

    # build_mode = "always" should clear wheel_candidates so the renderer uses
    # the sdist target directly instead of preferring PyPI wheels.
    env.expect.that_collection(pkg["wheel_candidates"]).has_size(0)

def _test_always_build_annotation(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_always_build_annotation_impl)

# buildifier: disable=unused-variable
def _test_build_target_override_impl(env, target):
    lock_model_data = {
        "packages": {
            "foo@1.0": _make_pkg("foo", "1.0", [
                _make_file("foo-1.0-cp310-cp310-manylinux_2_17_x86_64.whl"),
                _make_file("foo-1.0.tar.gz"),
            ]),
        },
        "pins": {"foo": "foo@1.0"},
    }
    annotations_data = {
        "foo": {
            "build_target": "@//custom:build",
        },
    }

    res = resolve(lock_model_data, annotations_data = annotations_data)
    pkg = res.packages["foo@1.0"]

    env.expect.that_str(pkg["build_target"]).equals("@//custom:build")

    # build_target should clear wheel_candidates so the renderer aliases
    # directly to the build_target instead of preferring PyPI wheels.
    env.expect.that_collection(pkg["wheel_candidates"]).has_size(0)

def _test_build_target_override(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_build_target_override_impl)

# buildifier: disable=unused-variable
def _test_always_build_and_build_target_omit_wheel_remote_files_impl(env, target):
    """build_mode = "always" and build_target omit wheels from remote_files while keeping sdists."""
    lock_model_data = {
        "packages": {
            "foo@1.0": _make_pkg("foo", "1.0", [
                _make_file("foo-1.0-cp310-cp310-manylinux_2_17_x86_64.whl", sha256 = "aaaa1111"),
                _make_file("foo-1.0-cp312-cp312-macosx_11_0_arm64.whl", sha256 = "aaaa2222"),
                _make_file("foo-1.0.tar.gz", sha256 = "aaaa3333"),
            ]),
            "bar@1.0": _make_pkg("bar", "1.0", [
                _make_file("bar-1.0-cp310-cp310-manylinux_2_17_x86_64.whl", sha256 = "bbbb1111"),
                _make_file("bar-1.0.tar.gz", sha256 = "bbbb2222"),
            ]),
            "baz@1.0": _make_pkg("baz", "1.0", [
                _make_file("baz-1.0-cp310-cp310-manylinux_2_17_x86_64.whl", sha256 = "cccc1111"),
            ]),
            "plain@1.0": _make_pkg("plain", "1.0", [
                _make_file("plain-1.0-py3-none-any.whl", sha256 = "dddd1111"),
                _make_file("plain-1.0.tar.gz", sha256 = "dddd2222"),
            ]),
        },
        "pins": {
            "foo": "foo@1.0",
            "bar": "bar@1.0",
            "baz": "baz@1.0",
            "plain": "plain@1.0",
        },
    }
    annotations_data = {
        "foo": {"build_mode": "always"},
        "bar": {"build_target": "@//custom:bar"},
        "baz": {"build_target": "@//custom:baz"},
    }

    res = resolve(lock_model_data, annotations_data = annotations_data)

    env.expect.that_collection(res.packages["foo@1.0"]["wheel_candidates"]).has_size(0)
    env.expect.that_collection(res.packages["bar@1.0"]["wheel_candidates"]).has_size(0)
    env.expect.that_collection(res.packages["baz@1.0"]["wheel_candidates"]).has_size(0)
    env.expect.that_collection(res.remote_files.keys()).contains_exactly([
        "bar-1.0.tar.gz/bbbb2222",
        "foo-1.0.tar.gz/aaaa3333",
        "plain-1.0-py3-none-any.whl/dddd1111",
        "plain-1.0.tar.gz/dddd2222",
    ])

def _test_always_build_and_build_target_omit_wheel_remote_files(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(
        name = name,
        target = name + "_subject",
        impl = _test_always_build_and_build_target_omit_wheel_remote_files_impl,
    )

# buildifier: disable=unused-variable
def _test_install_exclude_globs_impl(env, target):
    lock_model_data = {
        "packages": {
            "foo@1.0": _make_pkg("foo", "1.0", [_make_file("foo-1.0.tar.gz")]),
        },
        "pins": {"foo": "foo@1.0"},
    }
    annotations_data = {
        "foo": {
            "install_exclude_globs": ["tests/**"],
        },
    }

    res = resolve(lock_model_data, annotations_data = annotations_data)
    pkg = res.packages["foo@1.0"]

    env.expect.that_collection(pkg["install_exclude_globs"]).contains("tests/**")

def _test_install_exclude_globs(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_install_exclude_globs_impl)

# buildifier: disable=unused-variable
def _test_pre_post_install_patches_impl(env, target):
    lock_model_data = {
        "packages": {
            "foo@1.0": _make_pkg("foo", "1.0", [_make_file("foo-1.0.tar.gz")]),
        },
        "pins": {"foo": "foo@1.0"},
    }
    annotations_data = {
        "foo": {
            "pre_build_patches": ["@//:pre.patch"],
        },
    }
    wheel_rules = [
        {
            "package": "foo",
            "match": "*",
            "patches": ["@//:post.patch"],
        },
    ]

    res = resolve(lock_model_data, annotations_data = annotations_data, wheel_rules = wheel_rules)
    pkg = res.packages["foo@1.0"]

    env.expect.that_collection(pkg["pre_build_patches"]).contains_exactly(["@//:pre.patch"])
    env.expect.that_collection(pkg["sdist_wheel_mods"]["patches"]).contains_exactly([
        {"match": "*", "patch": "@//:post.patch"},
    ])

def _test_pre_post_install_patches(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_pre_post_install_patches_impl)

# buildifier: disable=unused-variable
def _test_multi_tag_wheel_candidates_impl(env, target):
    lock_model_data = {
        "packages": {
            "numpy@1.26.4": _make_pkg(
                "numpy",
                "1.26.4",
                [_make_file("numpy-1.26.4-cp310.cp311-cp310.cp311-manylinux_2_17_x86_64.manylinux2014_x86_64.whl")],
            ),
        },
        "pins": {"numpy": "numpy@1.26.4"},
    }

    res = resolve(lock_model_data)
    pkg = res.packages["numpy@1.26.4"]

    env.expect.that_collection(pkg["wheel_candidates"]).has_size(1)

def _test_multi_tag_wheel_candidates(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_multi_tag_wheel_candidates_impl)

# buildifier: disable=unused-variable
def _test_sdist_only_package_impl(env, target):
    lock_model_data = {
        "packages": {
            "mylib@1.0": _make_pkg("mylib", "1.0", [_make_file("mylib-1.0.tar.gz")]),
        },
        "pins": {"mylib": "mylib@1.0"},
    }

    res = resolve(lock_model_data)
    pkg = res.packages["mylib@1.0"]

    env.expect.that_collection(pkg["wheel_candidates"]).has_size(0)
    env.expect.that_bool(pkg["sdist_file"] != None).equals(True)

def _test_sdist_only_package(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_sdist_only_package_impl)

def _test_no_files_raises_error_impl(env, target):
    env.expect.that_target(target).failures().contains_predicate(
        matching.contains("has no compatible wheels and no sdist found"),
    )

def _test_no_files_raises_error(name):
    lock_model_data = {
        "packages": {
            "mylib@1.0": _make_pkg("mylib", "1.0", []),
        },
        "pins": {"mylib": "mylib@1.0"},
    }

    util.helper_target(
        _resolve_failure_subject,
        name = name + "_subject",
        lock_model_data = json.encode(lock_model_data),
    )

    analysis_test(
        name = name,
        target = name + "_subject",
        impl = _test_no_files_raises_error_impl,
        expect_failure = True,
    )

def _test_build_mode_always_without_sdist_raises_error_impl(env, target):
    env.expect.that_target(target).failures().contains_predicate(
        matching.contains("has build_mode = \"always\" but no sdist to build from"),
    )

def _test_build_mode_always_without_sdist_raises_error(name):
    lock_model_data = {
        "packages": {
            "foo@1.0": _make_pkg("foo", "1.0", [_make_file("foo-1.0-py3-none-any.whl")]),
        },
        "pins": {"foo": "foo@1.0"},
    }

    util.helper_target(
        _resolve_failure_subject,
        name = name + "_subject",
        lock_model_data = json.encode(lock_model_data),
        annotations_data = json.encode({"foo": {"build_mode": "always"}}),
    )

    analysis_test(
        name = name,
        target = name + "_subject",
        impl = _test_build_mode_always_without_sdist_raises_error_impl,
        expect_failure = True,
    )

# buildifier: disable=unused-variable
def _test_empty_lock_impl(env, target):
    lock_model_data = {
        "packages": {},
        "pins": {},
    }
    res = resolve(lock_model_data)
    env.expect.that_collection(res.packages.keys()).has_size(0)
    env.expect.that_collection(res.pins.keys()).has_size(0)

def _test_empty_lock(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_empty_lock_impl)

def _test_duplicate_wheel_filename_raises_error_impl(env, target):
    env.expect.that_target(target).failures().contains_predicate(
        matching.contains("has multiple distinct files named"),
    )

def _test_duplicate_wheel_filename_raises_error(name):
    lock_model_data = {
        "packages": {
            "foo@1.0": _make_pkg(
                "foo",
                "1.0",
                [
                    _make_file("foo-1.0-py3-none-any.whl", sha256 = "aaaa"),
                    _make_file("foo-1.0-py3-none-any.whl", sha256 = "bbbb"),
                ],
            ),
        },
        "pins": {"foo": "foo@1.0"},
    }

    util.helper_target(
        _resolve_failure_subject,
        name = name + "_subject",
        lock_model_data = json.encode(lock_model_data),
    )

    analysis_test(
        name = name,
        target = name + "_subject",
        impl = _test_duplicate_wheel_filename_raises_error_impl,
        expect_failure = True,
    )

# buildifier: disable=unused-variable
def _test_duplicate_wheel_filename_same_hash_ok_impl(env, target):
    lock_model_data = {
        "packages": {
            "foo@1.0": _make_pkg(
                "foo",
                "1.0",
                [
                    _make_file("foo-1.0-py3-none-any.whl", sha256 = "same_hash"),
                    _make_file("foo-1.0-py3-none-any.whl", sha256 = "same_hash"),
                ],
            ),
            "same-url@1.0": _make_pkg(
                "same-url",
                "1.0",
                [
                    {"name": "same_url-1.0-py3-none-any.whl", "sha256": "", "urls": ["https://a.example.com/same_url-1.0-py3-none-any.whl"]},
                    {"name": "same_url-1.0-py3-none-any.whl", "sha256": "", "urls": ["https://a.example.com/same_url-1.0-py3-none-any.whl"]},
                ],
            ),
            "same-index@1.0": _make_pkg(
                "same-index",
                "1.0",
                [
                    {"name": "same_index-1.0-py3-none-any.whl", "sha256": "", "index": "https://a.example.com/simple"},
                    {"name": "same_index-1.0-py3-none-any.whl", "sha256": "", "index": "https://a.example.com/simple"},
                ],
            ),
        },
        "pins": {
            "foo": "foo@1.0",
            "same-url": "same-url@1.0",
            "same-index": "same-index@1.0",
        },
    }

    res = resolve(lock_model_data)
    env.expect.that_collection(res.packages.keys()).contains_exactly(["foo@1.0", "same-url@1.0", "same-index@1.0"])

def _test_duplicate_wheel_filename_same_hash_ok(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_duplicate_wheel_filename_same_hash_ok_impl)

def _test_duplicate_unhashed_wheel_different_urls_fails_impl(env, target):
    env.expect.that_target(target).failures().contains_predicate(
        matching.contains("has multiple distinct files named"),
    )
    env.expect.that_target(target).failures().contains_predicate(
        matching.contains("(sha256 <none> vs <none>)"),
    )

def _test_duplicate_unhashed_wheel_different_urls_fails(name):
    lock_model_data = {
        "packages": {
            "foo@1.0": _make_pkg(
                "foo",
                "1.0",
                [
                    {"name": "foo-1.0-py3-none-any.whl", "sha256": "", "urls": ["https://a.example.com/foo-1.0-py3-none-any.whl"]},
                    {"name": "foo-1.0-py3-none-any.whl", "sha256": "", "urls": ["https://b.example.com/foo-1.0-py3-none-any.whl"]},
                ],
            ),
        },
        "pins": {"foo": "foo@1.0"},
    }
    util.helper_target(
        _resolve_failure_subject,
        name = name + "_subject",
        lock_model_data = json.encode(lock_model_data),
    )
    analysis_test(
        name = name,
        target = name + "_subject",
        impl = _test_duplicate_unhashed_wheel_different_urls_fails_impl,
        expect_failure = True,
    )

def _test_duplicate_unhashed_wheel_different_indexes_fails_impl(env, target):
    env.expect.that_target(target).failures().contains_predicate(
        matching.contains("has multiple distinct files named"),
    )
    env.expect.that_target(target).failures().contains_predicate(
        matching.contains("(sha256 <none> vs <none>)"),
    )

def _test_duplicate_unhashed_wheel_different_indexes_fails(name):
    lock_model_data = {
        "packages": {
            "foo@1.0": _make_pkg(
                "foo",
                "1.0",
                [
                    {"name": "foo-1.0-py3-none-any.whl", "sha256": "", "index": "https://a.example.com/simple"},
                    {"name": "foo-1.0-py3-none-any.whl", "sha256": "", "index": "https://b.example.com/simple"},
                ],
            ),
        },
        "pins": {"foo": "foo@1.0"},
    }
    util.helper_target(
        _resolve_failure_subject,
        name = name + "_subject",
        lock_model_data = json.encode(lock_model_data),
    )
    analysis_test(
        name = name,
        target = name + "_subject",
        impl = _test_duplicate_unhashed_wheel_different_indexes_fails_impl,
        expect_failure = True,
    )

def _test_duplicate_wheel_mixed_hash_shows_none_fails_impl(env, target):
    env.expect.that_target(target).failures().contains_predicate(
        matching.contains("(sha256 aaaa vs <none>)"),
    )

def _test_duplicate_wheel_mixed_hash_shows_none_fails(name):
    lock_model_data = {
        "packages": {
            "foo@1.0": _make_pkg(
                "foo",
                "1.0",
                [
                    _make_file("foo-1.0-py3-none-any.whl", sha256 = "aaaa"),
                    _make_file("foo-1.0-py3-none-any.whl", sha256 = ""),
                ],
            ),
        },
        "pins": {"foo": "foo@1.0"},
    }
    util.helper_target(
        _resolve_failure_subject,
        name = name + "_subject",
        lock_model_data = json.encode(lock_model_data),
    )
    analysis_test(
        name = name,
        target = name + "_subject",
        impl = _test_duplicate_wheel_mixed_hash_shows_none_fails_impl,
        expect_failure = True,
    )

def _test_pinned_package_not_in_packages_impl(env, target):
    env.expect.that_target(target).failures().contains_predicate(
        matching.contains("Missing package foo@1.0"),
    )

def _test_pinned_package_not_in_packages(name):
    lock_model_data = {
        "packages": {},
        "pins": {"foo": "foo@1.0"},
    }

    util.helper_target(
        _resolve_failure_subject,
        name = name + "_subject",
        lock_model_data = json.encode(lock_model_data),
    )

    analysis_test(
        name = name,
        target = name + "_subject",
        impl = _test_pinned_package_not_in_packages_impl,
        expect_failure = True,
    )

# buildifier: disable=unused-variable
def _test_build_mode_never_keeps_wheels_impl(env, target):
    lock_model_data = {
        "packages": {
            "foo@1.0": _make_pkg(
                "foo",
                "1.0",
                [
                    _make_file("foo-1.0-cp310-cp310-manylinux_2_17_x86_64.whl"),
                    _make_file("foo-1.0.tar.gz"),
                ],
            ),
        },
        "pins": {"foo": "foo@1.0"},
    }
    annotations_data = {"foo": {"build_mode": "never"}}

    res = resolve(lock_model_data, annotations_data = annotations_data)
    pkg = res.packages["foo@1.0"]

    # "never" is enforced when sdist repos are created; the resolver just records it.
    env.expect.that_str(pkg["build_mode"]).equals("never")
    env.expect.that_collection(pkg["wheel_candidates"]).has_size(1)

def _test_build_mode_never_keeps_wheels(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_build_mode_never_keeps_wheels_impl)

# buildifier: disable=unused-variable
def _test_wildcard_always_build_end_to_end_impl(env, target):
    lock_model_data = {
        "packages": {
            "foo@1.0": _make_pkg(
                "foo",
                "1.0",
                [
                    _make_file("foo-1.0-cp310-cp310-manylinux_2_17_x86_64.whl"),
                    _make_file("foo-1.0.tar.gz"),
                ],
            ),
        },
        "pins": {"foo": "foo@1.0"},
    }
    annotations_data = {
        "*": {
            "build_mode": "always",
        },
    }

    res = resolve(lock_model_data, annotations_data = annotations_data)
    pkg = res.packages["foo@1.0"]

    env.expect.that_collection(pkg["wheel_candidates"]).has_size(0)
    env.expect.that_bool(pkg["sdist_file"] != None).equals(True)
    env.expect.that_str(pkg["sdist_file"]["key"]).contains("foo-1.0.tar.gz")

def _test_wildcard_always_build_end_to_end(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_wildcard_always_build_end_to_end_impl)

# buildifier: disable=unused-variable
def _test_wildcard_with_specific_override_end_to_end_impl(env, target):
    lock_model_data = {
        "packages": {
            "foo@1.0": _make_pkg(
                "foo",
                "1.0",
                [
                    _make_file("foo-1.0-cp310-cp310-manylinux_2_17_x86_64.whl"),
                    _make_file("foo-1.0.tar.gz"),
                ],
            ),
            "bar@2.0": _make_pkg(
                "bar",
                "2.0",
                [
                    _make_file("bar-2.0-cp310-cp310-manylinux_2_17_x86_64.whl"),
                    _make_file("bar-2.0.tar.gz"),
                ],
            ),
        },
        "pins": {
            "foo": "foo@1.0",
            "bar": "bar@2.0",
        },
    }
    annotations_data = {
        "*": {"build_mode": "always"},
        "foo": {"build_mode": "auto"},
    }

    res = resolve(lock_model_data, annotations_data = annotations_data)

    foo_pkg = res.packages["foo@1.0"]
    bar_pkg = res.packages["bar@2.0"]

    env.expect.that_collection(foo_pkg["wheel_candidates"]).has_size(1)
    env.expect.that_str(foo_pkg["wheel_candidates"][0]["filename"]).equals("foo-1.0-cp310-cp310-manylinux_2_17_x86_64.whl")

    env.expect.that_collection(bar_pkg["wheel_candidates"]).has_size(0)
    env.expect.that_bool(bar_pkg["sdist_file"] != None).equals(True)
    env.expect.that_str(bar_pkg["sdist_file"]["key"]).contains("bar-2.0.tar.gz")

def _test_wildcard_with_specific_override_end_to_end(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_wildcard_with_specific_override_end_to_end_impl)

# buildifier: disable=unused-variable
def _test_unconsumed_wildcard_annotations_no_error_impl(env, target):
    lock_model_data = {
        "packages": {
            "foo@1.0": _make_pkg("foo", "1.0", [_make_file("foo-1.0.tar.gz")]),
            "unused@1.0": _make_pkg("unused", "1.0", [_make_file("unused-1.0.tar.gz")]),
        },
        "pins": {"foo": "foo@1.0"},
    }
    annotations_data = {
        "*": {"build_mode": "always"},
    }

    res = resolve(lock_model_data, annotations_data = annotations_data)
    env.expect.that_collection(res.packages.keys()).contains("foo@1.0")

def _test_unconsumed_wildcard_annotations_no_error(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_unconsumed_wildcard_annotations_no_error_impl)

# buildifier: disable=unused-variable
def _test_build_tools_repo_flows_to_resolved_package_impl(env, target):
    lock_model_data = {
        "packages": {
            "foo@1.0": _make_pkg("foo", "1.0", [_make_file("foo-1.0.tar.gz")]),
        },
        "pins": {"foo": "foo@1.0"},
    }
    annotations_data = {
        "foo": {"build_tools_repo": "build_deps"},
    }

    res = resolve(lock_model_data, annotations_data = annotations_data)
    pkg = res.packages["foo@1.0"]

    env.expect.that_str(pkg["build_tools_repo"]).equals("build_deps")

def _test_build_tools_repo_flows_to_resolved_package(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_build_tools_repo_flows_to_resolved_package_impl)

# buildifier: disable=unused-variable
def _test_wildcard_build_tools_repo_flows_to_resolved_package_impl(env, target):
    lock_model_data = {
        "packages": {
            "foo@1.0": _make_pkg("foo", "1.0", [_make_file("foo-1.0.tar.gz")]),
            "bar@2.0": _make_pkg("bar", "2.0", [_make_file("bar-2.0.tar.gz")]),
        },
        "pins": {
            "foo": "foo@1.0",
            "bar": "bar@2.0",
        },
    }
    annotations_data = {
        "*": {"build_tools_repo": "shared_build"},
    }

    res = resolve(lock_model_data, annotations_data = annotations_data)

    for pkg in res.packages.values():
        env.expect.that_str(pkg["build_tools_repo"]).equals("shared_build")

def _test_wildcard_build_tools_repo_flows_to_resolved_package(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_wildcard_build_tools_repo_flows_to_resolved_package_impl)

# buildifier: disable=unused-variable
def _test_wildcard_install_exclude_globs_end_to_end_impl(env, target):
    lock_model_data = {
        "packages": {
            "foo@1.0": _make_pkg("foo", "1.0", [_make_file("foo-1.0.tar.gz")]),
        },
        "pins": {"foo": "foo@1.0"},
    }
    annotations_data = {
        "*": {"install_exclude_globs": ["*.pyc", "__pycache__/**"]},
    }

    res = resolve(lock_model_data, annotations_data = annotations_data)
    pkg = res.packages["foo@1.0"]

    env.expect.that_collection(pkg["install_exclude_globs"]).contains("*.pyc")
    env.expect.that_collection(pkg["install_exclude_globs"]).contains("__pycache__/**")

def _test_wildcard_install_exclude_globs_end_to_end(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_wildcard_install_exclude_globs_end_to_end_impl)

# buildifier: disable=unused-variable
def _test_wildcard_replace_semantics_exclude_globs_end_to_end_impl(env, target):
    lock_model_data = {
        "packages": {
            "foo@1.0": _make_pkg("foo", "1.0", [_make_file("foo-1.0.tar.gz")]),
            "bar@2.0": _make_pkg("bar", "2.0", [_make_file("bar-2.0.tar.gz")]),
        },
        "pins": {
            "foo": "foo@1.0",
            "bar": "bar@2.0",
        },
    }
    annotations_data = {
        "*": {"install_exclude_globs": ["*.pyc"]},
        "foo": {"install_exclude_globs": ["tests/**"]},
    }

    res = resolve(lock_model_data, annotations_data = annotations_data)

    foo_pkg = res.packages["foo@1.0"]
    bar_pkg = res.packages["bar@2.0"]

    env.expect.that_collection(foo_pkg["install_exclude_globs"]).contains("tests/**")
    env.expect.that_collection(foo_pkg["install_exclude_globs"]).not_contains("*.pyc")

    env.expect.that_collection(bar_pkg["install_exclude_globs"]).contains("*.pyc")

def _test_wildcard_replace_semantics_exclude_globs_end_to_end(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_wildcard_replace_semantics_exclude_globs_end_to_end_impl)

# buildifier: disable=unused-variable
def _test_wheel_library_tags_impl(env, target):
    lock_model_data = {
        "packages": {
            "foo@1.0": _make_pkg("foo", "1.0", [_make_file("foo-1.0-py3-none-any.whl")]),
        },
        "pins": {
            "foo": "foo@1.0",
        },
    }
    annotations_data = {
        "foo": {"wheel_library_tags": ["no-remote"]},
    }

    res = resolve(lock_model_data, annotations_data = annotations_data)
    foo_pkg = res.packages["foo@1.0"]
    env.expect.that_collection(foo_pkg["wheel_library_tags"]).contains("no-remote")

def _test_wheel_library_tags(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_wheel_library_tags_impl)

# --- testonly tests ---

# buildifier: disable=unused-variable
def _test_testonly_passthrough_without_transitive_impl(env, target):
    """When transitive_testonly is False, testonly_pins from lock_model_data are passed through as-is."""
    lock_model_data = {
        "packages": {
            "foo@1.0": _make_pkg("foo", "1.0", [_make_file("foo-1.0.tar.gz")]),
            "pytest@7.0": _make_pkg("pytest", "7.0", [_make_file("pytest-7.0.tar.gz")]),
        },
        "pins": {
            "foo": "foo@1.0",
            "pytest": "pytest@7.0",
        },
        "testonly_pins": ["pytest"],
    }

    res = resolve(lock_model_data, transitive_testonly = False)
    env.expect.that_collection(res.testonly_pins).contains_exactly(["pytest"])

def _test_testonly_passthrough_without_transitive(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_testonly_passthrough_without_transitive_impl)

# buildifier: disable=unused-variable
def _test_testonly_exclusive_transitive_impl(env, target):
    """transitive_testonly marks transitive pins exclusively reachable from testonly roots.

    Graph:
        foo (normal) -> shared-lib
        pytest (testonly) -> test-utils -> test-helper
    include_transitive discovers: shared-lib, test-utils, test-helper as new pins.
    Expected: pytest is testonly (direct pin); test-utils and test-helper are
    testonly (only reachable from pytest). shared-lib and foo are NOT testonly
    (reachable from the non-testonly foo).
    """
    lock_model_data = {
        "packages": {
            "foo@1.0": _make_pkg("foo", "1.0", [_make_file("foo-1.0.tar.gz")], deps = [_make_dep("shared-lib", "1.0")]),
            "shared-lib@1.0": _make_pkg("shared-lib", "1.0", [_make_file("shared_lib-1.0.tar.gz")]),
            "pytest@7.0": _make_pkg("pytest", "7.0", [_make_file("pytest-7.0.tar.gz")], deps = [_make_dep("test-utils", "1.0")]),
            "test-utils@1.0": _make_pkg("test-utils", "1.0", [_make_file("test_utils-1.0.tar.gz")], deps = [_make_dep("test-helper", "1.0")]),
            "test-helper@1.0": _make_pkg("test-helper", "1.0", [_make_file("test_helper-1.0.tar.gz")]),
        },
        "pins": {
            "foo": "foo@1.0",
            "pytest": "pytest@7.0",
        },
        "testonly_pins": ["pytest"],
    }

    res = resolve(lock_model_data, include_transitive = True, transitive_testonly = True)

    # pytest is testonly (direct testonly pin)
    env.expect.that_collection(res.testonly_pins).contains("pytest")

    # Transitive pins only reachable from testonly roots are testonly
    env.expect.that_collection(res.testonly_pins).contains("test-utils")
    env.expect.that_collection(res.testonly_pins).contains("test-helper")

    # foo (direct non-testonly pin) and shared-lib (reachable from foo) are NOT testonly
    env.expect.that_collection(res.testonly_pins).contains_none_of(["foo", "shared-lib"])

def _test_testonly_exclusive_transitive(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_testonly_exclusive_transitive_impl)

# buildifier: disable=unused-variable
def _test_testonly_shared_dep_not_testonly_impl(env, target):
    """A package reachable from both testonly and non-testonly roots is NOT testonly.

    Graph:
        foo (normal) -> common
        pytest (testonly) -> common
    Expected: common is NOT testonly because it's reachable from foo.
    """
    lock_model_data = {
        "packages": {
            "foo@1.0": _make_pkg("foo", "1.0", [_make_file("foo-1.0.tar.gz")], deps = [_make_dep("common", "1.0")]),
            "common@1.0": _make_pkg("common", "1.0", [_make_file("common-1.0.tar.gz")]),
            "pytest@7.0": _make_pkg("pytest", "7.0", [_make_file("pytest-7.0.tar.gz")], deps = [_make_dep("common", "1.0")]),
        },
        "pins": {
            "foo": "foo@1.0",
            "pytest": "pytest@7.0",
        },
        "testonly_pins": ["pytest"],
    }

    res = resolve(lock_model_data, transitive_testonly = True)

    # pytest is testonly (it's a direct testonly pin)
    env.expect.that_collection(res.testonly_pins).contains("pytest")

    # common is reachable from foo (non-testonly), so it should NOT be testonly
    env.expect.that_collection(res.testonly_pins).contains_none_of(["foo", "common"])

def _test_testonly_shared_dep_not_testonly(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_testonly_shared_dep_not_testonly_impl)

# buildifier: disable=unused-variable
def _test_testonly_no_testonly_pins_impl(env, target):
    """When testonly_pins is empty, transitive_testonly produces no testonly pins."""
    lock_model_data = {
        "packages": {
            "foo@1.0": _make_pkg("foo", "1.0", [_make_file("foo-1.0.tar.gz")], deps = [_make_dep("bar", "1.0")]),
            "bar@1.0": _make_pkg("bar", "1.0", [_make_file("bar-1.0.tar.gz")]),
        },
        "pins": {
            "foo": "foo@1.0",
            "bar": "bar@1.0",
        },
        "testonly_pins": [],
    }

    res = resolve(lock_model_data, transitive_testonly = True)
    env.expect.that_collection(res.testonly_pins).has_size(0)

def _test_testonly_no_testonly_pins(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_testonly_no_testonly_pins_impl)

# buildifier: disable=unused-variable
def _test_testonly_diamond_with_testonly_branch_impl(env, target):
    """Diamond dependency with testonly branch: only exclusive transitive pins are testonly.

    testonly is only applied to proxy aliases. transitive_testonly marks
    newly-discovered transitive pins as testonly only when they are not
    reachable from a non-testonly pin.

    Graph:
        foo (normal) -> mid-a -> leaf
        bar (testonly) -> mid-b -> leaf
    include_transitive discovers: mid-a, mid-b, leaf as new pins.
    Expected: bar and mid-b are testonly; foo, mid-a and leaf are NOT
    testonly (reachable from foo).
    """
    lock_model_data = {
        "packages": {
            "foo@1.0": _make_pkg("foo", "1.0", [_make_file("foo-1.0.tar.gz")], deps = [_make_dep("mid-a", "1.0")]),
            "mid-a@1.0": _make_pkg("mid-a", "1.0", [_make_file("mid_a-1.0.tar.gz")], deps = [_make_dep("leaf", "1.0")]),
            "bar@1.0": _make_pkg("bar", "1.0", [_make_file("bar-1.0.tar.gz")], deps = [_make_dep("mid-b", "1.0")]),
            "mid-b@1.0": _make_pkg("mid-b", "1.0", [_make_file("mid_b-1.0.tar.gz")], deps = [_make_dep("leaf", "1.0")]),
            "leaf@1.0": _make_pkg("leaf", "1.0", [_make_file("leaf-1.0.tar.gz")]),
        },
        "pins": {
            "foo": "foo@1.0",
            "bar": "bar@1.0",
        },
        "testonly_pins": ["bar"],
    }

    res = resolve(lock_model_data, include_transitive = True, transitive_testonly = True)

    env.expect.that_collection(res.testonly_pins).contains_exactly(["bar", "mid-b"])

def _test_testonly_diamond_with_testonly_branch(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_testonly_diamond_with_testonly_branch_impl)

# buildifier: disable=unused-variable
def _test_transitive_resolution_marker_forks_impl(env, target):
    """include_transitive preserves resolution-marker fork constraints instead of collapsing to latest."""
    lock_model_data = {
        "packages": {
            "app@1.0": _make_pkg(
                "app",
                "1.0",
                [_make_file("app-1.0.tar.gz")],
                deps = [
                    _make_dep("setuptools", "68.0.0", marker = "python_full_version < '3.12'"),
                    _make_dep("setuptools", "75.1.0", marker = "python_full_version >= '3.12'"),
                ],
            ),
            "setuptools@68.0.0": _make_pkg("setuptools", "68.0.0", [_make_file("setuptools-68.0.0-py3-none-any.whl")]),
            "setuptools@75.1.0": _make_pkg("setuptools", "75.1.0", [_make_file("setuptools-75.1.0-py3-none-any.whl")]),
        },
        "pins": {
            "app": "app@1.0",
        },
        "fork_markers": {
            "setuptools@68.0.0": "python_full_version < '3.12'",
            "setuptools@75.1.0": "python_full_version >= '3.12'",
        },
    }

    res = resolve(lock_model_data, include_transitive = True)

    env.expect.that_collection(res.pins["setuptools"]).contains_exactly([
        {"marker": "python_full_version < '3.12'", "target": "setuptools@68.0.0"},
        {"marker": "python_full_version >= '3.12'", "target": "setuptools@75.1.0"},
    ])

    # Duplicate fork_markers across two transitive versions fall back to latest instead of colliding.
    dup_lock = {
        "packages": {
            "app@1.0": _make_pkg(
                "app",
                "1.0",
                [_make_file("app-1.0.tar.gz")],
                deps = [
                    _make_dep("setuptools", "68.0.0", marker = "sys_platform == 'linux'"),
                    _make_dep("setuptools", "75.1.0", marker = "sys_platform == 'linux'"),
                ],
            ),
            "setuptools@68.0.0": _make_pkg("setuptools", "68.0.0", [_make_file("setuptools-68.0.0-py3-none-any.whl")]),
            "setuptools@75.1.0": _make_pkg("setuptools", "75.1.0", [_make_file("setuptools-75.1.0-py3-none-any.whl")]),
        },
        "pins": {"app": "app@1.0"},
        "fork_markers": {
            "setuptools@68.0.0": "sys_platform == 'linux'",
            "setuptools@75.1.0": "sys_platform == 'linux'",
        },
    }
    dup_res = resolve(dup_lock, include_transitive = True)
    env.expect.that_str(dup_res.pins["setuptools"]).equals("setuptools@75.1.0")

def _test_transitive_resolution_marker_forks(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_transitive_resolution_marker_forks_impl)

# buildifier: disable=unused-variable
def _test_source_dir_and_synthesized_extra_pin_impl(env, target):
    """source_dir reaches the resolved package; a name[extra] pin synthesizes the extra package."""
    pkg = _make_pkg("foo", "1.0", [_make_file("foo-1.0.tar.gz")], deps = [_make_dep("bar", "2.0", 'extra == "x"')])
    pkg["source_dir"] = "pkgs/foo"
    lock_model_data = {
        "packages": {
            "foo@1.0": pkg,
            "bar@2.0": _make_pkg("bar", "2.0", [_make_file("bar-2.0-py3-none-any.whl")]),
        },
        "pins": {"foo": "foo@1.0", "foo[x]": "foo[x]@1.0"},
    }
    res = resolve(lock_model_data)
    env.expect.that_str(res.packages["foo@1.0"]["source_dir"]).equals("pkgs/foo")
    env.expect.that_collection(res.packages.keys()).contains("foo[x]@1.0")

def _test_source_dir_and_synthesized_extra_pin(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_source_dir_and_synthesized_extra_pin_impl)

# buildifier: disable=unused-variable
def _test_precompile_annotation_impl(env, target):
    lock_model_data = {
        "packages": {
            "foo@1.0": _make_pkg("foo", "1.0", [_make_file("foo-1.0-py3-none-any.whl")]),
            "bar@1.0": _make_pkg("bar", "1.0", [_make_file("bar-1.0-py3-none-any.whl")]),
            "baz@1.0": _make_pkg("baz", "1.0", [_make_file("baz-1.0-py3-none-any.whl")]),
        },
        "pins": {
            "foo": "foo@1.0",
            "bar": "bar@1.0",
            "baz": "baz@1.0",
        },
    }
    annotations_data = {
        "*": {"precompile": "enabled"},
        "bar": {"precompile": "disabled"},
        "baz": {"precompile": ""},
    }
    res = resolve(lock_model_data, annotations_data = annotations_data)
    env.expect.that_str(res.packages["foo@1.0"]["precompile"]).equals("enabled")
    env.expect.that_str(res.packages["bar@1.0"]["precompile"]).equals("disabled")
    env.expect.that_str(res.packages["baz@1.0"]["precompile"]).equals("")

def _test_precompile_annotation(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_precompile_annotation_impl)

# buildifier: disable=unused-variable
def _test_lock_resolver_edge_cases_impl(env, target):
    """Verify versioned ignore_dependencies, wildcard self-dep skip, resolved cycles, and worklist dedup."""

    # 1. Versioned ignore_dependencies drops only the matching version and breaks cycles;
    #    extra_dependencies creates a cycle detected by _compute_cycle_groups.
    lock_model_data = {
        "packages": {
            "a@1.0": _make_pkg("a", "1.0", [_make_file("a-1.0.tar.gz")], deps = [_make_dep("b", "1.0"), _make_dep("b", "2.0")]),
            "b@1.0": _make_pkg("b", "1.0", [_make_file("b-1.0.tar.gz")], deps = [_make_dep("a", "1.0")]),
            "b@2.0": _make_pkg("b", "2.0", [_make_file("b-2.0.tar.gz")]),
            "c@1.0": _make_pkg("c", "1.0", [_make_file("c-1.0.tar.gz")], deps = [_make_dep("d", "1.0")]),
            "d@1.0": _make_pkg("d", "1.0", [_make_file("d-1.0.tar.gz")]),
            "tool@1.0": _make_pkg("tool", "1.0", [_make_file("tool-1.0.tar.gz")]),
            "multi@1.0": _make_pkg(
                "multi",
                "1.0",
                [_make_file("multi-1.0.tar.gz")],
                deps = [_make_dep("c", "1.0"), _make_dep("d", "1.0")],
            ),
        },
        "pins": {
            "a": "a@1.0",
            "c": "c@1.0",
            "tool": "tool@1.0",
            "multi[e1]": "multi[e1]@1.0",
            "multi[e2]": "multi[e2]@1.0",
            "multi[e3]": "multi[e3]@1.0",
            "multi[e4]": "multi[e4]@1.0",
        },
    }
    annotations_data = {
        "*": {"extra_build_tools": ["TOOL"]},
        "A": {"ignore_dependencies": ["B@1.0"]},
        "D": {"extra_dependencies": ["C"]},
    }
    res = resolve(lock_model_data, annotations_data = annotations_data)

    # a@1.0 ignored b@1.0 (keeping b@2.0), so (a@1.0, b@1.0) is NO LONGER a cycle!
    a_deps = [md["key"] for md in res.packages["a@1.0"]["marker_dependencies"]]
    env.expect.that_collection(a_deps).contains_exactly(["b@2.0"])
    env.expect.that_bool("cycle_group" in res.packages["a@1.0"]).equals(False)

    # d@1.0 added extra_dependencies = ["C"], so (c@1.0, d@1.0) IS detected as a cycle!
    env.expect.that_bool("cycle_group" in res.packages["c@1.0"]).equals(True)
    env.expect.that_str(res.packages["c@1.0"]["cycle_group"]).equals(res.packages["d@1.0"]["cycle_group"])

    # Wildcard extra_build_tools = ["TOOL"] does NOT inject tool@1.0 into itself.
    env.expect.that_collection(res.packages["tool@1.0"]["extra_build_tools"]).contains_exactly([])
    env.expect.that_collection(res.packages["b@2.0"]["extra_build_tools"]).contains_exactly(["tool@1.0"])

    # 4 synthesized extras + wildcard extra_build_tools do not overflow max_iters.
    env.expect.that_bool("multi[e4]@1.0" in res.packages).equals(True)

def _test_lock_resolver_edge_cases(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_lock_resolver_edge_cases_impl)

def _bad_ignore_version_subject_impl(_ctx):
    resolve(
        {
            "packages": {
                "foo@1.0": _make_pkg("foo", "1.0", [_make_file("foo-1.0.tar.gz")], deps = [_make_dep("bar", "1.0")]),
                "bar@1.0": _make_pkg("bar", "1.0", [_make_file("bar-1.0.tar.gz")]),
            },
            "pins": {"foo": "foo@1.0"},
        },
        annotations_data = {"foo": {"ignore_dependencies": ["bar@9.9.9"]}},
    )
    return []

_bad_ignore_version_subject = rule(implementation = _bad_ignore_version_subject_impl)

def _test_ignore_dependencies_bogus_version_fails_impl(env, target):
    env.expect.that_target(target).failures().contains_predicate(
        matching.contains('ignore_dependencies entry "bar@9.9.9" matches no packages'),
    )

def _test_ignore_dependencies_bogus_version_fails(name):
    util.helper_target(_bad_ignore_version_subject, name = name + "_subject")
    analysis_test(
        name = name,
        target = name + "_subject",
        expect_failure = True,
        impl = _test_ignore_dependencies_bogus_version_fails_impl,
    )

def _multi_source_lock_data():
    return {
        "packages": {
            "torch@2.9.1~11111111": _make_pkg(
                "torch",
                "2.9.1",
                [_make_file("torch-2.9.1-cp312-none-macosx_11_0_arm64.whl", sha256 = "aaaa")],
                source = "https://download.pytorch.org/whl/cpu",
            ),
            "torch@2.9.1~22222222": _make_pkg(
                "torch",
                "2.9.1",
                [_make_file("torch-2.9.1-cp312-none-macosx_11_0_arm64.whl", sha256 = "bbbb")],
                source = "https://pypi.org/simple",
            ),
            "app@1.0": _make_pkg(
                "app",
                "1.0",
                [_make_file("app-1.0-py3-none-any.whl", sha256 = "cccc")],
                deps = [
                    _make_dep("torch", "2.9.1", marker = "sys_platform == 'darwin'", key = "torch@2.9.1~11111111"),
                    _make_dep("torch", "2.9.1", marker = "sys_platform == 'linux'", key = "torch@2.9.1~22222222"),
                ],
            ),
        },
        "pins": {
            "app": "app@1.0",
            "torch[opt]": "torch[opt]@2.9.1~11111111",
        },
        "fork_markers": {
            "torch@2.9.1~11111111": "sys_platform == 'darwin'",
            "torch@2.9.1~22222222": "sys_platform == 'linux'",
        },
    }

# buildifier: disable=unused-variable
def _test_multi_source_annotations_and_transitive_impl(env, target):
    """Verify source-disambiguated annotations, source='*', ignore_dependencies, synthesized extras, and include_transitive."""
    lock_data = _multi_source_lock_data()

    # 1. Exact per-source annotations target each source independently; synthesized extra binds to its tagged base;
    #    include_transitive emits distinct resolution-marker branches per source.
    res = resolve(
        lock_data,
        annotations_data = {
            ("torch@2.9.1", "https://download.pytorch.org/whl/cpu"): {"precompile": "enabled"},
            ("torch@2.9.1", "https://pypi.org/simple"): {"precompile": "disabled"},
        },
        include_transitive = True,
    )
    env.expect.that_str(res.packages["torch@2.9.1~11111111"]["precompile"]).equals("enabled")
    env.expect.that_str(res.packages["torch@2.9.1~22222222"]["precompile"]).equals("disabled")
    env.expect.that_collection([md["key"] for md in res.packages["torch[opt]@2.9.1~11111111"]["marker_dependencies"]]).contains_exactly(["torch@2.9.1~11111111"])
    env.expect.that_collection(res.pins["torch"]).contains_exactly([
        {"marker": "sys_platform == 'darwin'", "target": "torch@2.9.1~11111111"},
        {"marker": "sys_platform == 'linux'", "target": "torch@2.9.1~22222222"},
    ])

    # 2. source = "*" applies to all sources of torch@2.9.1, and ignore_dependencies = ["torch@2.9.1"] ignores tagged deps.
    res_wild = resolve(
        lock_data,
        annotations_data = {
            ("torch@2.9.1", "*"): {"precompile": "enabled"},
            "app": {"ignore_dependencies": ["torch@2.9.1"]},
        },
    )
    env.expect.that_str(res_wild.packages["torch@2.9.1~11111111"]["precompile"]).equals("enabled")
    env.expect.that_str(res_wild.packages["torch@2.9.1~22222222"]["precompile"]).equals("enabled")
    env.expect.that_collection(res_wild.packages["app@1.0"]["marker_dependencies"]).contains_exactly([])

def _test_multi_source_annotations_and_transitive(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_multi_source_annotations_and_transitive_impl)

def _test_multi_source_annotation_ambiguous_fails_impl(env, target):
    env.expect.that_target(target).failures().contains_predicate(
        matching.all(
            matching.contains('annotations entry "torch@2.9.1" matches multiple sources'),
            matching.contains('source = "https://download.pytorch.org/whl/cpu"'),
            matching.contains('source = "https://pypi.org/simple"'),
        ),
    )

def _test_multi_source_annotation_ambiguous_fails(name):
    util.helper_target(
        _resolve_failure_subject,
        name = name + "_subject",
        lock_model_data = json.encode(_multi_source_lock_data()),
        annotations_data = json.encode({"torch@2.9.1": {"precompile": "enabled"}}),
    )
    analysis_test(
        name = name,
        target = name + "_subject",
        expect_failure = True,
        impl = _test_multi_source_annotation_ambiguous_fails_impl,
    )

def _test_multi_source_annotation_bad_source_fails_impl(env, target):
    env.expect.that_target(target).failures().contains_predicate(
        matching.all(
            matching.contains('with source "https://wrong.example/simple" matches no packages'),
            matching.contains("https://download.pytorch.org/whl/cpu"),
            matching.contains("https://pypi.org/simple"),
        ),
    )

def _test_multi_source_annotation_bad_source_fails(name):
    util.helper_target(
        _resolve_failure_subject,
        name = name + "_subject",
        lock_model_data = json.encode(_multi_source_lock_data()),
        annotations_data = json.encode({
            "torch@2.9.1": {"source": "https://wrong.example/simple", "precompile": "enabled"},
        }),
    )
    analysis_test(
        name = name,
        target = name + "_subject",
        expect_failure = True,
        impl = _test_multi_source_annotation_bad_source_fails_impl,
    )

def _test_malformed_package_spec_fails_impl(env, target):
    env.expect.that_target(target).failures().contains_predicate(
        matching.contains("version cannot be empty after '@'"),
    )

def _test_malformed_package_spec_fails(name):
    util.helper_target(
        _resolve_failure_subject,
        name = name + "_subject",
        lock_model_data = json.encode(_multi_source_lock_data()),
        annotations_data = json.encode({"torch@": {"precompile": "enabled"}}),
    )
    analysis_test(
        name = name,
        target = name + "_subject",
        expect_failure = True,
        impl = _test_malformed_package_spec_fails_impl,
    )

def _resolved_to_dict(resolved):
    return {
        "packages": resolved.packages,
        "pins": resolved.pins,
        "remote_files": resolved.remote_files,
        "cycle_groups": resolved.cycle_groups,
        "variants": resolved.variants,
        "testonly_pins": resolved.testonly_pins,
    }

# buildifier: disable=unused-variable
def _test_resolve_workspace_shared_packages_matches_standalone_impl(env, target):
    """resolve_workspace(..., shared_packages=True) matches standalone resolve() across all per-member features."""
    shared_pkgs = {
        "cyc-a@1.0": _make_pkg("cyc-a", "1.0", [_make_file("cyc_a-1.0-py3-none-any.whl", "aa")], deps = [_make_dep("cyc-b", "1.0")]),
        "cyc-b@1.0": _make_pkg("cyc-b", "1.0", [_make_file("cyc_b-1.0-py3-none-any.whl", "bb")], deps = [_make_dep("cyc-a", "1.0")]),
        "extra-pkg@1.0": _make_pkg(
            "extra-pkg",
            "1.0",
            [_make_file("extra_pkg-1.0-py3-none-any.whl", "ee")],
            deps = [_make_dep("opt-dep", "1.0", marker = "extra == 'opt'")],
        ),
        "opt-dep@1.0": _make_pkg("opt-dep", "1.0", [_make_file("opt_dep-1.0-py3-none-any.whl", "oo")]),
        "var-pkg@1.0": _make_pkg("var-pkg", "1.0", [_make_file("var_pkg-1.0-py3-none-any.whl", "v1")]),
        "var-pkg@2.0": _make_pkg("var-pkg", "2.0", [_make_file("var_pkg-2.0-py3-none-any.whl", "v2")]),
    }
    initial_pkg_keys = sorted(shared_pkgs.keys())

    variants = [{
        "items": [
            {"package": "app", "kind": "group", "name": "cpu"},
            {"package": "app", "kind": "group", "name": "cuda"},
        ],
    }]
    member_a = {
        "packages": shared_pkgs,
        "pins": {"cyc-a": [{"marker": "sys_platform == 'linux'", "target": "cyc-a@1.0"}]},
        "testonly_pins": ["cyc-a"],
    }
    member_b = {
        "packages": shared_pkgs,
        "pins": {
            "cyc-a": [{"marker": "sys_platform == 'darwin'", "target": "cyc-a@1.0"}],
            "extra-pkg[opt]": [{"marker": "python_version >= '3.10'", "target": "extra-pkg[opt]@1.0"}],
        },
    }
    member_c = {
        "packages": shared_pkgs,
        "pins": {
            "cyc-a": "cyc-a@1.0",
            "var-pkg": [
                {"variant": "group_app_cpu", "target": "var-pkg@1.0"},
                {"variant": "group_app_cuda", "target": "var-pkg@2.0"},
            ],
        },
        "variants": variants,
    }

    annotations = {
        "*": {"precompile": "enabled"},
        "cyc-a@1.0": {"wheel_library_tags": ["custom"]},
    }

    for local_wheels in (None, {"extra_pkg-1.0-py3-none-any.whl": "@local//:extra_pkg.whl"}):
        entries = [
            struct(name = "member_a", lock_model_data = member_a, include_transitive = True, transitive_testonly = True, ungated_fallback = False),
            struct(name = "member_b", lock_model_data = member_b, include_transitive = True, transitive_testonly = False, ungated_fallback = False),
            struct(name = "member_c", lock_model_data = member_c, include_transitive = False, transitive_testonly = False, ungated_fallback = True),
        ]
        hoisted = resolve_workspace(
            entries,
            local_wheels = local_wheels,
            annotations_data = annotations,
            shared_packages = True,
        )

        # Input shared_pkgs dict must never be mutated with synthesized extras.
        env.expect.that_collection(sorted(shared_pkgs.keys())).contains_exactly(initial_pkg_keys).in_order()

        for entry in entries:
            standalone = resolve(
                lock_model_data = entry.lock_model_data,
                local_wheels = local_wheels,
                annotations_data = annotations,
                include_transitive = entry.include_transitive,
                transitive_testonly = entry.transitive_testonly,
                ungated_fallback = entry.ungated_fallback,
            )
            env.expect.that_str(json.encode(hoisted[entry.name])).equals(json.encode(_resolved_to_dict(standalone)))

        # Verify member-specific pin rules and synthesized extras stayed isolated across members.
        env.expect.that_collection(hoisted["member_a"]["pins"]["cyc-a"]).contains_exactly([
            {"marker": "sys_platform == 'linux'", "target": "cyc-a@1.0"},
        ])
        env.expect.that_collection(hoisted["member_b"]["pins"]["cyc-a"]).contains_exactly([
            {"marker": "sys_platform == 'darwin'", "target": "cyc-a@1.0"},
        ])
        env.expect.that_str(hoisted["member_c"]["pins"]["cyc-a"]).equals("cyc-a@1.0")
        env.expect.that_bool("extra-pkg[opt]@1.0" in hoisted["member_b"]["packages"]).equals(True)
        env.expect.that_bool("extra-pkg[opt]@1.0" in hoisted["member_a"]["packages"]).equals(False)

    # Also verify shared_packages=False resolves distinct per-member package sets independently.
    unshared_entries = [
        struct(
            name = "only_opt",
            lock_model_data = {
                "packages": {"opt-dep@1.0": shared_pkgs["opt-dep@1.0"]},
                "pins": {"opt-dep": "opt-dep@1.0"},
            },
        ),
        struct(
            name = "only_var",
            lock_model_data = {
                "packages": {"var-pkg@1.0": shared_pkgs["var-pkg@1.0"]},
                "pins": {"var-pkg": "var-pkg@1.0"},
            },
        ),
    ]
    unshared = resolve_workspace(unshared_entries, shared_packages = False)
    for entry in unshared_entries:
        env.expect.that_str(json.encode(unshared[entry.name])).equals(
            json.encode(_resolved_to_dict(resolve(entry.lock_model_data))),
        )

def _test_resolve_workspace_shared_packages_matches_standalone(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_resolve_workspace_shared_packages_matches_standalone_impl)

# buildifier: disable=unused-variable
def _test_resolve_unhashed_files_impl(env, target):
    """Files with empty sha256 resolve cleanly using deterministic `nohash` file keys."""
    lock_data = {
        "packages": {
            "pkg-a@1.0": _make_pkg(
                "pkg-a",
                "1.0",
                [
                    {
                        "name": "pkg_a-1.0-py3-none-any.whl",
                        "sha256": "",
                        "urls": ["https://index.example.com/pkg_a-1.0-py3-none-any.whl"],
                    },
                    {
                        "name": "pkg-a-1.0.tar.gz",
                        "sha256": "",
                        "urls": ["https://index.example.com/pkg-a-1.0.tar.gz"],
                    },
                ],
            ),
            "pkg-b@1.0": _make_pkg(
                "pkg-b",
                "1.0",
                [
                    {
                        "name": "pkg_b-1.0-py3-none-any.whl",
                        "sha256": "",
                    },
                ],
            ),
            "pkg-c@1.0~a": _make_pkg(
                "pkg-c",
                "1.0",
                [
                    {
                        "name": "pkg_c-1.0-py3-none-any.whl",
                        "sha256": "",
                        "urls": ["https://a.example.com/pkg_c-1.0-py3-none-any.whl"],
                    },
                ],
            ),
            "pkg-c@1.0~b": _make_pkg(
                "pkg-c",
                "1.0",
                [
                    {
                        "name": "pkg_c-1.0-py3-none-any.whl",
                        "sha256": "",
                        "urls": ["https://b.example.com/pkg_c-1.0-py3-none-any.whl"],
                    },
                ],
            ),
        },
        "pins": {
            "pkg-a": "pkg-a@1.0",
            "pkg-b": "pkg-b@1.0",
            "pkg-c": [
                {"target": "pkg-c@1.0~a", "variant": "a"},
                {"target": "pkg-c@1.0~b", "variant": "b"},
            ],
        },
    }
    res = resolve(lock_data)
    pkg = res.packages["pkg-a@1.0"]
    env.expect.that_int(len(pkg["wheel_candidates"])).equals(1)
    whl_key = pkg["wheel_candidates"][0]["file_reference"]["key"]
    sdist_key = pkg["sdist_file"]["key"]
    env.expect.that_str(whl_key).contains("pkg_a-1.0-py3-none-any.whl/nohash/")
    env.expect.that_str(sdist_key).contains("pkg-a-1.0.tar.gz/nohash/")
    env.expect.that_str(res.remote_files[whl_key]["sha256"]).equals("")
    env.expect.that_str(res.remote_files[sdist_key]["sha256"]).equals("")

    # Filename-only unhashed entry gets exact `<name>/nohash` key.
    pkg_b_key = res.packages["pkg-b@1.0"]["wheel_candidates"][0]["file_reference"]["key"]
    env.expect.that_str(pkg_b_key).equals("pkg_b-1.0-py3-none-any.whl/nohash")

    # Distinct unhashed URLs for the same filename produce distinct file keys.
    pkg_c_key_a = res.packages["pkg-c@1.0~a"]["wheel_candidates"][0]["file_reference"]["key"]
    pkg_c_key_b = res.packages["pkg-c@1.0~b"]["wheel_candidates"][0]["file_reference"]["key"]
    env.expect.that_str(pkg_c_key_a).contains("pkg_c-1.0-py3-none-any.whl/nohash/")
    env.expect.that_str(pkg_c_key_b).contains("pkg_c-1.0-py3-none-any.whl/nohash/")
    env.expect.that_bool(pkg_c_key_a != pkg_c_key_b).equals(True)

def _test_resolve_unhashed_files(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_resolve_unhashed_files_impl)

# buildifier: disable=unused-variable
def _test_wheel_rules_matching_and_composition_impl(env, target):
    """wheel_rules compose in declaration order, scope by fnmatch glob, and attach to sdist fallbacks."""
    lock_model_data = {
        "packages": {
            "native-pkg@1.0": _make_pkg("native-pkg", "1.0", [
                _make_file("native_pkg-1.0-cp312-cp312-manylinux_2_17_x86_64.whl"),
                _make_file("native_pkg-1.0-cp312-cp312-macosx_14_0_arm64.whl"),
                _make_file("native_pkg-1.0.tar.gz"),
            ]),
            "local-pkg@2.0": _make_pkg("local-pkg", "2.0", []),
        },
        "pins": {"native-pkg": "native-pkg@1.0", "local-pkg": "local-pkg@2.0"},
    }
    matches = {}
    res = resolve(
        lock_model_data,
        local_wheels = {"local_pkg-2.0-py3-none-any.whl": "@@//wheels:local_pkg-2.0-py3-none-any.whl"},
        wheel_rules = [
            {"id": "r0", "package": "native-pkg", "match": "*", "patches": ["@@//p:common.patch"], "exclude_globs": ["tests/**"]},
            {"id": "r1", "package": "native-pkg", "match": "*manylinux*", "patches": ["@@//p:common.patch", "@@//p:linux.patch"], "exclude_globs": ["*.so.debug"], "site_paths": ["native_pkg", "_linux.so"]},
            {"id": "r2", "package": "native-pkg", "match": "*win_amd64*", "patches": ["@@//p:win.patch"], "exclude_globs": ["*.pdb"]},
            {"id": "r3", "package": "local-pkg", "match": "*py3-none-any*", "patches": ["@@//p:local.patch"]},
            {"id": "r4", "package": "absent-pkg", "match": "*", "patches": ["@@//p:x.patch"], "allow_missing_package": True, "allow_zero_match": True},
        ],
        wheel_rule_matches = matches,
    )

    cands = {c["filename"]: c for c in res.packages["native-pkg@1.0"]["wheel_candidates"]}
    linux_mods = cands["native_pkg-1.0-cp312-cp312-manylinux_2_17_x86_64.whl"]["wheel_mods"]
    macos_mods = cands["native_pkg-1.0-cp312-cp312-macosx_14_0_arm64.whl"]["wheel_mods"]
    env.expect.that_collection(linux_mods["patches"]).contains_exactly(["@@//p:common.patch", "@@//p:linux.patch"]).in_order()
    env.expect.that_collection(linux_mods["install_exclude_globs"]).contains_exactly(["tests/**", "*.so.debug"]).in_order()
    env.expect.that_collection(linux_mods["site_paths"]).contains_exactly(["native_pkg", "_linux.so"]).in_order()
    env.expect.that_collection(macos_mods["patches"]).contains_exactly(["@@//p:common.patch"]).in_order()
    env.expect.that_bool("site_paths" not in macos_mods).equals(True)

    # Sdist fallback receives common + platform patches (deduping redundant common.patch) and match_exclude_globs,
    # without inheriting Linux-only site_paths.
    sdist_mods = res.packages["native-pkg@1.0"]["sdist_wheel_mods"]
    env.expect.that_collection(sdist_mods["patches"]).contains_exactly([
        {"match": "*", "patch": "@@//p:common.patch"},
        {"match": "*manylinux*", "patch": "@@//p:linux.patch"},
        {"match": "*win_amd64*", "patch": "@@//p:win.patch"},
    ]).in_order()
    env.expect.that_collection(sdist_mods["exclude_globs"]).contains_exactly(["tests/**"])
    env.expect.that_dict(sdist_mods["match_exclude_globs"]).contains_exactly({
        "*manylinux*": ["*.so.debug"],
        "*win_amd64*": ["*.pdb"],
    })
    env.expect.that_bool("site_paths" not in sdist_mods).equals(True)

    # Local wheel candidate also receives wheel_mods.
    local_cands = res.packages["local-pkg@2.0"]["wheel_candidates"]
    env.expect.that_collection(local_cands[0]["wheel_mods"]["patches"]).contains_exactly(["@@//p:local.patch"])

    # Wildcard stats record matched rules and leave absent packages unrecorded.
    env.expect.that_bool(matches["r2"]["matched_wheels"]).equals(False)
    env.expect.that_bool(matches["r2"]["matched_sdist"]).equals(True)
    env.expect.that_bool("r4" not in matches).equals(True)

def _test_wheel_rules_matching_and_composition(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_wheel_rules_matching_and_composition_impl)

# buildifier: disable=unused-variable
def _test_wheel_rules_multi_member_unshared_and_source_filtering_impl(env, target):
    """Multi-member unshared workspaces validate wheel_rules across members and filter wildcard sources."""
    member_a = struct(
        name = "repo_a",
        lock_model_data = {
            "packages": {
                "common@1.0": _make_pkg("common", "1.0", [_make_file("common-1.0-py3-none-any.whl")]),
            },
            "pins": {"common": "common@1.0"},
        },
    )
    member_b = struct(
        name = "repo_b",
        lock_model_data = {
            "packages": {
                "common@1.0": _make_pkg("common", "1.0", [_make_file("common-1.0-py3-none-any.whl")]),
                "dev-only@2.0": _make_pkg("dev-only", "2.0", [_make_file("dev_only-2.0-py3-none-any.whl")]),
            },
            "pins": {"common": "common@1.0", "dev-only": "dev-only@2.0"},
        },
    )
    ws_res = resolve_workspace(
        [member_a, member_b],
        shared_packages = False,
        wheel_rules = [
            {"package": "dev-only", "match": "*", "patches": ["@@//p:dev.patch"]},
        ],
    )
    env.expect.that_collection(
        ws_res["repo_b"]["packages"]["dev-only@2.0"]["wheel_candidates"][0]["wheel_mods"]["patches"],
    ).contains_exactly(["@@//p:dev.patch"])

    # workspace="*" rule with explicit source skips a workspace whose package has a different source.
    ws_cpu = {
        "packages": {
            "torch@2.6.0": {
                "name": "torch",
                "version": "2.6.0",
                "source": "https://download.pytorch.org/whl/cpu",
                "dependencies": [],
                "files": [_make_file("torch-2.6.0-cp312-cp312-manylinux.whl")],
            },
        },
        "pins": {"torch": "torch@2.6.0"},
    }
    ws_gpu = {
        "packages": {
            "torch@2.6.0": {
                "name": "torch",
                "version": "2.6.0",
                "source": "https://download.pytorch.org/whl/cu124",
                "dependencies": [],
                "files": [_make_file("torch-2.6.0-cp312-cp312-manylinux.whl")],
            },
        },
        "pins": {"torch": "torch@2.6.0"},
    }
    wc_matches = {}
    wc_rule = {
        "id": "w_cu124",
        "package": "torch",
        "source": "https://download.pytorch.org/whl/cu124",
        "match": "*",
        "patches": ["@@//p:cu124.patch"],
        "allow_missing_package": True,
        "allow_zero_match": True,
    }
    res_cpu = resolve(ws_cpu, wheel_rules = [wc_rule], wheel_rule_matches = wc_matches)
    res_gpu = resolve(ws_gpu, wheel_rules = [wc_rule], wheel_rule_matches = wc_matches)
    env.expect.that_bool("wheel_mods" not in res_cpu.packages["torch@2.6.0"]["wheel_candidates"][0]).equals(True)
    env.expect.that_collection(
        res_gpu.packages["torch@2.6.0"]["wheel_candidates"][0]["wheel_mods"]["patches"],
    ).contains_exactly(["@@//p:cu124.patch"])
    env.expect.that_bool(wc_matches["w_cu124"]["matched_wheels"]).equals(True)

def _test_wheel_rules_multi_member_unshared_and_source_filtering(name):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = _test_wheel_rules_multi_member_unshared_and_source_filtering_impl)

def _make_wheel_rule_fail_subject(case):
    def _impl(_ctx):
        if case == "zero_match_universal":
            # Pure-Python package with universal wheel + sdist never falls back to sdist, so a bad glob fails.
            resolve(
                {
                    "packages": {
                        "six@1.17.0": _make_pkg("six", "1.17.0", [
                            _make_file("six-1.17.0-py3-none-any.whl"),
                            _make_file("six-1.17.0.tar.gz"),
                        ]),
                    },
                    "pins": {"six": "six@1.17.0"},
                },
                wheel_rules = [{"package": "six", "match": "*manylinux*", "patches": ["@@//p:a.patch"]}],
            )
        elif case == "zero_match_build_never":
            resolve(
                {
                    "packages": {
                        "pkg@1.0": _make_pkg("pkg", "1.0", [
                            _make_file("pkg-1.0-cp312-cp312-manylinux.whl"),
                            _make_file("pkg-1.0.tar.gz"),
                        ]),
                    },
                    "pins": {"pkg": "pkg@1.0"},
                },
                annotations_data = {"pkg": {"build_mode": "never"}},
                wheel_rules = [{"package": "pkg", "match": "*win_amd64*", "patches": ["@@//p:a.patch"]}],
            )
        elif case == "conflicting_site_paths":
            resolve(
                {
                    "packages": {
                        "pkg@1.0": _make_pkg("pkg", "1.0", [_make_file("pkg-1.0-py3-none-any.whl")]),
                    },
                    "pins": {"pkg": "pkg@1.0"},
                },
                wheel_rules = [
                    {"package": "pkg", "match": "*", "site_paths": ["a"]},
                    {"package": "pkg", "match": "*py3*", "site_paths": ["b"]},
                ],
            )
        elif case == "sdist_non_wildcard_site_paths":
            resolve(
                {
                    "packages": {
                        "pkg@1.0": _make_pkg("pkg", "1.0", [_make_file("pkg-1.0.tar.gz")]),
                    },
                    "pins": {"pkg": "pkg@1.0"},
                },
                wheel_rules = [{"package": "pkg", "match": "*manylinux*", "site_paths": ["pkg"]}],
            )
        elif case == "unshared_members_missing_pkg":
            resolve_workspace(
                [
                    struct(name = "m1", lock_model_data = {"packages": {"a@1.0": _make_pkg("a", "1.0", [_make_file("a-1.0-py3-none-any.whl")])}, "pins": {"a": "a@1.0"}}),
                    struct(name = "m2", lock_model_data = {"packages": {"b@1.0": _make_pkg("b", "1.0", [_make_file("b-1.0-py3-none-any.whl")])}, "pins": {"b": "b@1.0"}}),
                ],
                shared_packages = False,
                wheel_rules = [{"package": "missing", "match": "*", "patches": ["@@//p:a.patch"]}],
            )
        return []

    return rule(implementation = _impl)

_fail_zero_match_universal = _make_wheel_rule_fail_subject("zero_match_universal")
_fail_zero_match_build_never = _make_wheel_rule_fail_subject("zero_match_build_never")
_fail_conflicting_site_paths = _make_wheel_rule_fail_subject("conflicting_site_paths")
_fail_sdist_non_wildcard_site_paths = _make_wheel_rule_fail_subject("sdist_non_wildcard_site_paths")
_fail_unshared_members_missing_pkg = _make_wheel_rule_fail_subject("unshared_members_missing_pkg")

def _test_wheel_rule_zero_match_universal_fails(name):
    util.helper_target(_fail_zero_match_universal, name = name + "_subject")
    analysis_test(
        name = name,
        target = name + "_subject",
        expect_failure = True,
        impl = lambda env, target: env.expect.that_target(target).failures().contains_predicate(
            matching.contains("matched no wheels"),
        ),
    )

def _test_wheel_rule_zero_match_build_never_fails(name):
    util.helper_target(_fail_zero_match_build_never, name = name + "_subject")
    analysis_test(
        name = name,
        target = name + "_subject",
        expect_failure = True,
        impl = lambda env, target: env.expect.that_target(target).failures().contains_predicate(
            matching.contains("matched no wheels"),
        ),
    )

def _test_wheel_rule_conflicting_paths_fails(name):
    util.helper_target(_fail_conflicting_site_paths, name = name + "_subject")
    analysis_test(
        name = name,
        target = name + "_subject",
        expect_failure = True,
        impl = lambda env, target: env.expect.that_target(target).failures().contains_predicate(
            matching.contains("Conflicting 'site_paths' overrides"),
        ),
    )

def _test_wheel_rule_sdist_non_wildcard_paths_fails(name):
    util.helper_target(_fail_sdist_non_wildcard_site_paths, name = name + "_subject")
    analysis_test(
        name = name,
        target = name + "_subject",
        expect_failure = True,
        impl = lambda env, target: env.expect.that_target(target).failures().contains_predicate(
            matching.contains("cannot be evaluated conditionally at analysis time"),
        ),
    )

def _test_wheel_rule_unshared_members_missing_pkg_fails(name):
    util.helper_target(_fail_unshared_members_missing_pkg, name = name + "_subject")
    analysis_test(
        name = name,
        target = name + "_subject",
        expect_failure = True,
        impl = lambda env, target: env.expect.that_target(target).failures().contains_predicate(
            matching.contains("matches no packages"),
        ),
    )

def lock_resolver_test_suite(name):
    test_suite(
        name = name,
        tests = [
            _test_wheel_rules_matching_and_composition,
            _test_wheel_rules_multi_member_unshared_and_source_filtering,
            _test_wheel_rule_zero_match_universal_fails,
            _test_wheel_rule_zero_match_build_never_fails,
            _test_wheel_rule_conflicting_paths_fails,
            _test_wheel_rule_sdist_non_wildcard_paths_fails,
            _test_wheel_rule_unshared_members_missing_pkg_fails,
            _test_basic_resolution,
            _test_lock_resolver_edge_cases,
            _test_ignore_dependencies_bogus_version_fails,
            _test_source_dir_and_synthesized_extra_pin,
            _test_precompile_annotation,
            _test_create_transitive_aliases_with_extras,
            _test_extra_build_tools_override,
            _test_ungated_fallback,
            _test_synthesized_deps,
            _test_multi_extra_pins,
            _test_cycle_two_nodes,
            _test_cycle_via_extra,
            _test_cycle_three_nodes,
            _test_no_cycles,
            _test_cycle_group_naming_stable,
            _test_multiple_disconnected_cycles,
            _test_cycle_eight_member_hub_and_spoke,
            _test_cycle_with_non_cycle_tail,
            _test_conditional_cycle_union_semantics,
            _test_interconnected_cycles,
            _test_no_cycles_diamond,
            _test_self_loop,
            _test_unpinned_cycle_still_emitted,
            _test_partially_pinned_cycle,
            _test_version_isolation,
            _test_cross_platform_marker_cycle,
            _test_extras_basic,
            _test_extras_with_env_markers,
            _test_extras_no_extras,
            _test_extras_multiple,
            _test_single_package_single_env,
            _test_wheel_candidates_include_all_wheels,
            _test_wheel_candidates_with_build_tags,
            _test_wheel_preferred_over_sdist,
            _test_all_wheels_become_candidates,
            _test_wheel_only_no_sdist,
            _test_pure_python_wheel_is_candidate,
            _test_multi_platform_wheels_all_candidates,
            _test_unconditional_and_conditional_deps,
            _test_marker_preserved,
            _test_ignore_dependencies,
            _test_extra_dependencies,
            _test_multi_version_dep_resolution,
            _test_extra_build_tools,
            _test_build_deps_not_duplicated,
            _test_local_wheel_override,
            _test_always_build_annotation,
            _test_build_target_override,
            _test_always_build_and_build_target_omit_wheel_remote_files,
            _test_install_exclude_globs,
            _test_pre_post_install_patches,
            _test_multi_tag_wheel_candidates,
            _test_sdist_only_package,
            _test_no_files_raises_error,
            _test_build_mode_always_without_sdist_raises_error,
            _test_duplicate_wheel_filename_raises_error,
            _test_duplicate_wheel_filename_same_hash_ok,
            _test_duplicate_unhashed_wheel_different_urls_fails,
            _test_duplicate_unhashed_wheel_different_indexes_fails,
            _test_duplicate_wheel_mixed_hash_shows_none_fails,
            _test_empty_lock,
            _test_pinned_package_not_in_packages,
            _test_wildcard_always_build_end_to_end,
            _test_build_mode_never_keeps_wheels,
            _test_wildcard_with_specific_override_end_to_end,
            _test_unconsumed_wildcard_annotations_no_error,
            _test_build_tools_repo_flows_to_resolved_package,
            _test_wildcard_build_tools_repo_flows_to_resolved_package,
            _test_wildcard_install_exclude_globs_end_to_end,
            _test_wildcard_replace_semantics_exclude_globs_end_to_end,
            _test_wheel_library_tags,
            _test_testonly_passthrough_without_transitive,
            _test_testonly_exclusive_transitive,
            _test_testonly_shared_dep_not_testonly,
            _test_testonly_no_testonly_pins,
            _test_testonly_diamond_with_testonly_branch,
            _test_transitive_resolution_marker_forks,
            _test_multi_source_annotations_and_transitive,
            _test_multi_source_annotation_ambiguous_fails,
            _test_multi_source_annotation_bad_source_fails,
            _test_malformed_package_spec_fails,
            _test_resolve_workspace_shared_packages_matches_standalone,
            _test_resolve_unhashed_files,
        ],
    )
