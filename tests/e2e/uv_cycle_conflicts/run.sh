#!/bin/bash
set -euo pipefail

# Verify all cycle + conflict runtime imports and diamond combinations.
bazel test "$@" //... --test_output=errors

# Verify variant reset deduplicates wheel installs across cpu_only and gpu_only:
# - Pure-wheel cycle (cyc-p <-> cyc-q) and its caller (above) each install once.
# - In the mixed cycle (cyc-x <-> cyc-y), both cyc-y (Tier 1 full-closure reset)
#   and cyc-x (Tier 2 install-only reset despite its variant-gated iniconfig dep)
#   install once.
# - Each iniconfig fork installs once.
installs=$(bazel aquery "$@" 'mnemonic("PycrossWheelInstall", deps(//...))' \
  --output=text 2>/dev/null | grep "^  Outputs:")

assert_installs() {
  local pattern="$1"
  local expected="$2"
  local count
  count=$(grep -c "${pattern} (TreeArtifact)" <<<"$installs" || true)
  if [[ "$count" != "$expected" ]]; then
    echo "Expected ${expected} install(s) matching ${pattern}, got ${count}:"
    echo "$installs"
    exit 1
  fi
}

assert_installs "pypi__local_above_1_0_0_[^/]*/install" 1
assert_installs "pypi__local_cyc_p_1_0_0_[^/]*/install" 1
assert_installs "pypi__local_cyc_q_1_0_0_[^/]*/install" 1
assert_installs "pypi__local_cyc_y_1_0_0_[^/]*/install" 1
assert_installs "pypi__local_cyc_x_1_0_0_[^/]*/install" 1
assert_installs "pypi_iniconfig_1_1_1_[^/]*/install" 1
assert_installs "pypi_iniconfig_2_0_0_[^/]*/install" 1

total=$(wc -l <<<"$installs" | tr -d ' ')
if [[ "$total" != 7 ]]; then
  echo "Expected 7 total PycrossWheelInstall actions, got ${total}:"
  echo "$installs"
  exit 1
fi

echo "Cycle + conflict variant reset tests passed."
