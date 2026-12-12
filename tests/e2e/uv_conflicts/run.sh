#!/bin/bash
set -euo pipefail

# Build all aliases (this verifies the lock repo works without testing the python scripts directly)
# This uses the variant-a flag to satisfy typing-extensions select().
# group-a is the default (via default-groups), so idna doesn't need explicit flags.
bazel build "$@" //... --@project//_variants:extra_variant-a=True

# Test variant A
echo "Testing Variant A..."
bazel test "$@" //:test_variant_a --@project//_variants:extra_variant-a=True --test_output=errors

# Test variant B
echo "Testing Variant B..."
bazel test "$@" //:test_variant_b --@project//_variants:extra_variant-b=True --test_output=errors

# Test that default-groups makes group-a the default for idna.
# This exercises the default_variants code path in thin_package_repo.bzl:
# the select() should have a //conditions:default entry pointing to idna 3.7.
echo "Testing default group (idna should be 3.7 without flags)..."
bazel test "$@" //:test_default_group --@project//_variants:extra_variant-a=True --test_output=errors

# Verify error without flags for extras (which have no default)
echo "Testing without flags (should fail for extras)..."
if out=$(bazel build "$@" //:test_variant_a 2>&1); then
  echo "Expected //:test_variant_a build to fail without flags!"
  exit 1
fi
if [[ "$out" != *"Set one of"* ]]; then
  echo "Expected error message to contain 'Set one of', got:"
  echo "$out"
  exit 1
fi
if out=$(bazel build "$@" //... 2>&1); then
  echo "Expected //... build to fail without flags!"
  exit 1
fi
if [[ "$out" != *"Set one of"* ]]; then
  echo "Expected //... error message to contain 'Set one of', got:"
  echo "$out"
  exit 1
fi
echo "Failed as expected."

# Verify that under unavailable_package_mode=fail_at_execution without variant flags:
# 1. Analysis (cquery) succeeds for both :pkg and :maybe.
# 2. Execution (build) fails with the same "Set one of" message.
echo "Testing without flags under unavailable_package_mode=fail_at_execution..."
bazel cquery "$@" "@project//typing_extensions:pkg + @project//typing_extensions:maybe" \
  --@rules_pycross//pycross/settings:unavailable_package_mode=fail_at_execution >/dev/null
if out=$(bazel build "$@" @project//typing_extensions:pkg --@rules_pycross//pycross/settings:unavailable_package_mode=fail_at_execution 2>&1); then
  echo "Expected @project//typing_extensions:pkg build to fail at execution without flags!"
  exit 1
fi
if [[ "$out" != *"Set one of"* ]]; then
  echo "Expected fail_at_execution error message to contain 'Set one of', got:"
  echo "$out"
  exit 1
fi
echo "Deferred execution failure without flags passed."

# Verify that when a variant IS selected, a platform where the package's fork
# does not match (Windows for typing-extensions, which has sys_platform != 'win32')
# resolves :pkg and :maybe to //:_empty_library (omitted marker) while keeping
# :wheel on no_match_error (incompatible) rather than failing with unselected-variant.
echo "Testing selected variant on non-matching platform (Windows)..."
win_pkg_deps=$(bazel cquery "$@" "deps(@project//typing_extensions:pkg, 2)" \
  --platforms=//:plat_windows_x86_64 --@project//_variants:extra_variant-a=True 2>/dev/null)
if ! grep -q ":_empty_library" <<<"$win_pkg_deps" || grep -q "no_match_error" <<<"$win_pkg_deps"; then
  echo "Expected @project//typing_extensions:pkg on Windows to resolve to //:_empty_library, got:"
  echo "$win_pkg_deps"
  exit 1
fi
win_wheel_deps=$(bazel cquery "$@" "deps(@project//typing_extensions:wheel, 2)" \
  --platforms=//:plat_windows_x86_64 --@project//_variants:extra_variant-a=True 2>/dev/null)
if ! grep -q "no_match_error" <<<"$win_wheel_deps"; then
  echo "Expected @project//typing_extensions:wheel on Windows to resolve to no_match_error, got:"
  echo "$win_wheel_deps"
  exit 1
fi
bazel cquery "$@" "@project//typing_extensions:maybe" \
  --platforms=//:plat_windows_x86_64 --@project//_variants:extra_variant-a=True >/dev/null
echo "Selected variant on non-matching platform passed."

# Test platform transition: @project_pinned has variant-a pinned via flags on the member import.
# This should resolve typing-extensions 4.11.0 without any --flag arguments,
# both via direct @project_pinned//typing_extensions and via :maybe in all_requirements.
echo "Testing platform transition (variant-a pinned via flags)..."
bazel test "$@" //:test_transition_pinned //:test_transition_pinned_maybe --test_output=errors
echo "Platform transition test passed."

# Test flags-only and settings-only transitions (no constraint_values) and transitioned modules_mapping targets.
echo "Testing flags-only transition and modules_mapping..."
bazel test "$@" //:test_transition_flags_only //:test_transition_settings //:test_transition_str_flags //:test_transition_str_settings //:test_auto_pin --test_output=errors
bazel build "$@" //:transition_modules_mappings
echo "Flags-only transition test passed."

# Test per-repo `//_variants` string_flag on the CLI and via rules_python's py_test(config_settings).
echo "Testing @project//_variants string_flag (CLI and py_test config_settings)..."
bazel test "$@" //:test_variant_a --@project//_variants=extra_variant-a --test_output=errors
bazel test "$@" //:test_variant_b --@project//_variants=extra_variant-b --test_output=errors
bazel test "$@" //:test_config_settings_variant_a //:test_config_settings_variant_b //:test_config_settings_multi_set --test_output=errors
# Target config_settings cleanly overrides a CLI --@project//_variants value.
bazel test "$@" //:test_config_settings_variant_b --@project//_variants=extra_variant-a --test_output=errors

# Shared wheel installs deduplicate across targets that transition @project//_variants,
# including jinja2 (whose deps are conflict-gated, via Tier 2 install-only reset).
installs_aquery=$(bazel aquery "$@" 'mnemonic("PycrossWheelInstall", deps(//:test_config_settings_variant_a + //:test_config_settings_variant_b))' \
  --output=text 2>/dev/null)
installs=$(grep "^  Outputs:" <<<"$installs_aquery")
for pkg in "pypi_idna_3_7_[^/]*/install" "pypi_markupsafe_3_0_4_[^/]*/install" "pypi_jinja2_[^/]*/install"; do
  count=$(grep -c "${pkg} (TreeArtifact)" <<<"$installs" || true)
  if [[ "$count" != 1 ]]; then
    echo "Expected 1 install of ${pkg} across config_settings variants, got ${count}:"
    echo "$installs"
    exit 1
  fi
done
for whl in "idna-3\.7-" "markupsafe-3\.0\.4-"; do
  if ! grep -q "$whl" <<<"$installs_aquery"; then
    echo "Expected wheel ${whl} in config_settings variant installs, got:"
    echo "$installs_aquery" | grep -E "^  (Inputs|Outputs):"
    exit 1
  fi
done

# Unknown variant and conflicting variants in @project//_variants fail cleanly.
if out=$(bazel build "$@" //:test_variant_a --@project//_variants=extra_typo 2>&1); then
  echo "Expected unknown variant in --@project//_variants to fail!"
  exit 1
fi
if [[ "$out" != *"selects unknown variant 'extra_typo'"* ]]; then
  echo "Unexpected error for unknown variant:"
  echo "$out"
  exit 1
fi
if out=$(bazel build "$@" //:test_variant_a --@project//_variants=extra_variant-a,extra_variant-b 2>&1); then
  echo "Expected conflicting variants in --@project//_variants to fail!"
  exit 1
fi
if [[ "$out" != *"Conflicting variants are active simultaneously"* ]]; then
  echo "Unexpected error for conflicting string_flag variants:"
  echo "$out"
  exit 1
fi
echo "@project//_variants string_flag tests passed."

# Test cross-repo and same-repo conflicting-variant extras isolation.
echo "Testing per-repo and per-variant extras isolation..."
bazel test "$@" \
  //:test_extras_cross_repo_alpha \
  //:test_extras_cross_repo_beta \
  //:test_extras_multi_alpha \
  //:test_extras_multi_beta \
  //:test_extras_multi_unselected \
  --test_output=errors

# Verify via aquery that neither beta target nor unselected wrapper pulls in idna@3.7 from alpha's wrapper[v1].
for target in //:test_extras_cross_repo_beta //:test_extras_multi_beta; do
  beta_aquery=$(bazel aquery "$@" "mnemonic(\"PycrossWheelInstall\", deps(${target}))" \
    --output=text 2>/dev/null)
  if grep -q "idna-3\.7-" <<<"$beta_aquery"; then
    echo "Unexpected idna 3.7 install leaked into ${target}:"
    echo "$beta_aquery" | grep -E "^  (Inputs|Outputs):"
    exit 1
  fi
  if ! grep -q "idna-3\.10-" <<<"$beta_aquery"; then
    echo "Expected idna 3.10 install in ${target}, got:"
    echo "$beta_aquery" | grep -E "^  (Inputs|Outputs):"
    exit 1
  fi
done
unselected_installs=$(bazel aquery "$@" "mnemonic(\"PycrossWheelInstall\", deps(//:test_extras_multi_unselected))" \
  --output=text 2>/dev/null | grep "^  Outputs:")
if grep -qE "(__pkg_idna/|pypi_idna_)" <<<"$unselected_installs"; then
  echo "Unexpected idna install leaked into //:test_extras_multi_unselected:"
  echo "$unselected_installs"
  exit 1
fi

# Cross-workspace variant dedup: two separate variant-using workspaces (`shared`
# and `extras_ws`) both lock idna==3.7 and must share one PycrossWheelInstall.
cross_ws_installs=$(bazel aquery "$@" \
  'mnemonic("PycrossWheelInstall", deps(//:test_config_settings_variant_a + //:test_extras_cross_repo_alpha))' \
  --output=text 2>/dev/null | grep "^  Outputs:")
idna_count=$(grep -c "pypi_idna_3_7_[^/]*/install (TreeArtifact)" <<<"$cross_ws_installs" || true)
if [[ "$idna_count" != 1 ]]; then
  echo "Expected 1 shared idna 3.7 install across variant workspaces, got ${idna_count}:"
  echo "$cross_ws_installs"
  exit 1
fi
echo "Extras isolation tests passed."

# Verify path mapping shares PycrossWheelDir and PycrossWheelInstall outputs
# across compilation modes while keeping incompatible precompile modes separate.
echo "Testing path mapping across compilation modes..."
pm_cache="$(mktemp -d)"
trap 'rm -rf "$pm_cache"' EXIT
pm_flags=(
  --experimental_output_paths=strip
  --disk_cache="$pm_cache"
  --remote_cache=
  --nouse_action_cache
  --@project//_variants:extra_variant-a=True
)
pm_targets=(@project//typing_extensions:wheel @project//typing_extensions:pkg)

check_pm_log() {
  local log="$1"
  local want_dir="$2"
  local want_install="$3"
  python3 - "$log" "$want_dir" "$want_install" <<'PY'
import json, sys

log_path, want_dir, want_install = sys.argv[1], sys.argv[2] == "hit", sys.argv[3] == "hit"
dec = json.JSONDecoder()
text = open(log_path).read()
seen = {}
idx = 0
while idx < len(text):
    while idx < len(text) and text[idx].isspace():
        idx += 1
    if idx >= len(text):
        break
    obj, idx = dec.raw_decode(text, idx)
    mnemonic = obj.get("mnemonic", "")
    label = obj.get("targetLabel", "")
    if mnemonic in ("PycrossWheelDir", "PycrossWheelInstall") and "typing_extensions" in label:
        seen[mnemonic] = bool(obj.get("cacheHit", False))

expected = {"PycrossWheelDir": want_dir, "PycrossWheelInstall": want_install}
if seen != expected:
    raise SystemExit(f"Path-mapping cache mismatch: expected {expected}, got {seen}")
PY
}

# 1. fastbuild -> opt with precompile disabled: both actions hit the disk cache.
bazel build "${pm_flags[@]}" -c fastbuild \
  --@rules_python//python/config_settings:precompile=force_disabled \
  "${pm_targets[@]}" >/dev/null
bazel build "${pm_flags[@]}" -c opt \
  --@rules_python//python/config_settings:precompile=force_disabled \
  --execution_log_json_file="$pm_cache/opt_noprecompile.json" \
  "${pm_targets[@]}" >/dev/null
check_pm_log "$pm_cache/opt_noprecompile.json" hit hit

# 2. Precompile enabled: opt (unchecked_hash) misses fastbuild (checked_hash)
#    for PycrossWheelInstall, while dbg (checked_hash) hits fastbuild.
bazel build "${pm_flags[@]}" -c fastbuild \
  --@rules_python//python/config_settings:precompile=force_enabled \
  "${pm_targets[@]}" >/dev/null
bazel build "${pm_flags[@]}" -c opt \
  --@rules_python//python/config_settings:precompile=force_enabled \
  --execution_log_json_file="$pm_cache/opt_precompile.json" \
  "${pm_targets[@]}" >/dev/null
check_pm_log "$pm_cache/opt_precompile.json" hit miss

bazel build "${pm_flags[@]}" -c dbg \
  --@rules_python//python/config_settings:precompile=force_enabled \
  --execution_log_json_file="$pm_cache/dbg_precompile.json" \
  "${pm_targets[@]}" >/dev/null
check_pm_log "$pm_cache/dbg_precompile.json" hit hit
echo "Path mapping test passed."
