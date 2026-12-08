"""Writes a compact per-wheel venv layout manifest for `PycrossMakeVenvPlan`.

Output format (`venv_manifest.txt`):
    pycross-venv-manifest 1
    <scheme>\t<flags>\t<rel_dir>[\t<entry>...]

Where:
  - `<scheme>` is one of:
      `L` (site-packages), `B` (bin), `I` (include), `D` (data)
  - `<flags>` is `"-"` or a subset of `"cse"` in order:
      `c`: directory contains a comment-only `__init__.py` (or is its `__pycache__`)
      `s`: directory (or any descendant) contains a shared library (`.so`, `.dylib`, `.dll`, `.pyd`)
      `e`: directory (or any descendant) contains an ELF shared library with an escaping
           `$ORIGIN`/`${ORIGIN}` `DT_RPATH` or `DT_RUNPATH`
  - `<rel_dir>` is `""` for the scheme root or a POSIX relative path
  - `<entry>` is `<subdir>/` for directories and `<filename>` for files (sorted)
"""

from __future__ import annotations

import os
import posixpath
import struct
from pathlib import Path
from typing import BinaryIO
from typing import Dict
from typing import List
from typing import Optional
from typing import Set
from typing import Tuple

MANIFEST_HEADER = "pycross-venv-manifest 1"

_ELF_MAGIC = b"\x7fELF"
_ELFCLASS32 = 1
_ELFCLASS64 = 2
_ELFDATA2LSB = 1
_ELFDATA2MSB = 2
_ET_EXEC = 2
_ET_DYN = 3
_SHT_STRTAB = 3
_SHT_DYNAMIC = 6
_DT_NULL = 0
_DT_RPATH = 15
_DT_RUNPATH = 29

_SCHEMES: Tuple[Tuple[str, str], ...] = (
    ("L", "site-packages"),
    ("B", "bin"),
    ("I", "include"),
    ("D", "data"),
)


def _is_shared_lib_name(filename: str) -> bool:
    return filename.endswith((".so", ".dylib", ".dll", ".pyd")) or ".so." in filename


def _is_elf_candidate(filename: str) -> bool:
    return filename.endswith(".so") or ".so." in filename


def _is_comment_only_py(path: Path) -> bool:
    """Return True if a Python file has only whitespace and `#` comments."""
    try:
        with open(path, "rb") as f:
            raw = f.read()
    except OSError:
        return False
    if raw.startswith(b"\xef\xbb\xbf"):
        raw = raw[3:]
    for line in raw.splitlines():
        stripped = line.strip()
        if stripped and not stripped.startswith(b"#"):
            return False
    return True


def _get_strtab_entry(strtab: bytes, offset: int) -> str:
    if offset < 0 or offset >= len(strtab):
        return ""
    end = strtab.find(b"\0", offset)
    raw = strtab[offset:] if end < 0 else strtab[offset:end]
    return raw.decode("utf-8", "replace")


def _read_elf_rpaths(fh: BinaryIO) -> Optional[List[str]]:
    """Reads active RPATH/RUNPATH entries from an ELF file, or None if not ELF."""
    ident = fh.read(16)
    if len(ident) < 16 or ident[:4] != _ELF_MAGIC:
        return None
    ei_class = ident[4]
    ei_data = ident[5]
    if ei_class not in (_ELFCLASS32, _ELFCLASS64) or ei_data not in (_ELFDATA2LSB, _ELFDATA2MSB):
        return None

    endian = "<" if ei_data == _ELFDATA2LSB else ">"
    if ei_class == _ELFCLASS64:
        ehdr_fmt = struct.Struct(endian + "HHIQQQIHHHHHH")
        shdr_fmt = struct.Struct(endian + "IIQQQQIIQQ")
        dyn_fmt = struct.Struct(endian + "qQ")
    else:
        ehdr_fmt = struct.Struct(endian + "HHIIIIIHHHHHH")
        shdr_fmt = struct.Struct(endian + "IIIIIIIIII")
        dyn_fmt = struct.Struct(endian + "iI")

    ehdr_buf = fh.read(ehdr_fmt.size)
    if len(ehdr_buf) != ehdr_fmt.size:
        return None
    (
        e_type,
        _e_machine,
        _e_version,
        _e_entry,
        _e_phoff,
        e_shoff,
        _e_flags,
        _e_ehsize,
        _e_phentsize,
        _e_phnum,
        e_shentsize,
        e_shnum,
        _e_shstrndx,
    ) = ehdr_fmt.unpack(ehdr_buf)
    if e_type not in (_ET_EXEC, _ET_DYN) or not e_shoff or e_shentsize != shdr_fmt.size:
        return None

    fh.seek(e_shoff)
    shdrs = []
    if e_shnum == 0:
        first_buf = fh.read(shdr_fmt.size)
        if len(first_buf) != shdr_fmt.size:
            return None
        first_shdr = shdr_fmt.unpack(first_buf)
        e_shnum = first_shdr[5]
        shdrs.append(first_shdr)
        remaining = e_shnum - 1
    else:
        remaining = e_shnum

    for _ in range(remaining):
        buf = fh.read(shdr_fmt.size)
        if len(buf) != shdr_fmt.size:
            return None
        shdrs.append(shdr_fmt.unpack(buf))

    dyn_shdr = None
    for shdr in shdrs:
        if shdr[1] == _SHT_DYNAMIC:
            dyn_shdr = shdr
            break
    if dyn_shdr is None:
        return []

    strtab_idx = dyn_shdr[6]
    if strtab_idx >= len(shdrs):
        return []
    strtab_shdr = shdrs[strtab_idx]
    if strtab_shdr[1] != _SHT_STRTAB:
        return []

    fh.seek(strtab_shdr[4])
    dynstr = fh.read(strtab_shdr[5])

    fh.seek(dyn_shdr[4])
    rpath_str = ""
    runpath_str = ""
    for _ in range(dyn_shdr[5] // dyn_fmt.size):
        buf = fh.read(dyn_fmt.size)
        if len(buf) != dyn_fmt.size:
            break
        d_tag, d_val = dyn_fmt.unpack(buf)
        if d_tag == _DT_NULL:
            break
        elif d_tag == _DT_RPATH:
            rpath_str = _get_strtab_entry(dynstr, d_val)
        elif d_tag == _DT_RUNPATH:
            runpath_str = _get_strtab_entry(dynstr, d_val)

    active_str = runpath_str if runpath_str else rpath_str
    if not active_str:
        return []
    return [p for p in active_str.split(":") if p]


def _has_escaping_origin_rpath(so_path: Path, so_dir: str, own_dirs: Set[str]) -> bool:
    try:
        if not so_path.is_file():
            return False
        with open(so_path, "rb") as fh:
            rpaths = _read_elf_rpaths(fh)
    except OSError:
        return False
    if not rpaths:
        return False

    for entry in rpaths:
        after = None
        for token in ("$ORIGIN/", "${ORIGIN}/"):
            if entry.startswith(token):
                after = entry[len(token) :]
                break
        if not after:
            continue
        norm = posixpath.normpath(posixpath.join(so_dir, after) if so_dir else after)
        if norm == ".":
            if so_dir:
                return True
            continue
        if norm.startswith(".."):
            return True
        if norm not in own_dirs:
            return True
    return False


def _mark_ancestors(target_set: Set[str], rel_dir: str) -> None:
    p = rel_dir
    while True:
        target_set.add(p)
        if not p:
            break
        p = posixpath.dirname(p)


def _scan_scheme_dir(scheme: str, root: Path) -> List[str]:
    if not root.is_dir():
        return []

    entries_by_dir: Dict[str, Tuple[List[str], List[str]]] = {}
    own_dirs: Set[str] = set()
    shared_lib_dirs: Set[str] = set()
    escaping_dirs: Set[str] = set()
    comment_init_dirs: Set[str] = set()
    elf_candidates: List[Tuple[str, Path]] = []

    def _walk(rel: str, cur_path: Path, parent_comment_init: bool = False) -> None:
        subdirs: List[str] = []
        files: List[str] = []
        with os.scandir(cur_path) as it:
            for entry in sorted(it, key=lambda e: e.name):
                name = entry.name
                if not rel and name.startswith("."):
                    continue
                if entry.is_dir(follow_symlinks=False):
                    subdirs.append(name)
                else:
                    files.append(name)

        entries_by_dir[rel] = (subdirs, files)
        if rel:
            own_dirs.add(rel)

        if scheme == "L":
            has_shared = False
            for fn in files:
                if _is_shared_lib_name(fn):
                    has_shared = True
                if _is_elf_candidate(fn):
                    elf_candidates.append((rel, cur_path / fn))
            if has_shared:
                _mark_ancestors(shared_lib_dirs, rel)

            comment_init = False
            if "__init__.py" in files and _is_comment_only_py(cur_path / "__init__.py"):
                comment_init = True
                comment_init_dirs.add(rel)
            elif parent_comment_init and posixpath.basename(rel) == "__pycache__":
                comment_init_dirs.add(rel)
        else:
            comment_init = False

        for sub in subdirs:
            child_rel = f"{rel}/{sub}" if rel else sub
            _walk(child_rel, cur_path / sub, comment_init and sub == "__pycache__")

    _walk("", root)

    # Check escaping $ORIGIN RPATHs once all own_dirs of this wheel are known.
    if scheme == "L" and elf_candidates:
        for so_dir, so_path in elf_candidates:
            if so_dir in escaping_dirs:
                continue
            if _has_escaping_origin_rpath(so_path, so_dir, own_dirs):
                _mark_ancestors(escaping_dirs, so_dir)

    lines: List[str] = []
    for rel in sorted(entries_by_dir):
        subdirs, files = entries_by_dir[rel]
        flag_chars = []
        if rel in comment_init_dirs:
            flag_chars.append("c")
        if rel in shared_lib_dirs:
            flag_chars.append("s")
        if rel in escaping_dirs:
            flag_chars.append("e")
        flags = "".join(flag_chars) if flag_chars else "-"
        items = [f"{d}/" for d in subdirs] + files
        if items:
            lines.append("\t".join((scheme, flags, rel, *items)))
        else:
            lines.append("\t".join((scheme, flags, rel)))
    return lines


def write_venv_manifest(dest_dir: Path, output_path: Path) -> None:
    """Scans an installed wheel directory and writes `venv_manifest.txt`."""
    lines: List[str] = [MANIFEST_HEADER]
    for scheme, subdir in _SCHEMES:
        lines.extend(_scan_scheme_dir(scheme, dest_dir / subdir))
    output_path.parent.mkdir(parents=True, exist_ok=True)
    output_path.write_text("\n".join(lines) + "\n", encoding="utf-8")
