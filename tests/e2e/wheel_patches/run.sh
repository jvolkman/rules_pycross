#!/bin/bash
set -euo pipefail

# Remote wheel repos stay hidden from `bazel query`, while remote wheel patch
# files are exposed directly and local wheel repos stay eager (preserving
# repo-rule watching of local wheel patches at fetch time). Do not forward "$@"
# (CI passes --config=remote).
query_deps="$(bazel query 'deps(//:test_ws_a)')"
if grep -qE 'w_pygments_[0-9a-f]{8}' <<<"$query_deps"; then
  echo "ERROR: bazel query unexpectedly referenced remote w_pygments repo" >&2
  exit 1
fi
for expected in \
  '//patches:pygments_add_module.patch' \
  'w_cowsay_[0-9a-f]{8}//:cowsay-6\.1-py3-none-any\.whl'; do
  if ! grep -qE "$expected" <<<"$query_deps"; then
    echo "ERROR: bazel query did not include expected dependency matching '$expected'" >&2
    exit 1
  fi
done

bazel test "$@" //... --test_output=errors

# Cross-workspace dedup & isolation:
# - ws_a and ws_b apply identical uv.wheel patches/excludes to pygments -> 1 shared _w_ install.
# - ws_c leaves pygments unpatched -> 1 distinct plain install (2 total pygments installs).
# - All 3 workspaces share 1 patched local_wheels cowsay install via workspace = "*".
installs=$(bazel aquery "$@" \
  'mnemonic("PycrossWheelInstall", deps(//:test_ws_a + //:test_ws_b + //:test_ws_c))' \
  --output=text 2>/dev/null | grep "^  Outputs:")

pygments_total=$(grep -c "w_pygments_[0-9a-f]\{8\}/i (TreeArtifact)" <<<"$installs" || true)
if [[ "$pygments_total" != 2 ]]; then
  echo "Expected 2 pygments installs (1 shared patched across ws_a/ws_b + 1 plain for ws_c), got total=${pygments_total}:"
  echo "$installs"
  exit 1
fi

cowsay_total=$(grep -c "w_cowsay_[0-9a-f]\{8\}/i (TreeArtifact)" <<<"$installs" || true)
if [[ "$cowsay_total" != 1 ]]; then
  echo "Expected 1 shared patched local cowsay install across all 3 workspaces, got total=${cowsay_total}:"
  echo "$installs"
  exit 1
fi

echo "wheel_patches cross-workspace sharing and isolation checks passed."
