#!/bin/bash
set -euo pipefail

# Verifies O(1) incremental repository invalidation and re-fetching on a
# single-package version bump (#443): bumping six 1.16.0 -> 1.17.0 regenerates
# ONLY @uv__pkg_six and creates/fetches ONLY the new global wheel repo
# w_six_*, leaving:
#   - @uv (thin member facade)
#   - @uv__state (workspace variant state, reset.bzl, _backend/)
#   - @uv__pkg_python_dateutil (upstream spoke depending directly on six)
#   - @uv__pkg_cowsay (sibling spoke)
#   - their global wheel repos (w_cowsay_*, w_python_dateutil_*)
# with identical fingerprints and zero Starlark repository re-fetches.
# Note: because global wheel repos keep versioned names for cross-workspace
# deduplication and --repo_contents_cache sharing, Bazel's extension-wide
# RepositoryMappingValue still reloads packages until bazelbuild/bazel#32797.

src_dir="$(cd "$(dirname "$0")" && pwd)"
repo_root="$(cd "$src_dir/../../.." && pwd)"
shared_dir="$(cd "$src_dir/../shared" && pwd)"

# Avoid /tmp on Linux because Bazel's linux-sandbox mounts a private /tmp,
# which hides execroot symlinks pointing back to workspace source files.
if [ -d /var/tmp ] && [ -w /var/tmp ]; then
  tmp_dir="$(mktemp -d /var/tmp/inc_inv.XXXXXX)"
else
  tmp_dir="$(mktemp -d)"
fi
ws_dir="$tmp_dir/ws"
ob_dir="$tmp_dir/ob"
repo_cache_dir="$tmp_dir/repo_cache"
mkdir -p "$ws_dir" "$repo_cache_dir" "$tmp_dir/shared"
cp "$shared_dir/downloader.cfg" "$tmp_dir/shared/"

cleanup() {
  if [ -d "$ob_dir" ]; then
    (cd "$ws_dir" && bazel --output_base="$ob_dir" shutdown >/dev/null 2>&1) || true
  fi
  chmod -R u+w "$tmp_dir" 2>/dev/null || true
  rm -rf "$tmp_dir" || true
}
trap cleanup EXIT

cp "$src_dir/BUILD.bazel" \
   "$src_dir/MODULE.bazel" \
   "$src_dir/pyproject.toml" \
   "$src_dir/test_versions.py" \
   "$src_dir/expected_six.txt" \
   "$src_dir/uv.lock" \
   "$src_dir/uv.lock.v2" \
   "$ws_dir/"
if [ -f "$src_dir/.bazelversion" ]; then
  cp "$src_dir/.bazelversion" "$ws_dir/"
fi

cat > "$ws_dir/.bazelrc" <<EOF
import $shared_dir/.bazelrc.common
try-import $src_dir/.bazelrc.user
try-import $shared_dir/.bazelrc.user
EOF

python3 - "$ws_dir/MODULE.bazel" "$repo_root" "$shared_dir" <<'PY'
import sys

module_path, repo_root, shared_dir = sys.argv[1], sys.argv[2], sys.argv[3]
with open(module_path, "r", encoding="utf-8") as fh:
    text = fh.read()
text = text.replace('path = "../../.."', f'path = "{repo_root}"')
text = text.replace('path = "../shared"', f'path = "{shared_dir}"')
with open(module_path, "w", encoding="utf-8") as fh:
    fh.write(text)
PY

cd "$ws_dir"

# 1. Warm build with six 1.16.0 and active conflict variant extra_a (fetches @uv__state).
bazel --output_base="$ob_dir" test "$@" \
  --experimental_convenience_symlinks=ignore \
  --repo_contents_cache="$repo_cache_dir" \
  --@uv//_variants=extra_a \
  //:test_all --test_output=errors

python3 - "$ob_dir/external" "$tmp_dir/before.json" <<'PY'
import json, os, sys

ext_dir, out_path = sys.argv[1], sys.argv[2]
snap = {}
for entry in sorted(os.listdir(ext_dir)):
    if not entry.startswith("rules_pycross") or "+uv+" not in entry or entry.endswith(".marker"):
        continue
    full = os.path.join(ext_dir, entry)
    marker = os.path.join(ext_dir, f"@{entry}.marker")
    if os.path.islink(full):
        snap[entry] = {"kind": "symlink", "value": os.readlink(full)}
    elif os.path.exists(marker):
        with open(marker, "rb") as fh:
            snap[entry] = {"kind": "marker", "value": fh.read().hex()}
    else:
        snap[entry] = {"kind": "dir", "value": str(os.stat(full).st_mtime_ns)}
with open(out_path, "w", encoding="utf-8") as fh:
    json.dump(snap, fh, indent=2, sort_keys=True)
PY

# 2. Bump ONLY six (1.16.0 -> 1.17.0) with identical build flags (no analysis cache discard).
cp "$ws_dir/uv.lock.v2" "$ws_dir/uv.lock"
printf '1.17.0\n' > "$ws_dir/expected_six.txt"
bazel --output_base="$ob_dir" test "$@" \
  --experimental_convenience_symlinks=ignore \
  --repo_contents_cache="$repo_cache_dir" \
  --@uv//_variants=extra_a \
  --profile="$tmp_dir/inc_profile.json.gz" \
  --noslim_profile \
  //:test_all --test_output=errors

# 3. Verify repo fingerprints and Starlark repository fetch events.
python3 - "$tmp_dir/before.json" "$ob_dir/external" "$tmp_dir/inc_profile.json.gz" <<'PY'
import gzip, json, os, sys

before_path, ext_dir, profile_path = sys.argv[1], sys.argv[2], sys.argv[3]
with open(before_path, "r", encoding="utf-8") as fh:
    before = json.load(fh)

after = {}
for entry in sorted(os.listdir(ext_dir)):
    if not entry.startswith("rules_pycross") or "+uv+" not in entry or entry.endswith(".marker"):
        continue
    full = os.path.join(ext_dir, entry)
    marker = os.path.join(ext_dir, f"@{entry}.marker")
    if os.path.islink(full):
        after[entry] = {"kind": "symlink", "value": os.readlink(full)}
    elif os.path.exists(marker):
        with open(marker, "rb") as fh:
            after[entry] = {"kind": "marker", "value": fh.read().hex()}
    else:
        after[entry] = {"kind": "dir", "value": str(os.stat(full).st_mtime_ns)}

# Identify canonical prefix (e.g. "rules_pycross++uv+") across Bazel versions.
uv_entries = [k for k in before if k.endswith("+uv")]
assert len(uv_entries) == 1, f"Expected single +uv repo in {sorted(before)}"
prefix = uv_entries[0][:-len("uv")]

def find_single(entries, substr):
    matches = [k for k in entries if k.startswith(prefix) and substr in k[len(prefix):]]
    assert len(matches) == 1, f"Expected single repo matching {substr!r} in {sorted(entries)}, got {matches}"
    return matches[0]

cowsay_whl = find_single(before, "w_cowsay_")
dateutil_whl = find_single(before, "w_python_dateutil_")
six_v1_whl = find_single(before, "w_six_")
new_six_whls = [
    k for k in after
    if k.startswith(prefix + "w_six_") and k not in before
]
assert len(new_six_whls) == 1, f"Expected single new w_six_* repo in {sorted(after)}, got {new_six_whls}"
six_v2_whl = new_six_whls[0]
assert six_v2_whl != six_v1_whl, f"Expected new six wheel repo distinct from {six_v1_whl}"

unchanged_repos = [
    prefix + "uv",
    prefix + "uv__state",
    prefix + "uv__pkg_cowsay",
    prefix + "uv__pkg_python_dateutil",
    cowsay_whl,
    dateutil_whl,
]
for repo in unchanged_repos:
    assert repo in before and repo in after, f"Missing repo {repo} (before={sorted(before)}, after={sorted(after)})"
    assert before[repo] == after[repo], f"Expected unchanged repo {repo}, but fingerprint changed: {before[repo]} != {after[repo]}"

six_spoke = prefix + "uv__pkg_six"
assert six_spoke in before and six_spoke in after, f"Missing bumped spoke {six_spoke}"
assert before[six_spoke] != after[six_spoke], f"Expected bumped spoke {six_spoke} fingerprint to change!"

# Ensure ONLY @uv__pkg_six changed among workspace repos, and ONLY six's new
# wheel repo was created among global w_* repos.
all_uv_repos = {k for k in set(before) | set(after) if k.startswith(prefix + "uv")}
actual_changed_uv = {k for k in all_uv_repos if before.get(k) != after.get(k)}
assert actual_changed_uv == {six_spoke}, (
    f"Unexpected workspace repo invalidation set: actual={sorted(actual_changed_uv)}, expected={[six_spoke]}"
)

all_wheel_repos = {k for k in set(before) | set(after) if k.startswith(prefix + "w_")}
actual_changed_wheels = {k for k in all_wheel_repos if before.get(k) != after.get(k)}
assert actual_changed_wheels == {six_v2_whl}, (
    f"Unexpected w_* repo changes: actual={sorted(actual_changed_wheels)}, expected={[six_v2_whl]} (six_v1={six_v1_whl})"
)

with gzip.open(profile_path, "rt", encoding="utf-8") as fh:
    profile = json.load(fh)

starlark_fetched_repos = set()
for ev in profile.get("traceEvents", []):
    if ev.get("cat") == "Starlark repository function call":
        name = ev.get("name", "")
        # Bazel 8 prefixes repo names with "//:"; Bazel 9+ uses "@@" (or "@").
        repo_part = name[3:] if name.startswith("//:") else name.lstrip("@")
        if repo_part.startswith(prefix):
            starlark_fetched_repos.add(repo_part)

# Fast pure-Starlark repos (such as @uv__pkg_six, whose fingerprint change is
# already verified above) may fall below Bazel's profile trace duration
# threshold, while the newly created wheel repo runs inspect_package.py and is
# guaranteed to appear (non-vacuous check).
expected_fetched = {six_spoke, six_v2_whl}
assert six_v2_whl in starlark_fetched_repos, (
    f"Expected new wheel repo {six_v2_whl} in Starlark fetch events, got {sorted(starlark_fetched_repos)}"
)
unexpected_fetches = sorted(r for r in starlark_fetched_repos if r not in expected_fetched)
assert not unexpected_fetches, (
    f"Unexpected Starlark repository re-fetches on 1-pkg bump: {unexpected_fetches}"
)

print(
    f"Verified O(1) incremental repo invalidation: "
    f"fetched={sorted(starlark_fetched_repos)}, unchanged={len(unchanged_repos)} repos "
    f"(including @uv, @uv__state, upstream @uv__pkg_python_dateutil, and global w_* wheel repos)"
)
PY
