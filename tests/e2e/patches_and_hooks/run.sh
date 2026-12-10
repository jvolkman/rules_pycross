#!/bin/bash
set -euo pipefail

bazel test "$@" //... --test_output=errors

# Verify desugared post_install_patches runs in a separate PycrossPatchWheel
# action rather than inside PycrossWheelInstall or PycrossPep517Build (keeping
# sdist compilation decoupled from wheel-patch edits).
patch_actions=$(bazel aquery "$@" \
  'mnemonic("PycrossPatchWheel", deps(//tests:test_setproctitle))' \
  --output=text 2>/dev/null | grep -c "^action " || true)
if [[ "$patch_actions" != 1 ]]; then
  echo "Expected 1 PycrossPatchWheel action for setproctitle, got ${patch_actions}"
  exit 1
fi

install_args=$(bazel aquery "$@" \
  'mnemonic("PycrossWheelInstall", deps(//tests:test_setproctitle))' \
  --output=text 2>/dev/null)
if ! grep -q "^action " <<<"$install_args"; then
  echo "Expected at least 1 PycrossWheelInstall action for test_setproctitle"
  exit 1
fi
if grep -q "setproctitle-postinstall.patch" <<<"$install_args"; then
  echo "Expected post_install_patches to run in PycrossPatchWheel, not PycrossWheelInstall"
  exit 1
fi

build_args=$(bazel aquery "$@" \
  'mnemonic("PycrossPep517Build", deps(//tests:test_setproctitle))' \
  --output=text 2>/dev/null)
if ! grep -q "^action " <<<"$build_args"; then
  echo "Expected at least 1 PycrossPep517Build action for test_setproctitle"
  exit 1
fi
if grep -q "setproctitle-postinstall.patch" <<<"$build_args"; then
  echo "Expected sdist PycrossPep517Build action to be decoupled from wheel patches"
  exit 1
fi

echo "patches_and_hooks action-separation checks passed."
