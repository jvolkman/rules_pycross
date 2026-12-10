#!/bin/bash
set -euo pipefail

bazel test "$@" //... --test_output=errors

# Cross-workspace dedup: `shared` and `standalone` are separate uv.workspace()
# declarations. Uncustomized wheels (six, attrs) must produce a single shared
# PycrossWheelInstall action, while `regex` (which has install_exclude_globs in
# `shared` only) must produce two distinct installs (one plain, one `_w_`).
installs=$(bazel aquery "$@" \
  'mnemonic("PycrossWheelInstall", deps(//:test_cross_repo + //:test_standalone_cross_repo))' \
  --output=text 2>/dev/null | grep "^  Outputs:")

for pkg in "pypi_six_[^/]*/install" "pypi_attrs_[^/]*/install"; do
  count=$(grep -c "${pkg} (TreeArtifact)" <<<"$installs" || true)
  if [[ "$count" != 1 ]]; then
    echo "Expected 1 shared install matching ${pkg} across workspaces, got ${count}:"
    echo "$installs"
    exit 1
  fi
done

regex_custom=$(grep -c "pypi_regex_[^/]*_w_[0-9a-f]\{8\}/install (TreeArtifact)" <<<"$installs" || true)
regex_total=$(grep -c "pypi_regex_[^/]*/install (TreeArtifact)" <<<"$installs" || true)
if [[ "$regex_total" != 2 || "$regex_custom" != 1 ]]; then
  echo "Expected 2 distinct regex installs (1 plain + 1 customized _w_), got total=${regex_total}, custom=${regex_custom}:"
  echo "$installs"
  exit 1
fi

# Verify runtime effect of the customized vs plain wheel repos: `test_regex.py`
# must be excluded in `shared` (@lock_a) and present in `standalone` (@lock_standalone_a).
bazel build "$@" @lock_a//regex:pkg @lock_standalone_a//regex:pkg >/dev/null
shared_regex_dir=$(bazel cquery "$@" @lock_a//regex:pkg --output=files 2>/dev/null)
standalone_regex_dir=$(bazel cquery "$@" @lock_standalone_a//regex:pkg --output=files 2>/dev/null)
if find "$shared_regex_dir" -name "test_regex.py" | grep -q .; then
  echo "Expected test_regex.py to be excluded from @lock_a//regex:pkg ($shared_regex_dir)"
  exit 1
fi
if ! find "$standalone_regex_dir" -name "test_regex.py" | grep -q .; then
  echo "Expected test_regex.py to remain in @lock_standalone_a//regex:pkg ($standalone_regex_dir)"
  exit 1
fi

echo "Cross-workspace shared wheel install checks passed."
