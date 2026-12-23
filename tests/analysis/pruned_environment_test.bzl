"""Analysis tests for per-spoke `pycross_pruned_artifact` sentinel targets."""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:truth.bzl", "matching")
load("@rules_testing//lib:util.bzl", "util")

# buildifier: disable=bzl-visibility
load("//pycross/private:proxy.bzl", "pycross_file_proxy", "pycross_thin_library_proxy")

# buildifier: disable=bzl-visibility
load("//pycross/private:pruned.bzl", "pycross_pruned_artifact")

# buildifier: disable=bzl-visibility
load("//pycross/private:wheel_dir.bzl", "pycross_wheel_dir")

# buildifier: disable=bzl-visibility
load("//pycross/private:wheel_library.bzl", "pycross_wheel_library")

_DECLARED = "[linux/x86_64 py3.12 glibc<=2.28]"

def _sentinel(name, artifact, package = "example@1.0.0", workspace = "uv", is_root = True):
    util.helper_target(
        pycross_pruned_artifact,
        name = name,
        artifact = artifact,
        package = package,
        workspace = workspace,
        declared = _DECLARED,
        is_root = is_root,
    )
    return ":" + name

def _expect_failure(name, target, required, forbidden = ()):
    def _impl(env, t):
        failures = env.expect.that_target(t).failures()
        for substr in required:
            failures.contains_predicate(matching.str_matches("*" + substr + "*"))
        failures.not_contains_predicate(matching.str_matches("*{}*"))
        for substr in forbidden:
            failures.not_contains_predicate(matching.str_matches("*" + substr + "*"))

    analysis_test(
        name = name,
        target = target,
        expect_failure = True,
        impl = _impl,
    )

def _test_pruned_wheel_fails(name):
    s = _sentinel(name + "_sentinel", "wheel")
    _expect_failure(
        name,
        s,
        required = [
            "Package 'example@1.0.0' in workspace 'uv': the best-matching wheel was excluded by pycross.environment()",
            "active target: cp",
            "workspace environments: " + _DECLARED,
            "include it in workspace 'uv' (`environments = [...]`)",
            "pass `environments = []` to opt out",
        ],
        forbidden = [
            "build_mode",
            "dependency module",
        ],
    )

def _test_pruned_sdist_fails(name):
    s = _sentinel(name + "_sentinel", "sdist")
    _expect_failure(
        name,
        s,
        required = [
            "Package 'example@1.0.0' in workspace 'uv': source distribution build was excluded by pycross.environment()",
            "active target: cp",
            "workspace environments: " + _DECLARED,
            'set `build_mode = "always"` on the package',
        ],
        forbidden = ["dependency module"],
    )

def _test_dep_module_pruned_wheel_fails(name):
    s = _sentinel(name + "_sentinel", "wheel", package = "greenlet@3.5.3", workspace = "sub_uv", is_root = False)
    _expect_failure(
        name,
        s,
        required = [
            "Package 'greenlet@3.5.3' in workspace 'sub_uv': the best-matching wheel was excluded by pycross.environment()",
            "active target: cp",
            "workspace environments: " + _DECLARED,
            "Workspace 'sub_uv' belongs to a dependency module",
            "Add a matching pycross.environment() in the root MODULE.bazel",
        ],
        forbidden = [
            "environments = []",
            "build_mode",
        ],
    )

def _test_dep_module_pruned_sdist_fails(name):
    s = _sentinel(name + "_sentinel", "sdist", package = "greenlet@3.5.3", workspace = "sub_uv", is_root = False)
    _expect_failure(
        name,
        s,
        required = [
            "Package 'greenlet@3.5.3' in workspace 'sub_uv': source distribution build was excluded by pycross.environment()",
            "Workspace 'sub_uv' belongs to a dependency module",
        ],
        forbidden = [
            "environments = []",
            "build_mode",
        ],
    )

def _test_file_proxy_fails_with_sdist_message(name):
    s = _sentinel(name + "_sentinel", "sdist")
    util.helper_target(pycross_file_proxy, name = name + "_subject", actual = s)
    _expect_failure(
        name,
        name + "_subject",
        required = ["Package 'example@1.0.0' in workspace 'uv': source distribution build was excluded"],
    )

def _test_wheel_library_fails_with_wheel_message(name):
    s = _sentinel(name + "_sentinel", "wheel")
    util.helper_target(
        pycross_wheel_library,
        name = name + "_subject",
        package_name = "example",
        package_version = "1.0.0",
        wheel = s,
    )
    _expect_failure(
        name,
        name + "_subject",
        required = ["Package 'example@1.0.0' in workspace 'uv': the best-matching wheel was excluded"],
    )

def _test_wheel_dir_fails_with_wheel_message(name):
    s = _sentinel(name + "_sentinel", "wheel")
    util.helper_target(
        pycross_wheel_dir,
        name = name + "_subject",
        package = "example@1.0.0",
        src = s,
        whldir_name = "example-1.0.0.whldir",
    )
    _expect_failure(
        name,
        name + "_subject",
        required = ["Package 'example@1.0.0' in workspace 'uv': the best-matching wheel was excluded"],
    )

def _test_thin_library_proxy_fails_with_wheel_message(name):
    s = _sentinel(name + "_sentinel", "wheel")
    util.helper_target(pycross_thin_library_proxy, name = name + "_subject", actual = s)
    _expect_failure(
        name,
        name + "_subject",
        required = ["Package 'example@1.0.0' in workspace 'uv': the best-matching wheel was excluded"],
    )

def _test_unselected_pruned_branch_succeeds(name):
    s = _sentinel(name + "_sentinel", "wheel")
    util.helper_target(
        pycross_file_proxy,
        name = name + "_subject",
        actual = select({
            "@platforms//os:none": s,
            "//conditions:default": "//tests/analysis:test-1.0-py3-none-any.whl",
        }),
    )
    analysis_test(
        name = name,
        target = name + "_subject",
        impl = lambda env, target: env.expect.that_target(target).default_outputs().contains_at_least_predicates([
            matching.file_basename_equals("test-1.0-py3-none-any.whl"),
        ]),
    )

def pruned_environment_test_suite(name):
    """Register analysis tests for `pycross_pruned_artifact` sentinels.

    Args:
        name: Name of the generated `test_suite` target.
    """
    test_suite(
        name = name,
        tests = [
            _test_pruned_wheel_fails,
            _test_pruned_sdist_fails,
            _test_dep_module_pruned_wheel_fails,
            _test_dep_module_pruned_sdist_fails,
            _test_file_proxy_fails_with_sdist_message,
            _test_wheel_library_fails_with_wheel_message,
            _test_wheel_dir_fails_with_wheel_message,
            _test_thin_library_proxy_fails_with_wheel_message,
            _test_unselected_pruned_branch_succeeds,
        ],
    )
