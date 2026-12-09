"""Merges per-wheel venv manifests into a pre-computed coarse symlink plan and optional tar layer."""

from __future__ import annotations

import argparse
import hashlib
import io
import posixpath
import re
import sys
import tarfile
from pathlib import Path
from typing import Dict
from typing import List
from typing import Tuple

MANIFEST_HEADER = "pycross-venv-manifest 1"
PLAN_HEADER = "bazel-venv-plan 1"

# Schemes in per-wheel manifests:
#   L: site-packages/ -> <site_packages_rel>/
#   B: bin/           -> bin/ (or Scripts/ on Windows)
#   I: include/       -> include/ (or Include/ on Windows)
#   D: data/          -> <venv_root>/
_SCHEME_WHEEL_SUBDIR = {
    "L": "site-packages",
    "B": "bin",
    "I": "include",
    "D": "data",
}

_RESERVED_SITE_PACKAGES_FILES = frozenset(
    (
        "bazel.pth",
        "_bazel_site_init.py",
        "_bazel_venv_plan.txt",
    )
)

_RESERVED_VENV_ROOT_FILES = frozenset(("pyvenv.cfg",))


def _read_multiline_param_file(path: str) -> list[str]:
    with open(path, encoding="utf-8", newline="\n") as f:
        content = f.read()
    if not content:
        return []
    lines = content.split("\n")
    if content.endswith("\n"):
        lines.pop()
    return lines


def _expand_param_files(argv: list[str]) -> list[str]:
    expanded: list[str] = []
    for arg in argv:
        if arg.startswith("--params-file="):
            expanded.extend(_read_multiline_param_file(arg[len("--params-file=") :]))
        elif arg.startswith("@"):
            expanded.extend(_read_multiline_param_file(arg[1:]))
        else:
            expanded.append(arg)
    return expanded


def _parse_manifest(path: str) -> Dict[str, Dict[str, Tuple[str, List[str]]]]:
    """Parses a per-wheel manifest into `{scheme: {rel_dir: (flags, entries)}}`."""
    schemes: Dict[str, Dict[str, Tuple[str, List[str]]]] = {
        "L": {},
        "B": {},
        "I": {},
        "D": {},
    }
    with open(path, "r", encoding="utf-8") as f:
        lines = f.read().splitlines()
    if not lines or lines[0] != MANIFEST_HEADER:
        raise ValueError(f"{path}: invalid manifest header {lines[0] if lines else ''!r}")
    for line in lines[1:]:
        if not line:
            continue
        parts = line.split("\t")
        if len(parts) < 3:
            continue
        scheme, flags, rel_dir = parts[0], parts[1], parts[2]
        entries = [e for e in parts[3:] if e]
        if scheme in schemes:
            schemes[scheme][rel_dir] = (flags, entries)
    return schemes


def _join_rel(prefix: str, child: str) -> str:
    if not prefix:
        return child
    if not child:
        return prefix
    return f"{prefix}/{child}"


def _normalize_pkg(name: str) -> str:
    return re.sub(r"[-_.]+", "-", name).lower()


def build_plan(
    entries: List[Tuple[str, str, str, str]],
    site_packages_rel: str,
    split_mode: str = "coarse",
    bin_dir: str = "bin",
    include_dir: str = "include",
) -> Tuple[List[str], List[str], List[Tuple[str, int, str]], str]:
    """Computes a minimal coarse symlink plan across all wheel manifests.

    Args:
        entries: list of `(root, package, version, manifest_path)`.
        site_packages_rel: e.g. `"lib/python3.13/site-packages"` or `"Lib/site-packages"`.
        split_mode: `"coarse"` or `"all_so"`.
        bin_dir: venv-relative bin directory (`"bin"` on Unix, `"Scripts"` on Windows).
        include_dir: venv-relative include directory (`"include"` on Unix, `"Include"` on Windows).

    Returns:
        `(roots, dirs, links, plan_hash)` where:
          - `roots`: ordered list of wheel runfiles root strings
          - `dirs`: sorted list of venv-relative directories to mkdir (parent-before-child)
          - `links`: sorted list of `(venv_rel_path, root_idx, wheel_rel_target)`
          - `plan_hash`: 16-char lowercase hex sha256 digest of the plan
    """
    # Deduplicate by package (first version wins) and by root path.
    version_by_pkg: Dict[str, str] = {}
    seen_roots: set[str] = set()
    roots: List[str] = []
    wheel_schemes: List[Dict[str, Dict[str, Tuple[str, List[str]]]]] = []

    for root, pkg, ver, manifest_path in entries:
        if pkg:
            norm_pkg = _normalize_pkg(pkg)
            prev = version_by_pkg.get(norm_pkg)
            if prev is None:
                version_by_pkg[norm_pkg] = ver
            elif prev != ver:
                continue
        if root in seen_roots:
            continue
        seen_roots.add(root)
        roots.append(root)
        wheel_schemes.append(_parse_manifest(manifest_path))

    scheme_dest_prefix = {
        "L": site_packages_rel,
        "B": bin_dir,
        "I": include_dir,
        "D": "",
    }

    # Global map: venv_rel_dir -> list of (wheel_idx, scheme, flags, wheel_rel_dir, entries)
    dir_owners: Dict[str, List[Tuple[int, str, str, str, List[str]]]] = {}
    for w_idx, ws in enumerate(wheel_schemes):
        for scheme, dirs_map in ws.items():
            dest_prefix = scheme_dest_prefix[scheme]
            for rel_dir, (flags, dir_entries) in dirs_map.items():
                venv_dir = _join_rel(dest_prefix, rel_dir)
                dir_owners.setdefault(venv_dir, []).append((w_idx, scheme, flags, rel_dir, dir_entries))

    # Ancestor directories that must always exist as real directories so we never
    # symlink over site-packages itself or the venv root/bin/lib/include dirs.
    forced_real_dirs: set[str] = {"", bin_dir, include_dir}
    cur = site_packages_rel
    while cur:
        forced_real_dirs.add(cur)
        cur = posixpath.dirname(cur)

    sp_prefix = site_packages_rel + "/"

    # True when a top-level site-packages directory is shared by 2+ distinct
    # native wheels (e.g. `nvidia/` shared by `nvidia-cublas`, `nvidia-cudnn`).
    # Consumer wheels like `onnxruntime-gpu` or `jaxlib` walk
    # `dirname(__file__)/..` or `dladdr()` into that shared native namespace
    # without necessarily carrying an escaping-$ORIGIN ELF RPATH (`e`).
    has_multi_native_namespace = any(
        len({w_idx for w_idx, scheme, flags, _, _ in owners if scheme == "L" and "s" in flags}) >= 2
        for venv_dir, owners in dir_owners.items()
        if venv_dir.startswith(sp_prefix) and "/" not in venv_dir[len(sp_prefix) :]
    )

    dirs_to_make: List[str] = []
    dirs_seen: set[str] = set()
    links: List[Tuple[str, int, str]] = []

    def _ensure_dir(d: str) -> None:
        if not d or d in dirs_seen:
            return
        parent = posixpath.dirname(d)
        if parent:
            _ensure_dir(parent)
        dirs_seen.add(d)
        dirs_to_make.append(d)

    # Always create the site-packages directory hierarchy.
    _ensure_dir(site_packages_rel)

    def _should_split_single_dir(
        venv_sub: str,
        name: str,
        scheme: str,
        sub_flags: str,
    ) -> bool:
        if venv_sub in forced_real_dirs:
            return True
        if name.endswith(".dist-info"):
            return False
        if scheme != "L":
            return False
        if split_mode == "all_so":
            return "s" in sub_flags
        # Coarse mode:
        # 1. Always split dirs on the path to an escaping-$ORIGIN ELF (.so).
        if "e" in sub_flags:
            return True
        # 2. Split depth-1 top-level package dirs that contain shared libraries
        #    when a shared multi-wheel native namespace (e.g. `nvidia/*`) is
        #    present, so dirname(__file__)/.. and depth-1 dladdr() see sibling
        #    packages in the merged venv without exploding deeper subdirs.
        if has_multi_native_namespace and "s" in sub_flags and not name.endswith(".libs"):
            sp_rel = venv_sub[len(sp_prefix) :] if venv_sub.startswith(sp_prefix) else ""
            if sp_rel and "/" not in sp_rel:
                return True
        return False

    def _merge_dir(venv_dir: str) -> None:
        owners = dir_owners.get(venv_dir, [])
        child_dirs: Dict[str, List[Tuple[int, str, str]]] = {}
        child_files: Dict[str, List[Tuple[int, str, str, bool]]] = {}

        for w_idx, scheme, flags, wheel_rel_dir, dir_entries in owners:
            wheel_subdir = _SCHEME_WHEEL_SUBDIR[scheme]
            is_comment_dir = "c" in flags
            is_pycache = posixpath.basename(venv_dir) == "__pycache__"
            for item in dir_entries:
                if item.endswith("/"):
                    name = item[:-1]
                    target_rel = _join_rel(wheel_subdir, _join_rel(wheel_rel_dir, name))
                    child_dirs.setdefault(name, []).append((w_idx, scheme, target_rel))
                else:
                    name = item
                    target_rel = _join_rel(wheel_subdir, _join_rel(wheel_rel_dir, name))
                    is_comment_init = is_comment_dir and (
                        name == "__init__.py" or (is_pycache and name.startswith("__init__."))
                    )
                    child_files.setdefault(name, []).append((w_idx, scheme, target_rel, is_comment_init))

        # Ensure forced children (like "lib", "lib/python3.13", site-packages)
        # are visited even if no D manifest mentioned them.
        for forced in forced_real_dirs:
            if not forced:
                continue
            if posixpath.dirname(forced) == venv_dir:
                child_name = posixpath.basename(forced)
                child_dirs.setdefault(child_name, [])

        # Check if parent dir of __pycache__ has a non-comment __init__.py; if so,
        # suppress comment-only __init__.*.pyc so unchecked-hash pyc never shadows
        # the real __init__.py in a merged namespace package.
        parent_has_real_init = False
        if posixpath.basename(venv_dir) == "__pycache__":
            parent_dir = posixpath.dirname(venv_dir)
            for _pw, _ps, pflags, _prel, pentries in dir_owners.get(parent_dir, []):
                if "__init__.py" in pentries and "c" not in pflags:
                    parent_has_real_init = True
                    break

        # Emit file links (skipping reserved venv files and any name shadowed by a dir).
        for name in sorted(child_files):
            if name in child_dirs:
                continue
            if venv_dir == site_packages_rel and name in _RESERVED_SITE_PACKAGES_FILES:
                continue
            if venv_dir == "" and name in _RESERVED_VENV_ROOT_FILES:
                continue
            if venv_dir == bin_dir and name.lower().startswith("python"):
                continue
            candidates = child_files[name]
            winner = None
            for cand in candidates:
                if not cand[3]:  # Prefer non-comment __init__.py / __init__.*.pyc
                    winner = cand
                    break
            if winner is None:
                if parent_has_real_init and name.startswith("__init__."):
                    continue
                winner = candidates[0]
            links.append((_join_rel(venv_dir, name), winner[0], winner[2]))

        # Handle subdirectories.
        for name in sorted(child_dirs):
            venv_sub = _join_rel(venv_dir, name)
            sub_list = child_dirs[name]
            unique_wheels = []
            seen_w = set()
            for w_idx, scheme, target_rel in sub_list:
                if w_idx not in seen_w:
                    seen_w.add(w_idx)
                    unique_wheels.append((w_idx, scheme, target_rel))

            if venv_sub in forced_real_dirs or len(unique_wheels) > 1 or len(sub_list) > 1:
                if venv_sub in dir_owners or any(
                    f == venv_sub or f.startswith(venv_sub + "/") for f in forced_real_dirs
                ):
                    _ensure_dir(venv_sub)
                    _merge_dir(venv_sub)
                continue

            if not unique_wheels:
                continue

            w_idx, scheme, target_rel = unique_wheels[0]
            sub_owners = dir_owners.get(venv_sub, [])
            sub_flags = "-"
            for o_w, o_s, o_flags, _, _ in sub_owners:
                if o_w == w_idx and o_s == scheme:
                    sub_flags = o_flags
                    break

            if _should_split_single_dir(venv_sub, name, scheme, sub_flags):
                _ensure_dir(venv_sub)
                _merge_dir(venv_sub)
            else:
                links.append((venv_sub, w_idx, target_rel))

    _merge_dir("")

    # Build deterministic plan payload (everything after header & hash) and hash it.
    body_lines: List[str] = [f"S {site_packages_rel}"]
    for i, root in enumerate(roots):
        body_lines.append(f"R {i} {root}")
    for d in dirs_to_make:
        body_lines.append(f"D {d}")
    for link_rel, w_idx, target_rel in links:
        body_lines.append(f"L {link_rel}\t{w_idx}\t{target_rel}")
    body_text = "\n".join(body_lines) + "\n"
    plan_hash = hashlib.sha256(body_text.encode("utf-8")).hexdigest()[:16]
    return roots, dirs_to_make, links, plan_hash


def write_plan_file(
    path: Path,
    site_packages_rel: str,
    split_mode: str,
    roots: List[str],
    dirs_to_make: List[str],
    links: List[Tuple[str, int, str]],
    plan_hash: str,
) -> None:
    lines: List[str] = [
        PLAN_HEADER,
        f"H {plan_hash}",
        f"S {site_packages_rel}",
        f"# stats: roots={len(roots)} dirs={len(dirs_to_make)} links={len(links)} split_mode={split_mode}",
    ]
    for i, root in enumerate(roots):
        lines.append(f"R {i} {root}")
    for d in dirs_to_make:
        lines.append(f"D {d}")
    for link_rel, w_idx, target_rel in links:
        lines.append(f"L {link_rel}\t{w_idx}\t{target_rel}")
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("\n".join(lines) + "\n", encoding="utf-8")


def write_symlinks_tar(
    tar_path: Path,
    venv_runfiles_root: str,
    roots: List[str],
    dirs_to_make: List[str],
    links: List[Tuple[str, int, str]],
    plan_hash: str,
) -> None:
    """Writes a deterministic tar archive containing only directory & symlink headers.

    Paths inside the tar are rooted at runfiles root (e.g.
    `_main/pkg/_bin.venv/lib/python3.13/site-packages/...`) with purely relative
    symlink targets pointing to `<wheel_root>/<target_rel>`, so the tar layer can
    be extracted at any container runfiles prefix without rewriting targets.
    """
    tar_path.parent.mkdir(parents=True, exist_ok=True)
    with tarfile.open(tar_path, mode="w", format=tarfile.PAX_FORMAT) as tf:
        emitted_dirs: set[str] = set()

        def _emit_dir(rel: str) -> None:
            if not rel or rel in emitted_dirs:
                return
            parent = posixpath.dirname(rel)
            if parent:
                _emit_dir(parent)
            emitted_dirs.add(rel)
            ti = tarfile.TarInfo(name=rel)
            ti.type = tarfile.DIRTYPE
            ti.mode = 0o755
            ti.mtime = 0
            ti.uid = 0
            ti.gid = 0
            ti.uname = ""
            ti.gname = ""
            tf.addfile(ti)

        _emit_dir(venv_runfiles_root)
        for d in dirs_to_make:
            _emit_dir(_join_rel(venv_runfiles_root, d))

        for link_rel, w_idx, target_rel in links:
            full_link = _join_rel(venv_runfiles_root, link_rel)
            full_target = _join_rel(roots[w_idx], target_rel)
            rel_target = posixpath.relpath(full_target, start=posixpath.dirname(full_link))
            ti = tarfile.TarInfo(name=full_link)
            ti.type = tarfile.SYMTYPE
            ti.linkname = rel_target
            ti.mode = 0o777
            ti.mtime = 0
            ti.uid = 0
            ti.gid = 0
            ti.uname = ""
            ti.gname = ""
            tf.addfile(ti)

        # Stamp file tells venv_launcher that the venv is pre-baked on disk
        # (so --read-only containers do zero writes at startup).
        stamp_name = _join_rel(venv_runfiles_root, f".venv_plan_{plan_hash}")
        stamp_ti = tarfile.TarInfo(name=stamp_name)
        stamp_ti.type = tarfile.REGTYPE
        stamp_ti.size = 0
        stamp_ti.mode = 0o644
        stamp_ti.mtime = 0
        stamp_ti.uid = 0
        stamp_ti.gid = 0
        stamp_ti.uname = ""
        stamp_ti.gname = ""
        tf.addfile(stamp_ti, io.BytesIO(b""))


def read_plan_file(
    path: Path,
) -> Tuple[List[str], List[str], List[Tuple[str, int, str]], str]:
    """Reads an existing venv plan file back for lazy tar generation."""
    roots: List[str] = []
    dirs_to_make: List[str] = []
    links: List[Tuple[str, int, str]] = []
    plan_hash = ""
    with open(path, "r", encoding="utf-8") as f:
        header = f.readline().rstrip("\r\n")
        if header != PLAN_HEADER:
            raise ValueError(f"{path}: invalid plan header {header!r}")
        for raw_line in f:
            line = raw_line.rstrip("\r\n")
            if not line or line.startswith("#") or line.startswith("S "):
                continue
            tag = line[0]
            if tag == "H":
                plan_hash = line[2:]
            elif tag == "R":
                _, root_rel = line[2:].split(" ", 1)
                roots.append(root_rel)
            elif tag == "D":
                dirs_to_make.append(line[2:])
            elif tag == "L":
                link_rel, idx_s, target_rel = line[2:].split("\t")
                links.append((link_rel, int(idx_s), target_rel))
    if not plan_hash:
        raise ValueError(f"{path}: missing plan hash")
    return roots, dirs_to_make, links, plan_hash


def main(argv: list[str] | None = None) -> None:
    parser = argparse.ArgumentParser(description="Generate pre-computed Bazel Python venv symlink plan and tar layer.")
    parser.add_argument("--site-packages-rel", required=False, default="")
    parser.add_argument("--bin-dir", required=False, default="bin")
    parser.add_argument("--include-dir", required=False, default="include")
    parser.add_argument("--venv-runfiles-root", required=True)
    parser.add_argument(
        "--split-mode",
        choices=("coarse", "all_so"),
        default="coarse",
    )
    parser.add_argument("--from-plan", type=Path, required=False, default=None)
    parser.add_argument("--plan-output", type=Path, required=False, default=None)
    parser.add_argument("--tar-output", type=Path, required=False, default=None)
    parser.add_argument(
        "--entry",
        action="append",
        dest="entries",
        default=[],
        help="Wheel entry formatted as root|package|version|manifest_path",
    )

    raw_argv = sys.argv[1:] if argv is None else argv
    args = parser.parse_args(_expand_param_files(raw_argv))

    if args.from_plan is not None:
        if args.tar_output is None:
            raise SystemExit("--from-plan requires --tar-output")
        roots, dirs_to_make, links, plan_hash = read_plan_file(args.from_plan)
        write_symlinks_tar(
            args.tar_output,
            venv_runfiles_root=args.venv_runfiles_root,
            roots=roots,
            dirs_to_make=dirs_to_make,
            links=links,
            plan_hash=plan_hash,
        )
        return

    if not args.site_packages_rel or args.plan_output is None:
        raise SystemExit("--site-packages-rel and --plan-output are required")

    parsed_entries: List[Tuple[str, str, str, str]] = []
    for raw in args.entries:
        parts = raw.split("|", 3)
        if len(parts) != 4:
            raise SystemExit(f"Invalid --entry (expected 4 '|'-separated fields): {raw!r}")
        parsed_entries.append((parts[0], parts[1], parts[2], parts[3]))

    roots, dirs_to_make, links, plan_hash = build_plan(
        parsed_entries,
        site_packages_rel=args.site_packages_rel,
        split_mode=args.split_mode,
        bin_dir=args.bin_dir,
        include_dir=args.include_dir,
    )
    write_plan_file(
        args.plan_output,
        site_packages_rel=args.site_packages_rel,
        split_mode=args.split_mode,
        roots=roots,
        dirs_to_make=dirs_to_make,
        links=links,
        plan_hash=plan_hash,
    )
    if args.tar_output is not None:
        write_symlinks_tar(
            args.tar_output,
            venv_runfiles_root=args.venv_runfiles_root,
            roots=roots,
            dirs_to_make=dirs_to_make,
            links=links,
            plan_hash=plan_hash,
        )


if __name__ == "__main__":
    main()
