"""Unified pure-Python stage-1 launcher for `pycross_py_binary` and `pycross_py_test`.

Materializes a pre-planned coarse virtual environment (`bazel-venv-plan 1`)
without any C/Rust launcher binaries:
  - Fast path 1 (baked): `.venv_plan_<hash>` already present in `<venv_root>`
    (e.g. extracted OCI `python_venv_symlinks_tar`) -> immediate `execv`.
  - Fast path 2 (Linux tmpfs): fork-probed `unshare(CLONE_NEWUSER|CLONE_NEWNS)`
    + `mount("tmpfs", <venv_root>, ...)` via stdlib `ctypes` -> populate in RAM
    -> `execv` (kernel `execve` drops userns capabilities automatically).
  - Fast path 3 (persistent disk): atomic `<venv_root>/_materialized/<mat_key>`
    cache (warm hits skip symlink replay) with rewritten `stage2_bootstrap.py`.
  - Fallback (read-only runfiles / Windows): temporary materialized venv with
    signal forwarding and cleanup on exit.

Keep module-level imports minimal (`os`, `sys`, `stat`, `errno`, `hashlib`,
`time`) so running under `python3 -I -S` keeps launcher overhead low; heavier
stdlib modules (`ctypes`, `shlex`, `shutil`, `signal`, `subprocess`,
`tempfile`) are imported lazily only on the paths that need them.
"""

from __future__ import annotations

import errno
import hashlib
import os
import stat
import sys
import time


class _SavedEntry:
    __slots__ = (
        "rel_path",
        "is_symlink",
        "force_overwrite",
        "link_target",
        "file_data",
        "file_mode",
    )

    def __init__(
        self,
        rel_path: str,
        *,
        is_symlink: bool,
        force_overwrite: bool,
        link_target: str = "",
        file_data: bytes = b"",
        file_mode: int = 0o644,
    ) -> None:
        self.rel_path = rel_path
        self.is_symlink = is_symlink
        self.force_overwrite = force_overwrite
        self.link_target = link_target
        self.file_data = file_data
        self.file_mode = file_mode


class _VenvPlan:
    __slots__ = ("plan_hash", "sp_rel", "roots", "dirs", "links")

    def __init__(
        self,
        plan_hash: str,
        sp_rel: str,
        roots: list[str],
        dirs: list[str],
        links: list[tuple[str, int, str]],
    ) -> None:
        self.plan_hash = plan_hash
        self.sp_rel = sp_rel
        self.roots = roots
        self.dirs = dirs
        self.links = links


def _now_ms() -> float:
    return time.monotonic() * 1000.0


def _parse_launch_info(path: str) -> tuple[dict[str, str], list[str]]:
    kv: dict[str, str] = {}
    interp_args: list[str] = []
    runtime_symlinks: list[str] = []
    with open(path, "r", encoding="utf-8") as f:
        for raw in f:
            line = raw.rstrip("\r\n")
            if not line or line.startswith("#") or "=" not in line:
                continue
            k, v = line.split("=", 1)
            if k == "interpreter_arg":
                interp_args.append(v)
            elif k == "runtime_venv_symlink":
                runtime_symlinks.append(v)
            else:
                kv[k] = v
    if runtime_symlinks:
        kv["runtime_venv_symlinks"] = "\n".join(runtime_symlinks)
    return kv, interp_args


def _parse_runtime_venv_symlinks(kv: dict[str, str]) -> list[tuple[str, str]]:
    raw = kv.get("runtime_venv_symlinks", "")
    if not raw:
        return []
    result: list[tuple[str, str]] = []
    for line in raw.splitlines():
        if "|" in line:
            venv_rel, target_rel = line.split("|", 1)
            if venv_rel and target_rel:
                result.append((venv_rel, target_rel))
    return result


def _load_manifest(manifest_path: os.PathLike[str] | str) -> dict[str, str]:
    mapping: dict[str, str] = {}
    with open(os.fspath(manifest_path), "r", encoding="utf-8") as f:
        for raw in f:
            line = raw.rstrip("\r\n")
            if not line or " " not in line:
                continue
            key, val = line.split(" ", 1)
            mapping[key] = val
    return mapping


class _RunfilesResolver:
    """Resolves runfiles paths via either a runfiles directory or a manifest file."""

    def __init__(
        self,
        runfiles_dir: os.PathLike[str] | str | None = None,
        manifest: dict[str, os.PathLike[str] | str] | None = None,
    ) -> None:
        self.runfiles_dir: str | None = os.fspath(runfiles_dir) if runfiles_dir is not None else None
        self.manifest: dict[str, str] = {k: os.fspath(v) for k, v in manifest.items()} if manifest else {}

    def resolve(self, rel_path: str) -> str | None:
        norm = rel_path.replace("\\", "/").lstrip("/")
        if self.runfiles_dir is not None:
            cand = os.path.join(self.runfiles_dir, *norm.split("/")) if norm else self.runfiles_dir
            if os.path.lexists(cand):
                return cand
        if norm in self.manifest:
            return self.manifest[norm]
        # TreeArtifacts (such as `pycross_wheel_library`'s install root) appear
        # in RUNFILES_MANIFEST_FILE as a single directory entry; walk ancestor
        # prefixes from longest to shortest so paths inside a TreeArtifact
        # resolve cleanly.
        cur = norm
        while "/" in cur:
            cur = cur.rsplit("/", 1)[0]
            if cur in self.manifest:
                tail = norm[len(cur) + 1 :]
                return os.path.join(self.manifest[cur], *tail.split("/"))
        # Directory paths whose children appear individually in the manifest.
        prefix = norm + "/"
        for k, v in self.manifest.items():
            if k.startswith(prefix):
                rel_tail = k[len(prefix) :]
                tail_parts = [p for p in rel_tail.split("/") if p]
                base = v
                for _ in tail_parts:
                    base = os.path.dirname(base)
                return base
        return None


def _discover_runfiles(info_path: str, probe_rel: str) -> _RunfilesResolver:
    exe_base = info_path
    if exe_base.endswith(".launch_info"):
        exe_base = exe_base[: -len(".launch_info")]

    dir_candidates: list[str] = [exe_base + ".runfiles"]
    for env_key in ("RUNFILES_DIR", "TEST_SRCDIR"):
        val = os.environ.get(env_key)
        if val:
            dir_candidates.append(val)

    cur = os.path.dirname(os.path.realpath(info_path))
    while cur:
        if os.path.basename(cur).endswith(".runfiles"):
            dir_candidates.append(cur)
        parent = os.path.dirname(cur)
        if parent == cur:
            break
        cur = parent

    manifest_candidates: list[str] = []
    env_mf = os.environ.get("RUNFILES_MANIFEST_FILE", "")
    if env_mf:
        manifest_candidates.append(env_mf)
        norm_mf = env_mf.replace("\\", "/")
        if norm_mf.endswith(".runfiles_manifest") or norm_mf.endswith(".runfiles/MANIFEST"):
            dir_candidates.append(env_mf[:-9])
    manifest_candidates.append(exe_base + ".runfiles_manifest")
    manifest_candidates.append(os.path.join(exe_base + ".runfiles", "MANIFEST"))

    probe_parts = [p for p in probe_rel.replace("\\", "/").split("/") if p]
    for cand in dir_candidates:
        if os.path.isfile(os.path.join(cand, *probe_parts)):
            resolved = os.path.realpath(cand)
            os.environ["RUNFILES_DIR"] = resolved
            os.environ.pop("RUNFILES_MANIFEST_FILE", None)
            return _RunfilesResolver(runfiles_dir=resolved)

    for mf_path in manifest_candidates:
        if os.path.isfile(mf_path):
            manifest = _load_manifest(mf_path)
            resolver = _RunfilesResolver(manifest=manifest)
            if resolver.resolve(probe_rel) is not None:
                os.environ["RUNFILES_MANIFEST_FILE"] = os.path.realpath(mf_path)
                os.environ.pop("RUNFILES_DIR", None)
                return resolver

    raise RuntimeError(f"Unable to locate runfiles containing {probe_rel}")


def _load_plan(plan_path: str) -> _VenvPlan:
    plan_hash = ""
    sp_rel = ""
    roots: list[str] = []
    dirs: list[str] = []
    links: list[tuple[str, int, str]] = []
    with open(plan_path, "r", encoding="utf-8") as f:
        lines = f.read().splitlines()
    if not lines or lines[0] != "bazel-venv-plan 1":
        raise RuntimeError(f"Invalid venv plan header in {plan_path}")
    for line in lines[1:]:
        if not line or line.startswith("#"):
            continue
        if line.startswith("H "):
            plan_hash = line[2:]
        elif line.startswith("S "):
            sp_rel = line[2:]
        elif line.startswith("R "):
            idx_s, root_rel = line[2:].split(" ", 1)
            idx = int(idx_s)
            if idx != len(roots):
                raise RuntimeError(f"Non-sequential root index {idx} in {plan_path}")
            roots.append(root_rel)
        elif line.startswith("D "):
            dirs.append(line[2:])
        elif line.startswith("L "):
            link_rel, idx_s, target_rel = line[2:].split("\t")
            idx = int(idx_s)
            if idx < 0 or idx >= len(roots):
                raise RuntimeError(f"Out-of-range root index {idx} in {plan_path}")
            links.append((link_rel, idx, target_rel))
    if not plan_hash or not sp_rel:
        raise RuntimeError(f"Incomplete venv plan {plan_path}")
    return _VenvPlan(plan_hash=plan_hash, sp_rel=sp_rel, roots=roots, dirs=dirs, links=links)


def _rewrite_stage2_bootstrap(
    stage2_src: os.PathLike[str] | str,
    dest_dir: os.PathLike[str] | str,
    sp_rel: str = "",
) -> str:
    """Copies stage2_bootstrap into `dest_dir` with `VENV_ROOT` (and optional `VENV_SITE_PACKAGES`) updated."""
    with open(os.fspath(stage2_src), "r", encoding="utf-8") as f:
        content = f.read()
    return _write_rewritten_stage2_text(content, os.fspath(dest_dir), os.fspath(dest_dir), sp_rel)


def _write_rewritten_stage2_text(
    stage2_text: str,
    write_dir: str,
    venv_dir: str,
    sp_rel: str = "",
) -> str:
    escaped_dest = venv_dir.replace("\\", "\\\\").replace('"', '\\"')
    escaped_sp = sp_rel.replace("\\", "\\\\").replace('"', '\\"')
    out_lines: list[str] = []
    for line in stage2_text.splitlines(keepends=True):
        if line.startswith("VENV_ROOT = "):
            out_lines.append(f'VENV_ROOT = "{escaped_dest}"\n')
        elif sp_rel and line.startswith("VENV_SITE_PACKAGES = "):
            out_lines.append(f'VENV_SITE_PACKAGES = "{escaped_sp}"\n')
        else:
            out_lines.append(line)
    out_path = os.path.join(write_dir, "_stage2_bootstrap.py")
    with open(out_path, "w", encoding="utf-8") as f:
        f.write("".join(out_lines))
    return out_path


def _find_on_path(cmd: str) -> str | None:
    import shutil

    return shutil.which(cmd)


def _resolve_actual_python(
    py_actual: str,
    py_bin_rel: str,
    resolver: _RunfilesResolver,
) -> str:
    if py_actual:
        if os.path.isabs(py_actual):
            return os.path.realpath(py_actual)
        if "/" not in py_actual and "\\" not in py_actual:
            found = _find_on_path(py_actual)
            if found:
                return os.path.realpath(found)
        rf = resolver.resolve(py_actual)
        if rf is not None:
            return os.path.realpath(rf)
    rf_bin = resolver.resolve(py_bin_rel)
    if rf_bin is not None:
        return os.path.realpath(rf_bin)
    raise RuntimeError(f"Unable to locate Python interpreter ({py_actual!r} / {py_bin_rel!r})")


def _read_actual_stub(py_exe_path: str) -> str | None:
    """Detects rules_python's `actual:<path>` stub file (uses stat(), not lstat())."""
    try:
        st = os.stat(py_exe_path)
    except OSError:
        return None
    if not stat.S_ISREG(st.st_mode) or st.st_size <= 7 or st.st_size > 4096:
        return None
    try:
        with open(py_exe_path, "rb") as f:
            head = f.read(4096)
    except OSError:
        return None
    if not head.startswith(b"actual:"):
        return None
    target = head[7:].decode("utf-8", errors="strict").strip()
    return target or None


def _is_path_inside(path: str, base: str) -> bool:
    if not base:
        return False
    return path == base or path.startswith(base + "/")


def _is_reserved_venv_entry(rel_path: str, sp_rel: str, py_basename: str) -> bool:
    return (
        rel_path == "pyvenv.cfg"
        or rel_path == f"bin/{py_basename}"
        or rel_path == f"{sp_rel}/bazel.pth"
        or rel_path == f"{sp_rel}/_bazel_site_init.py"
    )


def _snapshot_dir_rec(
    venv_root: str,
    venv_root_real: str,
    rel_prefix: str,
    sp_rel: str,
    py_basename: str,
    out: list[_SavedEntry],
) -> None:
    dir_path = os.path.join(venv_root, rel_prefix) if rel_prefix else venv_root
    try:
        entries = list(os.scandir(dir_path))
    except OSError:
        return

    for ent in entries:
        name = ent.name
        if not rel_prefix and (name == "_materialized" or name.startswith(".venv_plan_") or name.startswith(".tmp-")):
            continue

        child_rel = f"{rel_prefix}/{name}" if rel_prefix else name
        child_full = ent.path
        try:
            lst = ent.stat(follow_symlinks=False)
        except OSError:
            continue

        if stat.S_ISDIR(lst.st_mode):
            _snapshot_dir_rec(venv_root, venv_root_real, child_rel, sp_rel, py_basename, out)
            continue

        force_overwrite = _is_reserved_venv_entry(child_rel, sp_rel, py_basename)

        if stat.S_ISLNK(lst.st_mode):
            try:
                raw = os.readlink(child_full)
            except OSError:
                continue
            resolved = os.path.normpath(raw if os.path.isabs(raw) else os.path.join(dir_path, raw))
            # If the symlink resolves inside venv_root (checking both lexical and
            # canonical paths for macOS /var -> /private/var), try realpath() to
            # escape out of the mountpoint; otherwise copy file bytes so mounting
            # tmpfs over venv_root will not leave a dangling link.
            if _is_path_inside(resolved, venv_root) or _is_path_inside(resolved, venv_root_real):
                real = os.path.realpath(child_full)
                if not _is_path_inside(real, venv_root) and not _is_path_inside(real, venv_root_real):
                    resolved = real
                else:
                    try:
                        target_st = os.stat(child_full)
                    except OSError:
                        continue
                    if not stat.S_ISREG(target_st.st_mode):
                        continue
                    try:
                        with open(child_full, "rb") as f:
                            data = f.read()
                    except OSError:
                        continue
                    out.append(
                        _SavedEntry(
                            child_rel,
                            is_symlink=False,
                            force_overwrite=force_overwrite,
                            file_data=data,
                            file_mode=(target_st.st_mode & 0o777) or 0o644,
                        )
                    )
                    continue
            out.append(
                _SavedEntry(
                    child_rel,
                    is_symlink=True,
                    force_overwrite=force_overwrite,
                    link_target=resolved,
                )
            )
        elif stat.S_ISREG(lst.st_mode):
            try:
                with open(child_full, "rb") as f:
                    data = f.read()
            except OSError:
                continue
            out.append(
                _SavedEntry(
                    child_rel,
                    is_symlink=False,
                    force_overwrite=force_overwrite,
                    file_data=data,
                    file_mode=(lst.st_mode & 0o777) or 0o644,
                )
            )


def _override_saved_python_symlink(
    saved: list[_SavedEntry],
    py_basename: str,
    real_py_path: str,
) -> None:
    bin_rel = f"bin/{py_basename}"
    for item in saved:
        if item.rel_path == bin_rel:
            item.is_symlink = True
            item.force_overwrite = True
            item.link_target = real_py_path
            item.file_data = b""
            item.file_mode = 0o755
            return
    saved.append(
        _SavedEntry(
            bin_rel,
            is_symlink=True,
            force_overwrite=True,
            link_target=real_py_path,
            file_mode=0o755,
        )
    )


def _compute_mat_key(
    plan_hash: str,
    runfiles_root: str,
    saved: list[_SavedEntry],
    stage2_bytes: bytes,
) -> str:
    h = hashlib.sha256()
    h.update(plan_hash.encode("utf-8"))
    h.update(b"\0")
    h.update(runfiles_root.encode("utf-8"))
    h.update(b"\0")
    for e in saved:
        h.update(e.rel_path.encode("utf-8"))
        h.update(b"\0")
        if e.is_symlink:
            h.update(b"L\0")
            h.update(e.link_target.encode("utf-8"))
        else:
            h.update(b"F\0")
            h.update(e.file_data)
        h.update(b"\0")
    if stage2_bytes:
        h.update(b"S2\0")
        h.update(stage2_bytes)
    return f"{plan_hash}-{h.hexdigest()[:16]}"


def _expand_dir_symlink_if_needed(dir_path: str) -> None:
    """Expands a symlinked directory into a real dir of child symlinks to avoid wheel TreeArtifact write-through."""
    try:
        lst = os.lstat(dir_path)
    except OSError:
        return
    if not stat.S_ISLNK(lst.st_mode):
        return
    if not os.path.isdir(dir_path):
        raise OSError(errno.ENOTDIR, "Expected symlinked directory", dir_path)
    target = os.readlink(dir_path)
    children = os.listdir(target)
    os.unlink(dir_path)
    os.mkdir(dir_path, 0o755)
    for child in children:
        src_child = os.path.join(target, child)
        dst_child = os.path.join(dir_path, child)
        try:
            os.symlink(src_child, dst_child)
        except FileExistsError:
            pass


def _ensure_real_ancestors_under(dest_dir: str, rel_path: str) -> None:
    parts = rel_path.split("/")
    cur = dest_dir
    for seg in parts[:-1]:
        if not seg:
            continue
        cur = os.path.join(cur, seg)
        _expand_dir_symlink_if_needed(cur)
        try:
            os.mkdir(cur, 0o755)
        except FileExistsError:
            pass


def _populate_venv_unix(
    dest_dir: str,
    resolver: _RunfilesResolver,
    plan: _VenvPlan,
    saved: list[_SavedEntry],
    stamp_key: str,
) -> None:
    for d in plan.dirs:
        os.makedirs(os.path.join(dest_dir, d), exist_ok=True)

    rf_dir = resolver.runfiles_dir
    if rf_dir is not None:
        abs_roots = [os.path.join(rf_dir, r) for r in plan.roots]
        for link_rel, idx, target_rel in plan.links:
            dst = os.path.join(dest_dir, link_rel)
            src = os.path.join(abs_roots[idx], target_rel)
            try:
                os.symlink(src, dst)
            except FileExistsError:
                pass
    else:
        for link_rel, idx, target_rel in plan.links:
            src_resolved = resolver.resolve(f"{plan.roots[idx]}/{target_rel}")
            if src_resolved is None:
                raise RuntimeError(f"Missing runfile for venv link: {plan.roots[idx]}/{target_rel}")
            dst = os.path.join(dest_dir, link_rel)
            try:
                os.symlink(src_resolved, dst)
            except FileExistsError:
                pass

    for e in saved:
        _ensure_real_ancestors_under(dest_dir, e.rel_path)
        dst = os.path.join(dest_dir, e.rel_path)
        os.makedirs(os.path.dirname(dst), exist_ok=True)
        if e.force_overwrite:
            try:
                os.unlink(dst)
            except FileNotFoundError:
                pass
        if e.is_symlink:
            try:
                os.symlink(e.link_target, dst)
            except FileExistsError:
                pass
        else:
            if not e.force_overwrite and os.path.lexists(dst):
                continue
            with open(dst, "wb") as f:
                f.write(e.file_data)
            try:
                os.chmod(dst, e.file_mode or 0o644)
            except OSError:
                pass

    with open(os.path.join(dest_dir, f".venv_plan_{stamp_key}"), "wb"):
        pass


def _should_try_tmpfs_mount(venv_root: str) -> bool:
    if not sys.platform.startswith("linux"):
        return False
    mode = os.environ.get("PYCROSS_VENV_MOUNT") or os.environ.get("RULES_PYTHON_VENV_MOUNT", "")
    if mode in ("never", "0"):
        return False
    if mode in ("always", "1"):
        return True
    if os.environ.get("TEST_TMPDIR"):
        return True
    if "/sandbox/" in venv_root:
        return True
    return not os.access(venv_root, os.W_OK)


def _do_unshare_and_mount_tmpfs(libc: object, venv_root_bytes: bytes) -> int:
    import ctypes

    clone_newns = 0x00020000
    clone_newuser = 0x10000000
    ms_nosuid = 2
    ms_nodev = 4
    ms_rec = 16384
    ms_private = 1 << 18

    euid = os.geteuid()
    egid = os.getegid()

    if libc.unshare(clone_newuser | clone_newns) != 0:  # type: ignore[attr-defined]
        return ctypes.get_errno() or errno.EPERM

    try:
        with open("/proc/self/setgroups", "wb") as f:
            f.write(b"deny")
    except OSError:
        pass

    try:
        with open("/proc/self/uid_map", "wb") as f:
            f.write(f"{euid} {euid} 1\n".encode("ascii"))
        with open("/proc/self/gid_map", "wb") as f:
            f.write(f"{egid} {egid} 1\n".encode("ascii"))
    except OSError as exc:
        return exc.errno or errno.EPERM

    libc.mount(None, b"/", None, ms_rec | ms_private, None)  # type: ignore[attr-defined]
    if libc.mount(b"tmpfs", venv_root_bytes, b"tmpfs", ms_nosuid | ms_nodev, b"size=128m") != 0:  # type: ignore[attr-defined]
        return ctypes.get_errno() or errno.EPERM
    return 0


def _try_mount_tmpfs(venv_root: str) -> tuple[bool, int]:
    """Fork-probes unshare + uid/gid map + tmpfs mount so seccomp denials never trap the parent."""
    try:
        st = os.stat(venv_root)
    except OSError as exc:
        return False, exc.errno or errno.ENOENT
    if not stat.S_ISDIR(st.st_mode):
        return False, errno.ENOTDIR

    try:
        import ctypes

        libc = ctypes.CDLL(None, use_errno=True)
        libc.unshare.argtypes = [ctypes.c_int]
        libc.unshare.restype = ctypes.c_int
        libc.mount.argtypes = [
            ctypes.c_char_p,
            ctypes.c_char_p,
            ctypes.c_char_p,
            ctypes.c_ulong,
            ctypes.c_char_p,
        ]
        libc.mount.restype = ctypes.c_int
    except (ImportError, OSError, AttributeError):
        return False, errno.ENOSYS

    venv_root_bytes = os.fsencode(venv_root)

    try:
        probe = os.fork()
    except OSError as exc:
        return False, exc.errno or errno.EPERM

    if probe == 0:
        err = _do_unshare_and_mount_tmpfs(libc, venv_root_bytes)
        os._exit(0 if err == 0 else (err if 0 < err < 126 else 1))

    status = 0
    while True:
        try:
            _, status = os.waitpid(probe, 0)
            break
        except InterruptedError:
            continue
        except OSError as exc:
            return False, exc.errno or errno.EPERM

    if not os.WIFEXITED(status) or os.WEXITSTATUS(status) != 0:
        return False, os.WEXITSTATUS(status) if os.WIFEXITED(status) else errno.EPERM

    err = _do_unshare_and_mount_tmpfs(libc, venv_root_bytes)
    return (err == 0), err


def _prune_stale_materialized(mat_base: str, keep_key: str) -> None:
    import shutil

    try:
        entries = list(os.scandir(mat_base))
    except OSError:
        return
    for ent in entries:
        if ent.name == keep_key or ent.name.startswith(".tmp-"):
            continue
        shutil.rmtree(ent.path, ignore_errors=True)


def _run_in_tmpdir_unix(
    plan: _VenvPlan,
    resolver: _RunfilesResolver,
    saved: list[_SavedEntry],
    py_basename: str,
    stage2_text: str,
    interp_args: list[str],
    user_args: list[str],
    debug: bool,
    t0: float,
    t_plan: float,
) -> int:
    import shutil
    import signal
    import tempfile

    tmp_parent = os.environ.get("TEST_TMPDIR") or os.environ.get("TMPDIR") or "/tmp"
    tmp_dir = tempfile.mkdtemp(prefix=f"pycross-venv-{plan.plan_hash}-", dir=tmp_parent)
    t_r0 = _now_ms() if debug else 0.0
    try:
        _populate_venv_unix(tmp_dir, resolver, plan, saved, plan.plan_hash)
        tmp_stage2 = _write_rewritten_stage2_text(stage2_text, tmp_dir, tmp_dir)
    except BaseException:
        shutil.rmtree(tmp_dir, ignore_errors=True)
        raise

    mat_python = os.path.join(tmp_dir, "bin", py_basename)
    if debug:
        t_done = _now_ms()
        sys.stderr.write(
            f"venv_launcher: tmpdir hash={plan.plan_hash} dest={tmp_dir} "
            f"roots={len(plan.roots)} dirs={len(plan.dirs)} links={len(plan.links)} "
            f"read_ms={t_plan - t0:.2f} replay_ms={t_done - t_r0:.2f} total_ms={t_done - t0:.2f}\n"
        )
        sys.stderr.flush()

    fwd_sigs = [s for s in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP) if hasattr(signal, s.name)]
    child_pid_holder = [-1]
    prev_handlers: dict[int, object] = {}

    def _forward(signum: int, _frame: object) -> None:
        cpid = child_pid_holder[0]
        if cpid > 0:
            try:
                os.kill(cpid, signum)
            except OSError:
                pass

    has_sigmask = hasattr(signal, "pthread_sigmask")
    old_mask = None
    if has_sigmask:
        old_mask = signal.pthread_sigmask(signal.SIG_BLOCK, fwd_sigs)

    for sig in fwd_sigs:
        cur = signal.getsignal(sig)
        prev_handlers[sig] = cur
        if cur != signal.SIG_IGN:
            signal.signal(sig, _forward)

    try:
        pid = os.fork()
    except OSError:
        for sig, prev in prev_handlers.items():
            signal.signal(sig, prev)  # type: ignore[arg-type]
        if has_sigmask and old_mask is not None:
            signal.pthread_sigmask(signal.SIG_SETMASK, old_mask)
        shutil.rmtree(tmp_dir, ignore_errors=True)
        raise

    if pid == 0:
        for sig, prev in prev_handlers.items():
            signal.signal(sig, prev)  # type: ignore[arg-type]
        if has_sigmask and old_mask is not None:
            signal.pthread_sigmask(signal.SIG_SETMASK, old_mask)
        try:
            os.execv(mat_python, [mat_python, *interp_args, tmp_stage2, *user_args])
        except OSError as exc:
            sys.stderr.write(f"venv_launcher: execv(tmpdir) failed: {exc}\n")
            os._exit(127)

    child_pid_holder[0] = pid
    if has_sigmask and old_mask is not None:
        signal.pthread_sigmask(signal.SIG_SETMASK, old_mask)

    status = 0
    wait_ok = False
    try:
        while True:
            try:
                _, status = os.waitpid(pid, 0)
                wait_ok = True
                break
            except InterruptedError:
                continue
            except OSError:
                break
    finally:
        child_pid_holder[0] = -1
        for sig, prev in prev_handlers.items():
            signal.signal(sig, prev)  # type: ignore[arg-type]
        shutil.rmtree(tmp_dir, ignore_errors=True)

    if not wait_ok:
        return 1
    if os.WIFEXITED(status):
        return os.WEXITSTATUS(status)
    if os.WIFSIGNALED(status):
        sig_num = os.WTERMSIG(status)
        try:
            signal.signal(sig_num, signal.SIG_DFL)
        except (OSError, ValueError):
            pass
        os.kill(os.getpid(), sig_num)
        return 128 + sig_num
    return 1


def _run_unix(
    kv: dict[str, str],
    interp_args: list[str],
    user_args: list[str],
    resolver: _RunfilesResolver,
    stage2_full: str,
    debug: bool,
    t0: float,
) -> int:
    venv_root_rel = kv["venv_root"]
    py_bin_rel = kv["python_binary"]
    py_basename = os.path.basename(py_bin_rel)
    fallback_sp_rel = kv.get("venv_rel_site_packages", "") or "lib/site-packages"

    rf_dir = resolver.runfiles_dir
    venv_root = os.path.normpath(os.path.join(rf_dir, venv_root_rel)) if rf_dir else ""
    py_exe_path = os.path.join(rf_dir, py_bin_rel) if rf_dir else (resolver.resolve(py_bin_rel) or "")

    # Detect runtime-recreated venvs from launch_info, rules_python's
    # `actual:<path>` stub file, or a missing/non-executable venv interpreter
    # (which rules_python 2.x produces under per-target
    # `venvs_use_declare_symlink = "no"`).
    need_recreate = kv.get("recreate_venv_at_runtime") == "1"
    actual_spec = kv.get("python_binary_actual", "")
    if py_exe_path:
        stub_actual = _read_actual_stub(py_exe_path)
        if stub_actual is not None:
            need_recreate = True
            actual_spec = stub_actual
    if venv_root and (not py_exe_path or not os.access(py_exe_path, os.X_OK)):
        need_recreate = True

    override_py: str | None = None
    if need_recreate:
        override_py = _resolve_actual_python(actual_spec, py_bin_rel, resolver)

    plan_rel = kv.get("venv_plan", "")
    if venv_root and not plan_rel and not need_recreate:
        if debug:
            sys.stderr.write(f"venv_launcher: direct exe={py_exe_path} total_ms={_now_ms() - t0:.2f}\n")
            sys.stderr.flush()
        os.execv(py_exe_path, [py_exe_path, *interp_args, stage2_full, *user_args])

    if plan_rel:
        plan_path = resolver.resolve(plan_rel)
        if plan_path is None:
            raise RuntimeError(f"Missing venv_plan: {plan_rel}")
        plan = _load_plan(plan_path)
    else:
        plan = _VenvPlan(plan_hash="runtime", sp_rel=fallback_sp_rel, roots=[], dirs=[], links=[])
    t_plan = _now_ms() if debug else 0.0

    # Fast path 1: pre-baked (e.g. OCI python_venv_symlinks_tar).
    if venv_root and not override_py and os.path.isfile(os.path.join(venv_root, f".venv_plan_{plan.plan_hash}")):
        mat_python = os.path.join(venv_root, "bin", py_basename)
        if debug:
            sys.stderr.write(
                f"venv_launcher: baked hash={plan.plan_hash} venv={venv_root} total_ms={_now_ms() - t0:.2f}\n"
            )
            sys.stderr.flush()
        os.execv(mat_python, [mat_python, *interp_args, stage2_full, *user_args])

    saved: list[_SavedEntry] = []
    if venv_root:
        venv_root_real = os.path.realpath(venv_root) if os.path.exists(venv_root) else ""
        _snapshot_dir_rec(venv_root, venv_root_real, "", plan.sp_rel, py_basename, saved)
    else:
        # Manifest-only Unix run (`--noenable_runfiles`): seed pyvenv.cfg,
        # site init files, any non-pycross venv entries from the manifest,
        # and interpreter from manifest.
        py_resolved = override_py or _resolve_actual_python(actual_spec, py_bin_rel, resolver)
        saved.append(_SavedEntry("pyvenv.cfg", is_symlink=False, force_overwrite=True, file_data=b""))
        _override_saved_python_symlink(saved, py_basename, py_resolved)
        seeded_rels = {"pyvenv.cfg", f"bin/{py_basename}"}
        for fname in ("bazel.pth", "_bazel_site_init.py"):
            src_f = _find_site_init_file(resolver, venv_root_rel, plan.sp_rel, fname)
            if src_f is not None:
                rel = f"{plan.sp_rel}/{fname}"
                seeded_rels.add(rel)
                with open(src_f, "rb") as f:
                    saved.append(
                        _SavedEntry(
                            rel,
                            is_symlink=False,
                            force_overwrite=True,
                            file_data=f.read(),
                        )
                    )
        if resolver.manifest:
            prefix = venv_root_rel.rstrip("/") + "/"
            for key, target_path in resolver.manifest.items():
                if not key.startswith(prefix) or not target_path:
                    continue
                rel = key[len(prefix) :]
                if not rel or rel in seeded_rels or rel.startswith("_materialized/"):
                    continue
                resolved_target = target_path
                if os.path.islink(target_path) and not os.path.exists(target_path):
                    raw_link = os.readlink(target_path)
                    if not os.path.isabs(raw_link):
                        key_dir = os.path.dirname(key)
                        norm_rf = os.path.normpath(os.path.join(key_dir, raw_link)).replace("\\", "/")
                        cand = resolver.resolve(norm_rf)
                        if cand is not None:
                            resolved_target = cand
                seeded_rels.add(rel)
                saved.append(
                    _SavedEntry(
                        rel,
                        is_symlink=True,
                        force_overwrite=False,
                        link_target=resolved_target,
                    )
                )

    for venv_rel, target_rel in _parse_runtime_venv_symlinks(kv):
        if any(e.rel_path == venv_rel for e in saved):
            continue
        target_path = resolver.resolve(target_rel)
        if target_path is not None:
            saved.append(
                _SavedEntry(
                    venv_rel,
                    is_symlink=True,
                    force_overwrite=False,
                    link_target=target_path,
                )
            )

    if not any(e.rel_path == "pyvenv.cfg" for e in saved):
        saved.append(_SavedEntry("pyvenv.cfg", is_symlink=False, force_overwrite=True, file_data=b""))

    if override_py:
        _override_saved_python_symlink(saved, py_basename, override_py)
    else:
        py_rel = f"bin/{py_basename}"
        has_valid_py = any(
            e.rel_path == py_rel and (e.is_symlink or not e.file_data.startswith(b"actual:")) for e in saved
        )
        if not has_valid_py:
            py_resolved = _resolve_actual_python(actual_spec, py_bin_rel, resolver)
            _override_saved_python_symlink(saved, py_basename, py_resolved)
    saved.sort(key=lambda e: e.rel_path)

    with open(stage2_full, "rb") as f:
        stage2_bytes = f.read()
    stage2_text = stage2_bytes.decode("utf-8")

    # Manifest-only Unix (`--noenable_runfiles`) has no venv_root mountpoint: go straight to tmpdir.
    if not venv_root:
        return _run_in_tmpdir_unix(
            plan=plan,
            resolver=resolver,
            saved=saved,
            py_basename=py_basename,
            stage2_text=stage2_text,
            interp_args=interp_args,
            user_args=user_args,
            debug=debug,
            t0=t0,
            t_plan=t_plan,
        )

    want_tmpfs = _should_try_tmpfs_mount(venv_root)
    mat_key = _compute_mat_key(plan.plan_hash, rf_dir or "", saved, stage2_bytes)
    mat_base = os.path.join(venv_root, "_materialized")
    target_dir = os.path.join(mat_base, mat_key)

    # Fast path 2: warm hit on persistent `_materialized/<mat_key>`.
    if not want_tmpfs:
        hit_stamp = os.path.join(target_dir, f".venv_plan_{mat_key}")
        hit_stage2 = os.path.join(target_dir, "_stage2_bootstrap.py")
        mat_python = os.path.join(target_dir, "bin", py_basename)
        if os.path.isfile(hit_stamp) and os.access(hit_stage2, os.R_OK) and os.access(mat_python, os.X_OK):
            if debug:
                sys.stderr.write(f"venv_launcher: hit key={mat_key} dest={target_dir} total_ms={_now_ms() - t0:.2f}\n")
                sys.stderr.flush()
            os.execv(mat_python, [mat_python, *interp_args, hit_stage2, *user_args])

    # Path 3: Linux private userns + tmpfs over `<venv_root>`.
    if want_tmpfs:
        t_m0 = _now_ms() if debug else 0.0
        mounted, m_err = _try_mount_tmpfs(venv_root)
        if mounted:
            t_m1 = _now_ms() if debug else 0.0
            _populate_venv_unix(venv_root, resolver, plan, saved, plan.plan_hash)
            mat_python = os.path.join(venv_root, "bin", py_basename)
            if debug:
                t_done = _now_ms()
                sys.stderr.write(
                    f"venv_launcher: tmpfs hash={plan.plan_hash} venv={venv_root} "
                    f"roots={len(plan.roots)} dirs={len(plan.dirs)} links={len(plan.links)} "
                    f"read_ms={t_plan - t0:.2f} mount_ms={t_m1 - t_m0:.2f} "
                    f"replay_ms={t_done - t_m1:.2f} total_ms={t_done - t0:.2f}\n"
                )
                sys.stderr.flush()
            os.execv(mat_python, [mat_python, *interp_args, stage2_full, *user_args])
        if debug:
            sys.stderr.write(
                f"venv_launcher: tmpfs unavailable (errno={m_err}: {os.strerror(m_err)}), falling back to disk\n"
            )
            sys.stderr.flush()

    # Path 4: Persistent disk materialization `<venv_root>/_materialized/<mat_key>`.
    if os.access(venv_root, os.W_OK):
        import shutil
        import tempfile

        try:
            os.makedirs(mat_base, exist_ok=True)
            tmp_dir = tempfile.mkdtemp(prefix=f".tmp-{mat_key}-", dir=mat_base)
            t_r0 = _now_ms() if debug else 0.0
            try:
                _populate_venv_unix(tmp_dir, resolver, plan, saved, mat_key)
                _write_rewritten_stage2_text(stage2_text, tmp_dir, target_dir)
                try:
                    os.rename(tmp_dir, target_dir)
                except OSError:
                    if os.path.isdir(target_dir):
                        shutil.rmtree(tmp_dir, ignore_errors=True)
                    else:
                        raise
            except OSError:
                shutil.rmtree(tmp_dir, ignore_errors=True)
                raise

            _prune_stale_materialized(mat_base, mat_key)
            mat_python = os.path.join(target_dir, "bin", py_basename)
            final_stage2 = os.path.join(target_dir, "_stage2_bootstrap.py")
            if debug:
                t_done = _now_ms()
                sys.stderr.write(
                    f"venv_launcher: disk key={mat_key} dest={target_dir} "
                    f"roots={len(plan.roots)} dirs={len(plan.dirs)} links={len(plan.links)} "
                    f"read_ms={t_plan - t0:.2f} replay_ms={t_done - t_r0:.2f} "
                    f"total_ms={t_done - t0:.2f}\n"
                )
                sys.stderr.flush()
            os.execv(mat_python, [mat_python, *interp_args, final_stage2, *user_args])
        except OSError:
            pass

    # Path 5: Read-only runfiles fallback (`TEST_TMPDIR` / `TMPDIR` / `/tmp`).
    return _run_in_tmpdir_unix(
        plan=plan,
        resolver=resolver,
        saved=saved,
        py_basename=py_basename,
        stage2_text=stage2_text,
        interp_args=interp_args,
        user_args=user_args,
        debug=debug,
        t0=t0,
        t_plan=t_plan,
    )


# ---------------------------------------------------------------------------
# Windows implementation
# ---------------------------------------------------------------------------


def _link_or_copy(src: str, dst: str) -> None:
    if os.path.lexists(dst):
        return
    os.makedirs(os.path.dirname(dst), exist_ok=True)
    is_dir = os.path.isdir(src)
    try:
        os.symlink(src, dst, target_is_directory=is_dir)
        return
    except OSError:
        pass
    import shutil

    if is_dir:
        shutil.copytree(src, dst)
    else:
        shutil.copy2(src, dst)


def _find_site_init_file(
    resolver: _RunfilesResolver,
    venv_root_rel: str,
    sp_rel: str,
    filename: str,
) -> str | None:
    found = resolver.resolve(f"{venv_root_rel}/{sp_rel}/{filename}")
    if found is not None and os.path.isfile(found):
        return found
    # Fallback for rules_python 1.7.x on Windows where site-packages may live
    # under lib/python*/site-packages.
    if resolver.runfiles_dir is not None:
        lib_dir = os.path.join(resolver.runfiles_dir, *venv_root_rel.split("/"), "lib")
        if os.path.isdir(lib_dir):
            for entry in sorted(os.listdir(lib_dir)):
                if entry.startswith("python"):
                    cand = os.path.join(lib_dir, entry, "site-packages", filename)
                    if os.path.isfile(cand):
                        return cand
    prefix = f"{venv_root_rel}/"
    suffix = f"/{filename}"
    for key, val in resolver.manifest.items():
        if key.startswith(prefix) and key.endswith(suffix) and os.path.isfile(val):
            return val
    return None


def _populate_venv(
    dest_dir: os.PathLike[str] | str,
    resolver: _RunfilesResolver,
    venv_root_rel: str,
    py_rel: str,
    actual_py: os.PathLike[str] | str,
    plan_hash: str,
    sp_rel: str,
    roots: list[str],
    dirs: list[str],
    links: list[tuple[str, int, str]],
    runtime_venv_symlinks: list[tuple[str, str]] | tuple[tuple[str, str], ...] = (),
) -> str:
    import shutil

    dest_str = os.fspath(dest_dir)
    actual_py_str = os.fspath(actual_py)
    actual_py_dir = os.path.dirname(actual_py_str)

    for d in dirs:
        os.makedirs(os.path.join(dest_str, *d.split("/")), exist_ok=True)
    for link_rel, idx, target_rel in links:
        src = resolver.resolve(f"{roots[idx]}/{target_rel}")
        if src is None:
            raise RuntimeError(f"Missing runfile for venv link: {roots[idx]}/{target_rel}")
        _link_or_copy(src, os.path.join(dest_str, *link_rel.split("/")))
    for venv_rel, target_rel in runtime_venv_symlinks:
        src = resolver.resolve(target_rel)
        if src is not None:
            _link_or_copy(src, os.path.join(dest_str, *venv_rel.split("/")))

    # Write PEP 405 pyvenv.cfg with `home = <actual_py_dir>` so a copied
    # python.exe (when symlinks aren't available on Windows) still locates stdlib.
    dst_cfg = os.path.join(dest_str, "pyvenv.cfg")
    with open(dst_cfg, "w", encoding="utf-8") as f:
        f.write(f"home = {actual_py_dir}\ninclude-system-site-packages = false\n")

    dst_sp = os.path.join(dest_str, *sp_rel.split("/"))
    os.makedirs(dst_sp, exist_ok=True)
    for fname in ("bazel.pth", "_bazel_site_init.py"):
        src_f = _find_site_init_file(resolver, venv_root_rel, sp_rel, fname)
        if src_f is not None:
            shutil.copy2(src_f, os.path.join(dst_sp, fname))

    dst_py = os.path.join(dest_str, *py_rel.replace("\\", "/").split("/"))
    os.makedirs(os.path.dirname(dst_py), exist_ok=True)
    _link_or_copy(actual_py_str, dst_py)
    if os.name == "nt":
        # Copy companion DLLs next to python.exe from the interpreter's directory
        # (and venv Scripts/ if present) so Windows DLL loading succeeds.
        dst_py_dir = os.path.dirname(dst_py)
        if os.path.isdir(actual_py_dir):
            for name in os.listdir(actual_py_dir):
                if name.lower().endswith(".dll"):
                    _link_or_copy(os.path.join(actual_py_dir, name), os.path.join(dst_py_dir, name))
        if resolver.runfiles_dir is not None:
            py_rel_dir = os.path.dirname(py_rel.replace("\\", "/"))
            src_scripts = os.path.join(
                resolver.runfiles_dir,
                *venv_root_rel.split("/"),
                *(py_rel_dir.split("/") if py_rel_dir else ()),
            )
            if os.path.isdir(src_scripts):
                for name in os.listdir(src_scripts):
                    if name.lower().endswith(".dll"):
                        _link_or_copy(os.path.join(src_scripts, name), os.path.join(dst_py_dir, name))

    with open(os.path.join(dest_str, f".venv_plan_{plan_hash}"), "wb"):
        pass
    return dst_py


def _run_windows(
    kv: dict[str, str],
    interp_args: list[str],
    user_args: list[str],
    resolver: _RunfilesResolver,
    stage2_full: str,
) -> int:
    import shutil
    import subprocess
    import tempfile

    venv_root_rel = kv["venv_root"]
    py_bin_rel = kv["python_binary"]
    actual_path = _resolve_actual_python(kv.get("python_binary_actual", ""), py_bin_rel, resolver)

    plan_rel = kv.get("venv_plan", "")
    if not plan_rel:
        return subprocess.call([actual_path, *interp_args, stage2_full, *user_args])

    plan_path = resolver.resolve(plan_rel)
    if plan_path is None:
        raise RuntimeError(f"Missing venv_plan: {plan_rel}")

    plan = _load_plan(plan_path)
    venv_prefix = venv_root_rel.rstrip("/") + "/"
    if py_bin_rel.startswith(venv_prefix):
        py_rel = py_bin_rel[len(venv_prefix) :]
    else:
        py_rel = f"Scripts/{os.path.basename(py_bin_rel)}"

    baked_stamp = resolver.resolve(f"{venv_root_rel}/.venv_plan_{plan.plan_hash}")
    if baked_stamp is not None and os.path.isfile(baked_stamp) and resolver.runfiles_dir is not None:
        mat_py = os.path.join(resolver.runfiles_dir, *venv_root_rel.split("/"), *py_rel.split("/"))
        return subprocess.call([mat_py, *interp_args, stage2_full, *user_args])

    tmp_dir = tempfile.mkdtemp(prefix=f"pycross-venv-{plan.plan_hash}-")
    try:
        mat_py = _populate_venv(
            dest_dir=tmp_dir,
            resolver=resolver,
            venv_root_rel=venv_root_rel,
            py_rel=py_rel,
            actual_py=actual_path,
            plan_hash=plan.plan_hash,
            sp_rel=plan.sp_rel,
            roots=plan.roots,
            dirs=plan.dirs,
            links=plan.links,
            runtime_venv_symlinks=_parse_runtime_venv_symlinks(kv),
        )
        stage2_rewritten = _rewrite_stage2_bootstrap(stage2_full, tmp_dir, plan.sp_rel)
        return subprocess.call([mat_py, *interp_args, stage2_rewritten, *user_args])
    finally:
        shutil.rmtree(tmp_dir, ignore_errors=True)


def main(argv: list[str] | None = None) -> int:
    debug = bool(
        os.environ.get("PYCROSS_VENV_PLAN_DEBUG")
        or os.environ.get("RULES_PYTHON_VENV_PLAN_DEBUG")
        or os.environ.get("RULES_PYTHON_BOOTSTRAP_VERBOSE")
    )
    t0 = _now_ms() if debug else 0.0

    args = sys.argv[1:] if argv is None else argv
    if not args:
        sys.stderr.write("Usage: venv_launcher.py <launch_info> [args...]\n")
        return 2
    info_path = args[0]
    user_args = args[1:]
    kv, interp_args = _parse_launch_info(info_path)

    stage2_rel = kv["stage2_bootstrap"]
    resolver = _discover_runfiles(info_path, stage2_rel)
    os.environ.setdefault("PYTHONSAFEPATH", "1")

    extra_env = os.environ.pop("RULES_PYTHON_ADDITIONAL_INTERPRETER_ARGS", "")
    if extra_env:
        import shlex

        interp_args = shlex.split(extra_env) + interp_args

    stage2_full = resolver.resolve(stage2_rel)
    if stage2_full is None:
        raise RuntimeError(f"Missing stage2_bootstrap: {stage2_rel}")

    if os.name == "nt":
        return _run_windows(kv, interp_args, user_args, resolver, stage2_full)
    return _run_unix(kv, interp_args, user_args, resolver, stage2_full, debug, t0)


if __name__ == "__main__":
    raise SystemExit(main())
