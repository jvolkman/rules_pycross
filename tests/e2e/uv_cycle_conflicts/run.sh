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
installs_aquery=$(bazel aquery "$@" 'mnemonic("PycrossWheelInstall", deps(//...))' \
  --output=text 2>/dev/null)
installs=$(grep "^  Outputs:" <<<"$installs_aquery")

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

assert_installs "w_above_[0-9a-f]\{8\}/i" 1
assert_installs "w_cyc_p_[0-9a-f]\{8\}/i" 1
assert_installs "w_cyc_q_[0-9a-f]\{8\}/i" 1
assert_installs "w_cyc_y_[0-9a-f]\{8\}/i" 1
assert_installs "w_cyc_x_[0-9a-f]\{8\}/i" 1
assert_installs "w_iniconfig_[0-9a-f]\{8\}/i" 2
for whl in "iniconfig-1\.1\.1-" "iniconfig-2\.0\.0-"; do
  if ! grep -q "$whl" <<<"$installs_aquery"; then
    echo "Expected wheel ${whl} in cycle+conflict installs, got:"
    echo "$installs_aquery" | grep -E "^  (Inputs|Outputs):"
    exit 1
  fi
done

total=$(wc -l <<<"$installs" | tr -d ' ')
if [[ "$total" != 7 ]]; then
  echo "Expected 7 total PycrossWheelInstall actions, got ${total}:"
  echo "$installs"
  exit 1
fi

echo "Cycle + conflict variant reset tests passed."
