#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")"

if [[ "$(uname -s)" != "Linux" || "$(uname -m)" != "x86_64" ]]; then
  echo "Skipping environments e2e test on non-linux/x86_64 host."
  exit 0
fi

expect_build_fail() {
  local patterns="$1"
  shift
  local out
  if out="$(bazel build --experimental_convenience_symlinks=ignore "$@" 2>&1)"; then
    echo "ERROR: expected bazel build $* to fail" >&2
    exit 1
  fi
  if grep -qF '{}' <<< "$out"; then
    echo "ERROR: unformatted placeholder '{}' in error for bazel build $*:" >&2
    echo "$out" >&2
    exit 1
  fi
  local pat
  while IFS= read -r pat; do
    [[ -z "$pat" ]] && continue
    if [[ "$pat" == "!"* ]]; then
      local bad="${pat#!}"
      if [[ "$out" == *"$bad"* ]]; then
        echo "ERROR: unexpected text '$bad' in error for bazel build $*:" >&2
        echo "$out" >&2
        exit 1
      fi
    elif [[ "$out" != *"$pat"* ]]; then
      echo "ERROR: missing expected text '$pat' in error for bazel build $*:" >&2
      echo "$out" >&2
      exit 1
    fi
  done <<< "$patterns"
}

pyinfo_summary() {
  local target="$1"
  shift
  local expr='(lambda py: "\n".join(["src:" + f.short_path for f in sorted(py.transitive_sources.to_list(), key = lambda f: f.short_path)] + ["imp:" + i for i in sorted(py.imports.to_list())] + ["shlib:" + str(py.uses_shared_libraries), "py3:" + str(py.has_py3_only_sources), "py2:" + str(py.has_py2_only_sources)]))([v for k, v in providers(target).items() if k == "PyInfo" or k.endswith("%PyInfo")][0])'
  bazel cquery "$@" "$target" --output=starlark --starlark:expr="$expr"
}

# 1. Verify bazel query on the linux-only workspace fetches only winning
#    manylinux wheels (no macOS/musl/Windows/cp39 wheels, no covered sdist build
#    repos, and no raw sdist archive repos) and points pruned branches at
#    per-spoke sentinel targets. Do not forward "$@" to query (CI passes --config=remote).
echo "Checking filtered bazel query..."
uv_query="$(bazel query 'deps(@uv//click:pkg + @uv//greenlet:pkg + @uv//greenlet:wheel + @uv//colorama:pkg + @uv//tomli:pkg)')"
for forbidden in 'uv__sdist_greenlet' 'uv__sdist_click' 'uv__sdist_colorama' 'uv__sdist_tomli'; do
  if grep -qF "$forbidden" <<< "$uv_query"; then
    echo "ERROR: filtered query unexpectedly referenced $forbidden" >&2
    exit 1
  fi
done
if grep -qE '(greenlet|click|colorama|tomli)-[^[:space:]]+\.tar\.gz' <<< "$uv_query"; then
  echo "ERROR: filtered query unexpectedly referenced raw sdist archive repos" >&2
  exit 1
fi
for required in \
  'uv__pkg_greenlet//:_pruned_wheel' \
  'uv__pkg_greenlet//:_pruned_sdist'; do
  if ! grep -qF "$required" <<< "$uv_query"; then
    echo "ERROR: filtered query missing expected sentinel $required" >&2
    exit 1
  fi
done
click_sentinels="$(bazel query 'kind("pycross_pruned_artifact", @@rules_pycross++uv+uv__pkg_click//:all)')"
if [[ -n "$click_sentinels" ]]; then
  echo "ERROR: single-universal click spoke unexpectedly emitted sentinels: $click_sentinels" >&2
  exit 1
fi
queried_greenlet="$(grep -oE 'greenlet-[^[:space:]]+\.whl' <<< "$uv_query" | sort -u || true)"
if ! grep -q 'greenlet-3\.5\.3-cp314-cp314-manylinux_2_24_x86_64' <<< "$queried_greenlet"; then
  echo "ERROR: expected manylinux greenlet 3.5.3 wheel in query; got: $queried_greenlet" >&2
  exit 1
fi
if grep -qE 'macosx|musllinux|win_amd64|cp39' <<< "$queried_greenlet"; then
  echo "ERROR: filtered query unexpectedly referenced excluded greenlet wheels: $queried_greenlet" >&2
  exit 1
fi

# 2. Verify raw sdist archive repos remain live so explicit `:sdist` targets,
#    wildcard builds (`:all`), and target-pattern `bazel fetch` still succeed.
echo "Checking raw :sdist targets and wildcard builds..."
uv_sdist_query="$(bazel query 'deps(@uv//click:sdist)')"
if ! grep -qE 'click-8\.4\.1\.tar\.gz' <<< "$uv_sdist_query"; then
  echo "ERROR: expected @uv//click:sdist to keep pointing at raw archive repo" >&2
  exit 1
fi
if grep -qF '_pruned_sdist' <<< "$uv_sdist_query"; then
  echo "ERROR: @uv//click:sdist unexpectedly referenced _pruned_sdist" >&2
  exit 1
fi
bazel build "$@" --experimental_convenience_symlinks=ignore --nobuild @uv//click:all @uv//greenlet:sdist @uv//click:sdist
bazel fetch @uv//click:all

# 3. Verify `bazel mod show_extension` and `bazel fetch --repo` omit covered
#    sdist build repos and wheels pruned by every workspace (greenlet 3.2.5 cp39),
#    while `build_mode = "always"` keeps `click`'s sdist repo even though `click`
#    has a `py3-none-any` wheel.
echo "Checking declared extension repositories..."
ext_repos="$(bazel mod show_extension @rules_pycross//pycross/extensions:uv.bzl%uv | grep -E '^[[:space:]]*- ')"
# `pycross_internal_deps__sdist_installer` proves rules_pycross's internal
# workspace stays unfiltered end-to-end: all of its packages are single
# universal wheels, so checking for sentinel targets on its spokes would pass
# even if filtering were accidentally enabled (unlike `uv__sdist_click` below).
for required in \
  'pycross_internal_deps__sdist_installer' \
  'uv__sdist_regex' \
  'uv_always__sdist_click' \
  'uv_unfiltered__sdist_greenlet'; do
  if ! grep -qF "$required" <<< "$ext_repos"; then
    echo "ERROR: expected extension to declare $required" >&2
    exit 1
  fi
done
for forbidden in 'uv__sdist_greenlet' 'uv__sdist_click' 'uv_always__sdist_greenlet'; do
  if grep -qF "$forbidden" <<< "$ext_repos"; then
    echo "ERROR: extension unexpectedly declared pruned sdist repo $forbidden" >&2
    exit 1
  fi
done
# `w_greenlet_373d4f3d` and `w_greenlet_abb989fb` are greenlet 3.5.3/3.2.5 cp314
# manylinux; `uv_unfiltered` also keeps 3.5.3 macosx/musllinux/win_amd64, and
# `uv_both` keeps 3.2.5 macosx. No workspace keeps greenlet 3.2.5 cp39, so only
# 6 of the 7 greenlet wheels across both lock files are declared.
greenlet_repos="$(grep -oE '\bw_greenlet_[0-9a-f]+\b' <<< "$ext_repos" | sort -u)"
greenlet_count="$(wc -l <<< "$greenlet_repos" | tr -d ' ')"
if [[ "$greenlet_count" -ne 6 ]]; then
  echo "ERROR: expected 6 declared w_greenlet_* repos (7th is pruned 3.2.5 cp39); got $greenlet_count:" >&2
  echo "$greenlet_repos" >&2
  exit 1
fi
if bazel fetch --repo=@@rules_pycross++uv+uv__sdist_greenlet__3_5_3 >/dev/null 2>&1; then
  echo "ERROR: expected bazel fetch --repo on pruned uv__sdist_greenlet__3_5_3 to fail" >&2
  exit 1
fi

# 4. Verify dependency-module workspace ignores its own `dep_win` list and
#    inherits root's ["*"] (linux + mac), using single-branch regexes (`[^,}]*`)
#    because `bazel query --output=build` prints `select()` on one line.
echo "Checking submodule inheritance, build_mode=always, and isolation..."
sub_defs="$(bazel query --output=build 'kind("alias", @env_submod//:greenlet + @@rules_pycross++uv+sub_uv__pkg_greenlet//:all)' | awk '/_wheel_sel/,/^\)/')"
uv_defs="$(bazel query --output=build 'kind("alias", @@rules_pycross++uv+uv__pkg_greenlet//:all)' | awk '/_wheel_sel/,/^\)/')"
both_defs="$(bazel query --output=build 'kind("alias", @@rules_pycross++uv+uv_both__pkg_greenlet//:all)' | awk '/_wheel_sel/,/^\)/')"
always_click_defs="$(bazel query --output=build 'kind("alias", @@rules_pycross++uv+uv_always__pkg_click//:all)' | awk '/_wheel_sel/,/^\)/')"

if ! grep -qE 'macosx_11_0_universal2[^,}]*w_greenlet_' <<< "$sub_defs"; then
  echo "ERROR: expected sub_uv to inherit mac wheel from root [*]; got:" >&2
  echo "$sub_defs" >&2
  exit 1
fi
if ! grep -qE 'win_amd64[^,}]*:_pruned_wheel' <<< "$sub_defs"; then
  echo "ERROR: expected sub_uv to ignore dep_win and prune win_amd64; got:" >&2
  echo "$sub_defs" >&2
  exit 1
fi
if ! grep -qE 'macosx_11_0_universal2[^,}]*w_greenlet_' <<< "$both_defs"; then
  echo "ERROR: expected uv_both to keep mac wheel" >&2
  exit 1
fi
if ! grep -qE 'macosx_11_0_universal2[^,}]*:_pruned_wheel' <<< "$uv_defs"; then
  echo "ERROR: expected narrowed uv workspace to keep mac wheel pruned alongside uv_both" >&2
  exit 1
fi
if ! grep -qF 'uv_always__sdist_click' <<< "$always_click_defs"; then
  echo "ERROR: expected uv_always click to keep sdist repo under build_mode = always" >&2
  exit 1
fi
if grep -qF '_pruned_sdist' <<< "$always_click_defs"; then
  echo "ERROR: expected uv_always click not to prune sdist under build_mode = always" >&2
  exit 1
fi

# 5. Verify environments = [] opt-out keeps win_amd64, greenlet's sdist repo,
#    and emits no sentinel targets at all.
echo "Checking environments = [] opt-out..."
unfiltered_defs="$(bazel query --output=build 'kind("alias", @@rules_pycross++uv+uv_unfiltered__pkg_greenlet//:all)' | awk '/_wheel_sel/,/^\)/')"
if ! grep -qE 'win_amd64[^,}]*w_greenlet_' <<< "$unfiltered_defs"; then
  echo "ERROR: expected uv_unfiltered to keep real win_amd64 wheel repo" >&2
  exit 1
fi
if ! grep -q 'uv_unfiltered__sdist_greenlet' <<< "$unfiltered_defs"; then
  echo "ERROR: expected uv_unfiltered to keep greenlet sdist repo" >&2
  exit 1
fi
unfiltered_sentinels="$(bazel query 'kind("pycross_pruned_artifact", @@rules_pycross++uv+uv_unfiltered__pkg_greenlet//:all)')"
if [[ -n "$unfiltered_sentinels" ]]; then
  echo "ERROR: uv_unfiltered unexpectedly emitted sentinels: $unfiltered_sentinels" >&2
  exit 1
fi

# 6. Verify declared-environment tests, always-build regex sdist, multi-env
#    modules_mapping with transitive enabled, and PyInfo parity vs unfiltered.
echo "Running declared-environment test and PyInfo parity checks..."
bazel test "$@" --experimental_convenience_symlinks=ignore //:test_env
bazel build "$@" --experimental_convenience_symlinks=ignore @uv//:modules_mapping
bazel build "$@" --experimental_convenience_symlinks=ignore --nobuild @uv_both//:modules_mapping --platforms=//:osx_arm64
bazel build "$@" --experimental_convenience_symlinks=ignore --nobuild @env_submod//:greenlet --platforms=//:osx_arm64

compare_pyinfo() {
  local pkg="$1"
  shift
  local filtered unfiltered
  filtered="$(pyinfo_summary "@uv_both//${pkg}:pkg" "$@")"
  unfiltered="$(pyinfo_summary "@uv_unfiltered//${pkg}:pkg" "$@")"
  if ! grep -q '^src:' <<< "$filtered"; then
    echo "ERROR: empty PyInfo summary for @uv_both//${pkg}:pkg $*" >&2
    exit 1
  fi
  diff -u <(printf '%s\n' "$filtered") <(printf '%s\n' "$unfiltered")
}

for pkg in click greenlet; do
  compare_pyinfo "$pkg"
  compare_pyinfo "$pkg" --platforms=//:osx_arm64
done

# 7. Pure-Python unpruned wheels still build on undeclared platforms, while
#    pruned native wheels and covered sdist builds fail loudly with interpolated
#    package, workspace, active target, and active environment details.
echo "Checking unpruned pure-Python and pruned failure paths..."
bazel build "$@" --experimental_convenience_symlinks=ignore --nobuild @uv//click:pkg --platforms=//:osx_arm64

expect_build_fail $'Package \'greenlet@3.5.3\' in workspace \'uv\': the best-matching wheel was excluded by pycross.environment()\nactive target: cp3.14\nmacosx_\nworkspace environments: [linux/x86_64 py3.14\n!osx/aarch64\n!dependency module' \
  "$@" @uv//greenlet:pkg --platforms=//:osx_arm64

expect_build_fail $'Package \'greenlet@3.5.3\' in workspace \'uv\': the best-matching wheel was excluded by pycross.environment()\nmacosx_' \
  "$@" @uv//greenlet:wheel --platforms=//:osx_arm64

expect_build_fail $'Package \'greenlet@3.5.3\' in workspace \'uv\': the best-matching wheel was excluded by pycross.environment()\nmusllinux_' \
  "$@" @uv//greenlet:pkg --@rules_python//python/config_settings:py_linux_libc=musl

expect_build_fail $'Package \'greenlet@3.5.3\' in workspace \'uv\': source distribution build was excluded by pycross.environment()\nmanylinux_2_17_x86_64\nbuild_mode = "always"' \
  "$@" @uv//greenlet:pkg --@rules_pycross//pycross/settings:glibc_version=2.17

expect_build_fail $'Package \'greenlet@3.5.3\' in workspace \'uv_no_sdist\': the best-matching wheel was excluded by pycross.environment()\nmacosx_' \
  "$@" @uv_no_sdist//greenlet:maybe --platforms=//:osx_arm64

expect_build_fail $'Package \'greenlet@3.5.3\' in workspace \'sub_uv\': the best-matching wheel was excluded by pycross.environment()\nwin_amd64\nlinux/x86_64\nosx/aarch64\nWorkspace \'sub_uv\' belongs to a dependency module\n!environments = []\n!build_mode' \
  "$@" @env_submod//:greenlet --platforms=//:win_amd64

echo "All environment pruning e2e checks passed."
