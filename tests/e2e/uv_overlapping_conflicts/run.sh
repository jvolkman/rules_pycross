#!/bin/bash
set -euo pipefail

# `cpu_only` needs no flags.
bazel test "$@" //:test_cpu_only --test_output=errors

# `runtime` selects with a flag. Selecting `gpu` leaves the second set
# unselected, which must not make the select ambiguous.
bazel test "$@" //:test_runtime_cpu //:test_gpu_only_pytest //:test_gpu_dev_pytest --@runtime//_variants:extra_cpu=True --test_output=errors

# Two configurations of one package in one binary.
bazel test "$@" //:test_diamond --@runtime//_variants:extra_cpu=True --test_output=errors
bazel test "$@" //:test_runtime_gpu --@runtime//_variants:extra_gpu=True --test_output=errors

# Without a flag, `runtime` fails with the first set's message.
if out=$(bazel build "$@" //:test_runtime_cpu 2>&1); then
  echo "Expected //:test_runtime_cpu to fail without flags!"
  exit 1
fi
if [[ "$out" != *"Set one of the _variants flags on your pycross repo: extra_cpu, extra_gpu"* ]]; then
  echo "Unexpected error message:"
  echo "$out"
  exit 1
fi
# Shared wheel installs deduplicate across every repo configuration, including
# pytest (whose deps are variant-gated, via Tier 2 install-only reset).
installs_aquery=$(bazel aquery "$@" 'mnemonic("PycrossWheelInstall", deps(//:test_cpu_only + //:test_runtime_cpu + //:test_gpu_only_pytest + //:test_gpu_dev_pytest))' \
  --@runtime//_variants:extra_cpu=True --output=text 2>/dev/null)
installs=$(grep "^  Outputs:" <<<"$installs_aquery")
iniconfig_count=$(grep -c "w_iniconfig_[0-9a-f]\{8\}/i (TreeArtifact)" <<<"$installs" || true)
if [[ "$iniconfig_count" != 2 ]]; then
  echo "Expected 2 distinct iniconfig installs, got ${iniconfig_count}:"
  echo "$installs"
  exit 1
fi
for whl in "iniconfig-1\.1\.1-" "iniconfig-2\.0\.0-"; do
  if ! grep -q "$whl" <<<"$installs_aquery"; then
    echo "Expected wheel ${whl} in overlapping conflict installs, got:"
    echo "$installs_aquery" | grep -E "^  (Inputs|Outputs):"
    exit 1
  fi
done
for pkg in "w_packaging_[0-9a-f]\{8\}/i" "w_pluggy_[0-9a-f]\{8\}/i" "w_pytest_[0-9a-f]\{8\}/i"; do
  count=$(grep -c "${pkg} (TreeArtifact)" <<<"$installs" || true)
  if [[ "$count" != 1 ]]; then
    echo "Expected 1 install of ${pkg}, got ${count}:"
    echo "$installs"
    exit 1
  fi
done

echo "Overlapping conflict tests passed."
