#!/bin/bash
set -euo pipefail

bazel test "$@" //... --test_output=errors

# Cross-workspace dedup & isolation:
# - ws_a and ws_b apply identical uv.wheel patches/excludes to pygments -> 1 shared _w_ install.
# - ws_c leaves pygments unpatched -> 1 distinct plain install (2 total pygments installs).
# - All 3 workspaces share 1 patched local_wheels cowsay install via workspace = "*".
installs=$(bazel aquery "$@" \
  'mnemonic("PycrossWheelInstall", deps(//:test_ws_a + //:test_ws_b + //:test_ws_c))' \
  --output=text 2>/dev/null | grep "^  Outputs:")

pygments_total=$(grep -c "pypi_pygments_[^/]*/install (TreeArtifact)" <<<"$installs" || true)
pygments_custom=$(grep -c "pypi_pygments_[^/]*_w_[0-9a-f]\{8\}/install (TreeArtifact)" <<<"$installs" || true)
if [[ "$pygments_total" != 2 || "$pygments_custom" != 1 ]]; then
  echo "Expected 2 pygments installs (1 shared patched _w_ across ws_a/ws_b + 1 plain for ws_c), got total=${pygments_total}, custom=${pygments_custom}:"
  echo "$installs"
  exit 1
fi

cowsay_total=$(grep -c "pypi__local_cowsay_[^/]*/install (TreeArtifact)" <<<"$installs" || true)
cowsay_custom=$(grep -c "pypi__local_cowsay_[^/]*_w_[0-9a-f]\{8\}/install (TreeArtifact)" <<<"$installs" || true)
if [[ "$cowsay_total" != 1 || "$cowsay_custom" != 1 ]]; then
  echo "Expected 1 shared patched local cowsay install across all 3 workspaces, got total=${cowsay_total}, custom=${cowsay_custom}:"
  echo "$installs"
  exit 1
fi

echo "wheel_patches cross-workspace sharing and isolation checks passed."
