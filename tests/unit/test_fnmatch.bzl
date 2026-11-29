"""Unit tests for Starlark fnmatch glob matching in fnmatch.bzl."""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:util.bzl", "util")

# buildifier: disable=bzl-visibility
load("//pycross/private:fnmatch.bzl", "compile_glob", "fnmatchcase", "match_compiled_glob")

def _unit_test(name, impl):
    util.helper_target(native.filegroup, name = name + "_subject", srcs = [])
    analysis_test(name = name, target = name + "_subject", impl = impl)

# buildifier: disable=unused-variable
def _test_fnmatchcase_fast_paths_impl(env, target):
    cases = [
        ("soundfile.py", "soundfile.py", True),
        ("SoundFile.py", "soundfile.py", False),
        ("anything/here", "*", True),
        ("anything/here", "**", True),
        ("", "*", True),
        ("tests/sub.py", "tests/*", True),
        ("tests/sub.py", "tests/**", True),
        ("other/sub.py", "tests/*", False),
        ("foo.pyc", "*.pyc", True),
        ("dir/foo.pyc", "*.pyc", True),
        ("foo.py", "*.pyc", False),
        ("abc", "*b*", True),
        ("ac", "*b*", False),
        ("test_foo.py", "test_*.py", True),
        ("a/b/c.py", "a/*.py", True),
        ("foo/x/bar.py", "foo/**/bar.py", True),
        ("foo/bar.py", "foo/**/bar.py", False),
    ]
    for s, pat, expected in cases:
        env.expect.that_bool(fnmatchcase(s, pat)).equals(expected)
        env.expect.that_bool(match_compiled_glob(s, compile_glob(pat))).equals(expected)

def _test_fnmatchcase_fast_paths(name):
    _unit_test(name, _test_fnmatchcase_fast_paths_impl)

# buildifier: disable=unused-variable
def _test_fnmatchcase_wildcards_and_char_classes_impl(env, target):
    cases = [
        ("foo", "f?o", True),
        ("fooo", "f?o", False),
        ("a/b", "a?b", True),
        ("a", "[abc]", True),
        ("d", "[abc]", False),
        ("d", "[!abc]", True),
        ("a", "[!abc]", False),
        ("]", "[]a]", True),
        ("a", "[]a]", True),
        ("b", "[]a]", False),
        ("]", "[!]]", False),
        ("a", "[!]]", True),
        ("-", "[-a]", True),
        ("-", "[a-]", True),
        ("m", "[a-z]", True),
        ("A", "[a-z]", False),
        ("m", "[z-a]", False),
        ("-", "[z-a]", False),
        ("[a", "[a", True),
        ("[]", "[]", True),
        ("[!]", "[!]", True),
        ("-", "[a-b-c]", True),
        ("a_x_b_y_c", "a*b*c", True),
        ("a_x_c", "a*b*c", False),
    ]
    for s, pat, expected in cases:
        env.expect.that_bool(fnmatchcase(s, pat)).equals(expected)

def _test_fnmatchcase_wildcards_and_char_classes(name):
    _unit_test(name, _test_fnmatchcase_wildcards_and_char_classes_impl)

def fnmatch_test_suite(name):
    test_suite(
        name = name,
        tests = [
            _test_fnmatchcase_fast_paths,
            _test_fnmatchcase_wildcards_and_char_classes,
        ],
    )
