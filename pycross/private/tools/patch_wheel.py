"""Surgically patch Python wheel (.whl) archives and regenerate .dist-info/RECORD.

Stdlib-only so the same tool runs both inside repository rules (`pycross_wheel_file`)
and inside Bazel build actions (`pycross_patch_wheel` for sdist/build_target wheels).

For standard non-ZIP64 archives without data descriptors, untouched entries are
raw-copied (local file header + compressed payload) without decompression or
recompression, keeping large wheels fast while writing deterministic metadata
and updated SHA-256 RECORD digests for modified and added files.
"""

from __future__ import annotations

import argparse
import base64
import csv
import fnmatch
import hashlib
import io
import os
import shutil
import stat
import struct
import sys
import tempfile
import zipfile
import zlib
from pathlib import Path
from typing import BinaryIO
from typing import Sequence

from pycross_patch import PatchError
from pycross_patch import PatchParseError
from pycross_patch import apply_patches_in_memory_or_exit
from pycross_patch import touched_paths

_LOCAL_HEADER_SIG = b"PK\x03\x04"
_CD_HEADER_SIG = 0x02014B50
_EOCD_SIG = 0x06054B50
_FLAG_DATA_DESCRIPTOR = 0x08
_FLAG_UTF8 = 0x800
_EXTRA_ZIP64 = 0x0001
_EXTRA_UNICODE_PATH = 0x7075
_ZIP32_LIMIT = 0xFFFFFFFF
_ZIP32_MAX_ENTRIES = 0xFFFF
_RAW_COPY_SIZE_GUARD = 0xE0000000
_COPY_CHUNK_SIZE = 1024 * 1024

# Deterministic DOS timestamp for modified/added entries: 1980-01-01 00:00:00.
_DETERMINISTIC_DATE_TIME = (1980, 1, 1, 0, 0, 0)
_DETERMINISTIC_DOS_TIME = 0
_DETERMINISTIC_DOS_DATE = (0 << 9) | (1 << 5) | 1  # 0x0021


def _read_multiline_param_file(path: str) -> list[str]:
    with open(path, encoding="utf-8", newline="\n") as f:
        content = f.read()
    if not content:
        return []
    lines = content.split("\n")
    if content.endswith("\n"):
        lines.pop()
    return lines


def _expand_param_files(argv: Sequence[str]) -> list[str]:
    expanded: list[str] = []
    for arg in argv:
        if arg.startswith("--params-file="):
            expanded.extend(_read_multiline_param_file(arg[len("--params-file=") :]))
        else:
            expanded.append(arg)
    return expanded


def _find_record_member(names: Sequence[str]) -> str | None:
    for name in sorted(names):
        parts = name.split("/")
        if len(parts) == 2 and parts[0].endswith(".dist-info") and parts[1] == "RECORD":
            return name
    return None


def _is_record_path(rel_path: str) -> bool:
    parts = rel_path.split("/")
    return len(parts) == 2 and parts[0].endswith(".dist-info") and parts[1] == "RECORD"


def _record_digest_and_size(data: bytes) -> tuple[str, str]:
    digest = base64.urlsafe_b64encode(hashlib.sha256(data).digest()).rstrip(b"=").decode("ascii")
    return f"sha256={digest}", str(len(data))


def _update_record_bytes(
    orig_record: bytes,
    record_member: str,
    modified_files: dict[str, tuple[bytes, int]],
    deleted_files: set[str],
) -> bytes:
    """Rewrite .dist-info/RECORD with real SHA-256 digests and sizes for changed/added entries."""
    kept_rows: list[list[str]] = []
    reader = csv.reader(io.StringIO(orig_record.decode("utf-8-sig", "replace")))
    for row in reader:
        if not row:
            continue
        path = row[0]
        if path == record_member or path in deleted_files or path in modified_files:
            continue
        kept_rows.append(row)

    out = io.StringIO()
    writer = csv.writer(out, lineterminator="\n")
    for row in kept_rows:
        writer.writerow(row)
    for rel in sorted(modified_files.keys()):
        if rel == record_member:
            continue
        data, _mode = modified_files[rel]
        sha_str, size_str = _record_digest_and_size(data)
        writer.writerow([rel, sha_str, size_str])
    writer.writerow([record_member, "", ""])
    return out.getvalue().encode("utf-8")


def _has_unsafe_extra(extra: bytes) -> bool:
    """Return True if ZIP extra bytes contain ZIP64 (0x0001), Unicode Path (0x7075), or malformed TLV."""
    pos = 0
    n = len(extra)
    while pos < n:
        if pos + 4 > n:
            return True
        header_id, data_size = struct.unpack_from("<HH", extra, pos)
        pos += 4 + data_size
        if pos > n:
            return True
        if header_id in (_EXTRA_ZIP64, _EXTRA_UNICODE_PATH):
            return True
    return False


def _can_raw_copy(wheel_path: Path, infos: Sequence[zipfile.ZipInfo], added_count: int) -> bool:
    if wheel_path.stat().st_size >= _RAW_COPY_SIZE_GUARD:
        return False
    if len(infos) + added_count >= _ZIP32_MAX_ENTRIES:
        return False
    for info in infos:
        if info.flag_bits & _FLAG_DATA_DESCRIPTOR:
            return False
        if info.volume != 0:
            return False
        if _has_unsafe_extra(info.extra or b""):
            return False
        if info.compress_size >= _ZIP32_LIMIT or info.file_size >= _ZIP32_LIMIT or info.header_offset >= _ZIP32_LIMIT:
            return False
    return True


def _write_new_zip_entry(
    out_f: BinaryIO,
    rel_name: str,
    data: bytes,
    posix_mode: int,
) -> bytes:
    """Write one compressed entry to `out_f` and return its 46+ byte central directory record."""
    local_offset = out_f.tell()
    fname_bytes = rel_name.encode("utf-8")
    flag_bits = _FLAG_UTF8 if any(b >= 0x80 for b in fname_bytes) else 0
    crc = zlib.crc32(data) & 0xFFFFFFFF
    compressor = zlib.compressobj(zlib.Z_DEFAULT_COMPRESSION, zlib.DEFLATED, -zlib.MAX_WBITS)
    compressed = compressor.compress(data) + compressor.flush()
    compress_type = zipfile.ZIP_DEFLATED
    if len(compressed) >= len(data):
        compressed = data
        compress_type = zipfile.ZIP_STORED

    if (
        local_offset >= _ZIP32_LIMIT
        or len(data) >= _ZIP32_LIMIT
        or len(compressed) >= _ZIP32_LIMIT
        or len(fname_bytes) > 0xFFFF
    ):
        raise OverflowError("Entry exceeds ZIP32 limits; falling back to ZIP64 writer")

    local_hdr = struct.pack(
        "<4sHHHHHIIIHH",
        _LOCAL_HEADER_SIG,
        20,  # extract_version (2.0)
        flag_bits,
        compress_type,
        _DETERMINISTIC_DOS_TIME,
        _DETERMINISTIC_DOS_DATE,
        crc,
        len(compressed),
        len(data),
        len(fname_bytes),
        0,  # extra_len
    )
    out_f.write(local_hdr)
    out_f.write(fname_bytes)
    out_f.write(compressed)

    external_attr = (posix_mode & 0xFFFF) << 16
    cd_hdr = struct.pack(
        "<IHHHHHHIIIHHHHHII",
        _CD_HEADER_SIG,
        (3 << 8) | 20,  # create_system=Unix (3), create_version=2.0
        20,  # extract_version
        flag_bits,
        compress_type,
        _DETERMINISTIC_DOS_TIME,
        _DETERMINISTIC_DOS_DATE,
        crc,
        len(compressed),
        len(data),
        len(fname_bytes),
        0,  # extra_len
        0,  # comment_len
        0,  # disk_start
        0,  # internal_attr
        external_attr,
        local_offset,
    )
    return cd_hdr + fname_bytes


def _raw_copy_entry(src_f: BinaryIO, out_f: BinaryIO, info: zipfile.ZipInfo) -> bytes:
    """Raw-copy one untouched zip entry without decompressing/recompressing it."""
    local_offset = out_f.tell()
    if local_offset >= _ZIP32_LIMIT:
        raise OverflowError("Local header offset exceeds ZIP32 limits; falling back to ZIP64 writer")

    src_f.seek(info.header_offset)
    hdr = src_f.read(30)
    if len(hdr) != 30 or hdr[:4] != _LOCAL_HEADER_SIG:
        raise ValueError(f"Invalid local file header for {info.filename!r} at offset {info.header_offset}")

    _sig, _ext_ver, local_flags, _comp, dos_time, dos_date, _crc, _csize, _fsize, fname_len, extra_len = struct.unpack(
        "<4sHHHHHIIIHH", hdr
    )
    if local_flags & _FLAG_DATA_DESCRIPTOR:
        raise ValueError(f"Local header for {info.filename!r} uses data descriptor")

    local_fname = src_f.read(fname_len)
    local_extra = src_f.read(extra_len)
    if len(local_fname) != fname_len or len(local_extra) != extra_len:
        raise ValueError(f"Unexpected EOF in local header for {info.filename!r}")
    if _has_unsafe_extra(local_extra):
        raise ValueError(f"Local header for {info.filename!r} has ZIP64 or Unicode Path extra field")

    fname_bytes = info.filename.encode("utf-8") if (info.flag_bits & _FLAG_UTF8) else info.filename.encode("cp437")
    if local_fname != fname_bytes:
        raise ValueError(f"Local header filename mismatch for {info.filename!r}")

    out_f.write(hdr)
    out_f.write(local_fname)
    out_f.write(local_extra)

    remaining = info.compress_size
    while remaining > 0:
        chunk = src_f.read(min(_COPY_CHUNK_SIZE, remaining))
        if not chunk:
            raise ValueError(f"Unexpected EOF while copying {info.filename!r}")
        out_f.write(chunk)
        remaining -= len(chunk)

    cd_extra = info.extra or b""
    comment_bytes = info.comment or b""
    create_ver = (info.create_system << 8) | info.create_version
    cd_hdr = struct.pack(
        "<IHHHHHHIIIHHHHHII",
        _CD_HEADER_SIG,
        create_ver,
        info.extract_version,
        info.flag_bits,
        info.compress_type,
        dos_time,
        dos_date,
        info.CRC,
        info.compress_size,
        info.file_size,
        len(fname_bytes),
        len(cd_extra),
        len(comment_bytes),
        0,
        info.internal_attr,
        info.external_attr,
        local_offset,
    )
    return cd_hdr + fname_bytes + cd_extra + comment_bytes


def _should_drop_empty_dir(
    dir_entry: str,
    deleted_files: set[str],
    live_files: set[str],
) -> bool:
    """Drop an explicit directory entry if a patch deleted files under it and left it empty."""
    prefix = dir_entry if dir_entry.endswith("/") else dir_entry + "/"
    had_deleted = any(f.startswith(prefix) for f in deleted_files)
    if not had_deleted:
        return False
    return not any(f.startswith(prefix) for f in live_files)


def _rewrite_zip_raw_copy(
    src_wheel: Path,
    dst_wheel: Path,
    infos: Sequence[zipfile.ZipInfo],
    modified_files: dict[str, tuple[bytes, int]],
    deleted_files: set[str],
    live_files: set[str],
) -> None:
    written_modified: set[str] = set()
    cd_records: list[bytes] = []

    with src_wheel.open("rb") as src_f, dst_wheel.open("wb") as out_f:
        for info in infos:
            name = info.filename
            if name in deleted_files:
                continue
            if name.endswith("/") and _should_drop_empty_dir(name, deleted_files, live_files):
                continue
            if name in modified_files:
                if name in written_modified:
                    continue
                data, posix_mode = modified_files[name]
                cd_records.append(_write_new_zip_entry(out_f, name, data, posix_mode))
                written_modified.add(name)
            else:
                cd_records.append(_raw_copy_entry(src_f, out_f, info))

        for name in sorted(modified_files.keys()):
            if name in written_modified:
                continue
            data, posix_mode = modified_files[name]
            cd_records.append(_write_new_zip_entry(out_f, name, data, posix_mode))

        cd_offset = out_f.tell()
        cd_bytes = b"".join(cd_records)
        if cd_offset >= _ZIP32_LIMIT or len(cd_bytes) >= _ZIP32_LIMIT or len(cd_records) >= _ZIP32_MAX_ENTRIES:
            raise OverflowError("Output wheel exceeds ZIP32 limits; falling back to ZIP64 writer")
        out_f.write(cd_bytes)
        eocd = struct.pack(
            "<IHHHHIIH",
            _EOCD_SIG,
            0,
            0,
            len(cd_records),
            len(cd_records),
            len(cd_bytes),
            cd_offset,
            0,
        )
        out_f.write(eocd)


def _rewrite_zip_stdlib(
    src_wheel: Path,
    dst_wheel: Path,
    infos: Sequence[zipfile.ZipInfo],
    modified_files: dict[str, tuple[bytes, int]],
    deleted_files: set[str],
    live_files: set[str],
) -> None:
    written_modified: set[str] = set()
    with (
        zipfile.ZipFile(src_wheel, "r") as src_z,
        zipfile.ZipFile(dst_wheel, "w", compression=zipfile.ZIP_DEFLATED, allowZip64=True) as dst_z,
    ):
        for info in infos:
            name = info.filename
            if name in deleted_files:
                continue
            if name.endswith("/") and _should_drop_empty_dir(name, deleted_files, live_files):
                continue
            if name in modified_files:
                if name in written_modified:
                    continue
                data, posix_mode = modified_files[name]
                new_info = zipfile.ZipInfo(name, date_time=_DETERMINISTIC_DATE_TIME)
                new_info.compress_type = zipfile.ZIP_DEFLATED
                new_info.create_system = 3
                new_info.external_attr = (posix_mode & 0xFFFF) << 16
                dst_z.writestr(new_info, data)
                written_modified.add(name)
            else:
                new_info = zipfile.ZipInfo(name, date_time=info.date_time)
                new_info.compress_type = info.compress_type
                new_info.create_system = info.create_system
                new_info.external_attr = info.external_attr
                new_info.internal_attr = info.internal_attr
                new_info.comment = info.comment
                dst_z.writestr(new_info, src_z.read(info))

        for name in sorted(modified_files.keys()):
            if name in written_modified:
                continue
            data, posix_mode = modified_files[name]
            new_info = zipfile.ZipInfo(name, date_time=_DETERMINISTIC_DATE_TIME)
            new_info.compress_type = zipfile.ZIP_DEFLATED
            new_info.create_system = 3
            new_info.external_attr = (posix_mode & 0xFFFF) << 16
            dst_z.writestr(new_info, data)


def _compute_posix_mode(orig_external_attr: int | None, is_executable: bool) -> int:
    if orig_external_attr is not None:
        base_mode = (orig_external_attr >> 16) & 0xFFFF
        if stat.S_IMODE(base_mode):
            if not stat.S_IFMT(base_mode):
                base_mode |= stat.S_IFREG
            if is_executable:
                return base_mode | ((base_mode & 0o444) >> 2)
            return base_mode & ~0o111
    return 0o100755 if is_executable else 0o100644


def patch_wheel(
    src_wheel: Path,
    dst_wheel: Path,
    patches: Sequence[Path],
) -> None:
    """Apply unified diff `patches` to `src_wheel` and write the patched archive to `dst_wheel`.

    `src_wheel` and `dst_wheel` may be the same path (written atomically via a temp file).
    """
    if not patches:
        if src_wheel.resolve() != dst_wheel.resolve():
            dst_wheel.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(src_wheel, dst_wheel)
        return

    all_touched: set[str] = set()
    for p in patches:
        try:
            all_touched |= touched_paths(p)
        except PatchParseError as e:
            raise SystemExit(f"error: failed to parse patch file: {p}: {e}") from e
        except PatchError as e:
            raise SystemExit(f"error: failed to apply patch file: {p}: {e}") from e

    for rel in sorted(all_touched):
        if _is_record_path(rel):
            raise SystemExit(
                f"error: wheel patch must not modify '{rel}' directly; RECORD is regenerated automatically."
            )

    with zipfile.ZipFile(src_wheel, "r") as z:
        infos = z.infolist()
        info_by_name = {info.filename: info for info in infos}
        record_member = _find_record_member(info_by_name.keys())
        orig_record_bytes = z.read(record_member) if record_member else None

        all_files = {name for name in info_by_name if not name.endswith("/")}
        explicit_dirs = {name.rstrip("/") for name in info_by_name if name.endswith("/") and name != "/"}
        initial_empty_dirs = {d for d in explicit_dirs if not any(f.startswith(d + "/") for f in all_files)}

        initial_files: dict[str, tuple[bytes, bool]] = {}
        orig_attrs: dict[str, int] = {}
        for rel in sorted(all_touched):
            info = info_by_name.get(rel)
            if info is None or info.filename.endswith("/"):
                continue
            orig_attrs[rel] = info.external_attr
            mode = (info.external_attr >> 16) & 0o777
            initial_files[rel] = (z.read(info), bool(mode & 0o111))

    patched_files, deleted_files = apply_patches_in_memory_or_exit(
        all_files,
        initial_files,
        patches,
        initial_empty_dirs=initial_empty_dirs,
    )

    modified_files: dict[str, tuple[bytes, int]] = {}
    for rel in sorted(patched_files.keys()):
        if _is_record_path(rel):
            raise SystemExit(
                f"error: wheel patch must not modify '{rel}' directly; RECORD is regenerated automatically."
            )
        data, is_exec = patched_files[rel]
        posix_mode = _compute_posix_mode(orig_attrs.get(rel), is_exec)
        modified_files[rel] = (data, posix_mode)
    for rel in sorted(deleted_files):
        if _is_record_path(rel):
            raise SystemExit(
                f"error: wheel patch must not modify '{rel}' directly; RECORD is regenerated automatically."
            )

    if record_member is not None and orig_record_bytes is not None:
        record_mode = _compute_posix_mode(info_by_name[record_member].external_attr, is_executable=False)
        new_record = _update_record_bytes(orig_record_bytes, record_member, modified_files, deleted_files)
        modified_files[record_member] = (new_record, record_mode)

    live_files = {
        info.filename for info in infos if not info.filename.endswith("/") and info.filename not in deleted_files
    } | set(modified_files.keys())

    dst_wheel.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_out_str = tempfile.mkstemp(prefix=".patch_wheel_", suffix=".whl", dir=str(dst_wheel.parent))
    os.close(fd)
    tmp_out = Path(tmp_out_str)
    try:
        added_count = sum(1 for k in modified_files if k not in info_by_name)
        if _can_raw_copy(src_wheel, infos, added_count):
            try:
                _rewrite_zip_raw_copy(src_wheel, tmp_out, infos, modified_files, deleted_files, live_files)
            except (OverflowError, ValueError, struct.error):
                _rewrite_zip_stdlib(src_wheel, tmp_out, infos, modified_files, deleted_files, live_files)
        else:
            _rewrite_zip_stdlib(src_wheel, tmp_out, infos, modified_files, deleted_files, live_files)
        os.chmod(tmp_out, 0o644)
        if os.name == "nt" and dst_wheel.exists():
            try:
                os.chmod(dst_wheel, stat.S_IWRITE | stat.S_IREAD)
            except OSError:
                pass
        os.replace(tmp_out, dst_wheel)
    except BaseException:
        try:
            if os.name == "nt":
                os.chmod(tmp_out, stat.S_IWRITE | stat.S_IREAD)
            tmp_out.unlink(missing_ok=True)
        except OSError:
            pass
        raise


def select_matching_patches(
    wheel_filename: str,
    unconditional_patches: Sequence[Path],
    match_patches: Sequence[tuple[str, Path]],
) -> list[Path]:
    """Return deduplicated patch paths matching `wheel_filename`, preserving order."""
    selected: list[Path] = []
    seen: set[Path] = set()
    for p in unconditional_patches:
        if p not in seen:
            seen.add(p)
            selected.append(p)
    for pattern, p in match_patches:
        if fnmatch.fnmatchcase(wheel_filename, pattern) and p not in seen:
            seen.add(p)
            selected.append(p)
    return selected


def parse_flags(argv: Sequence[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Surgically patch a Python wheel (.whl) archive.")
    parser.add_argument("--wheel", type=Path, default=None, help="Input .whl file path.")
    parser.add_argument("--wheel-dir", type=Path, default=None, help="Directory containing a single .whl file.")
    parser.add_argument("--output", type=Path, default=None, help="Output .whl file path.")
    parser.add_argument("--output-dir", type=Path, default=None, help="Output directory to write the wheel into.")
    parser.add_argument(
        "--patch",
        dest="patches",
        action="append",
        type=Path,
        default=[],
        help="Unified diff patch file to apply unconditionally.",
    )
    parser.add_argument(
        "--match-patch",
        dest="match_patches",
        action="append",
        nargs=2,
        metavar=("GLOB", "PATCH"),
        default=[],
        help="Apply PATCH when the wheel filename matches fnmatchcase GLOB.",
    )
    raw = list(sys.argv[1:]) if argv is None else list(argv)
    return parser.parse_args(_expand_param_files(raw))


def main(argv: Sequence[str] | None = None) -> None:
    args = parse_flags(argv)
    if bool(args.wheel) == bool(args.wheel_dir):
        raise SystemExit("error: specify exactly one of --wheel or --wheel-dir")
    if bool(args.output) == bool(args.output_dir):
        raise SystemExit("error: specify exactly one of --output or --output-dir")

    if args.wheel_dir is not None:
        wheels = sorted(args.wheel_dir.glob("*.whl"))
        if len(wheels) != 1:
            raise SystemExit(f"error: expected 1 wheel in {args.wheel_dir}, found {len(wheels)}")
        src_wheel = wheels[0]
    else:
        src_wheel = args.wheel

    dst_wheel = (args.output_dir / src_wheel.name) if args.output_dir is not None else args.output
    match_rules = [(glob, Path(p)) for glob, p in args.match_patches]
    matched = select_matching_patches(src_wheel.name, args.patches, match_rules)
    patch_wheel(src_wheel, dst_wheel, matched)


if __name__ == "__main__":
    main()
