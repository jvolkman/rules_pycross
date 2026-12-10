"""Unit tests for pycross/private/tools/patch_wheel.py."""

from __future__ import annotations

import base64
import csv
import hashlib
import io
import stat
import struct
import tempfile
import unittest
import zipfile
from pathlib import Path

from installer.sources import WheelFile

from pycross.private.tools import inspect_package
from pycross.private.tools import patch_wheel


def _record_entry(data: bytes) -> tuple[str, str]:
    digest = base64.urlsafe_b64encode(hashlib.sha256(data).digest()).rstrip(b"=").decode("ascii")
    return f"sha256={digest}", str(len(data))


def _make_wheel(
    path: Path,
    files: dict[str, bytes | tuple[bytes, int]],
    *,
    explicit_dirs: tuple[str, ...] = (),
    dist_info: str = "demo-1.0.0.dist-info",
    include_record: bool = True,
) -> Path:
    """Create a synthetic wheel archive with valid METADATA, WHEEL, and RECORD."""
    all_files: dict[str, tuple[bytes, int]] = {
        f"{dist_info}/METADATA": (b"Metadata-Version: 2.1\nName: demo\nVersion: 1.0.0\n", 0o100644),
        f"{dist_info}/WHEEL": (
            b"Wheel-Version: 1.0\nGenerator: test\nRoot-Is-Purelib: true\nTag: py3-none-any\n",
            0o100644,
        ),
    }
    for name, val in files.items():
        if isinstance(val, tuple):
            all_files[name] = val
        else:
            all_files[name] = (val, 0o100644)

    record_rows: list[list[str]] = []
    path.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(path, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        for d in explicit_dirs:
            di = zipfile.ZipInfo(d if d.endswith("/") else d + "/", date_time=(2024, 5, 6, 7, 8, 10))
            di.create_system = 3
            di.external_attr = 0o040755 << 16
            zf.writestr(di, b"")
        for name in sorted(all_files.keys()):
            data, mode = all_files[name]
            zi = zipfile.ZipInfo(name, date_time=(2024, 5, 6, 7, 8, 10))
            zi.compress_type = zipfile.ZIP_DEFLATED
            zi.create_system = 3
            zi.external_attr = mode << 16
            zf.writestr(zi, data)
            sha, size = _record_entry(data)
            record_rows.append([name, sha, size])
        if include_record:
            rec_name = f"{dist_info}/RECORD"
            record_rows.append([rec_name, "", ""])
            buf = io.StringIO()
            writer = csv.writer(buf, lineterminator="\n")
            writer.writerows(record_rows)
            rec_zi = zipfile.ZipInfo(rec_name, date_time=(2024, 5, 6, 7, 8, 10))
            rec_zi.compress_type = zipfile.ZIP_DEFLATED
            rec_zi.create_system = 3
            rec_zi.external_attr = 0o100644 << 16
            zf.writestr(rec_zi, buf.getvalue().encode("utf-8"))
    return path


def _make_data_descriptor_wheel(path: Path) -> Path:
    """Create a valid ZIP with flag bit 0x08 (data descriptor) to force stdlib fallback."""
    # Write standard zip first, then rewrite entries with bit 3 set and trailing data descriptors.
    raw_tmp = path.with_suffix(".tmp.whl")
    _make_wheel(raw_tmp, {"demo/__init__.py": b"VALUE = 1\n", "demo/keep.py": b"KEEP = 1\n"})
    with zipfile.ZipFile(raw_tmp, "r") as zf:
        entries = [(info, zf.read(info)) for info in zf.infolist()]
    raw_tmp.unlink()

    cd_records: list[bytes] = []
    with path.open("wb") as out_f:
        for info, data in entries:
            local_offset = out_f.tell()
            fname = info.filename.encode("utf-8")
            crc = zipfile.crc32(data) & 0xFFFFFFFF
            flags = info.flag_bits | 0x08
            # Store uncompressed with data descriptor (sizes/crc zeroed in local header).
            local_hdr = struct.pack(
                "<4sHHHHHIIIHH",
                b"PK\x03\x04",
                20,
                flags,
                zipfile.ZIP_STORED,
                0,
                0x0021,
                0,
                0,
                0,
                len(fname),
                0,
            )
            out_f.write(local_hdr)
            out_f.write(fname)
            out_f.write(data)
            out_f.write(struct.pack("<4sIII", b"PK\x07\x08", crc, len(data), len(data)))
            cd_hdr = struct.pack(
                "<IHHHHHHIIIHHHHHII",
                0x02014B50,
                (3 << 8) | 20,
                20,
                flags,
                zipfile.ZIP_STORED,
                0,
                0x0021,
                crc,
                len(data),
                len(data),
                len(fname),
                0,
                0,
                0,
                0,
                info.external_attr,
                local_offset,
            )
            cd_records.append(cd_hdr + fname)
        cd_offset = out_f.tell()
        cd_bytes = b"".join(cd_records)
        out_f.write(cd_bytes)
        out_f.write(
            struct.pack(
                "<IHHHHIIH",
                0x06054B50,
                0,
                0,
                len(cd_records),
                len(cd_records),
                len(cd_bytes),
                cd_offset,
                0,
            )
        )
    return path


class PatchWheelTest(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.tmp = Path(self._tmp.name)

    def tearDown(self):
        self._tmp.cleanup()

    def _write_patch(self, name: str, content: str) -> Path:
        p = self.tmp / name
        p.write_text(content, encoding="utf-8", newline="\n")
        return p

    def _assert_valid_wheel_and_record(self, whl: Path, dist_info: str = "demo-1.0.0.dist-info") -> dict[str, bytes]:
        with zipfile.ZipFile(whl, "r") as zf:
            self.assertIsNone(zf.testzip())
            contents = {info.filename: zf.read(info) for info in zf.infolist() if not info.filename.endswith("/")}

        rec_name = f"{dist_info}/RECORD"
        self.assertIn(rec_name, contents)
        rows = list(csv.reader(io.StringIO(contents[rec_name].decode("utf-8"))))
        record_map = {r[0]: (r[1], r[2]) for r in rows}
        self.assertEqual(set(record_map.keys()), set(contents.keys()))
        for name, data in contents.items():
            if name == rec_name:
                self.assertEqual(record_map[name], ("", ""))
            else:
                self.assertEqual(record_map[name], _record_entry(data), msg=f"RECORD mismatch for {name}")

        # Verify pypa/installer opens and iterates all contents cleanly.
        with WheelFile.open(whl) as wf:
            seen = {rec[0] for rec, _stream, _exec in wf.get_contents()}
            self.assertEqual(seen, set(contents.keys()))
        return contents

    def test_modify_add_delete_rename_mode_and_inspect(self):
        src = _make_wheel(
            self.tmp / "demo-1.0.0-py3-none-any.whl",
            {
                "demo/__init__.py": b"VALUE = 1\n",
                "demo/obsolete/old.py": b"OLD = True\n",
                "demo/orig_name.py": b"RENAMED = 42\n",
                "demo/script.sh": (b"#!/bin/sh\necho hi\n", 0o100644),
                "demo/untouched.bin": b"B" * 4096,
            },
            explicit_dirs=("demo/", "demo/obsolete/"),
        )
        p1 = self._write_patch(
            "p1.patch",
            "--- a/demo/__init__.py\n"
            "+++ b/demo/__init__.py\n"
            "@@ -1 +1 @@\n"
            "-VALUE = 1\n"
            "+VALUE = 2\n"
            "--- /dev/null\n"
            "+++ b/injected_top.py\n"
            "@@ -0,0 +1 @@\n"
            "+INJECTED = True\n"
            "--- a/demo/obsolete/old.py\n"
            "+++ /dev/null\n"
            "@@ -1 +0,0 @@\n"
            "-OLD = True\n",
        )
        p2 = self._write_patch(
            "p2.patch",
            "diff --git a/demo/orig_name.py b/demo/new_name.py\n"
            "similarity index 100%\n"
            "rename from demo/orig_name.py\n"
            "rename to demo/new_name.py\n"
            "diff --git a/demo/script.sh b/demo/script.sh\n"
            "old mode 100644\n"
            "new mode 100755\n",
        )

        dst = self.tmp / "out" / "demo-1.0.0-py3-none-any.whl"
        patch_wheel.patch_wheel(src, dst, [p1, p2])
        contents = self._assert_valid_wheel_and_record(dst)

        self.assertEqual(contents["demo/__init__.py"], b"VALUE = 2\n")
        self.assertEqual(contents["injected_top.py"], b"INJECTED = True\n")
        self.assertNotIn("demo/obsolete/old.py", contents)
        self.assertNotIn("demo/orig_name.py", contents)
        self.assertEqual(contents["demo/new_name.py"], b"RENAMED = 42\n")

        with zipfile.ZipFile(dst, "r") as zf:
            names = zf.namelist()
            # Emptied explicit directory is dropped; still-populated dir is kept.
            self.assertNotIn("demo/obsolete/", names)
            self.assertIn("demo/", names)

            # Modified/added entries have deterministic timestamp; untouched keeps original.
            self.assertEqual(zf.getinfo("demo/__init__.py").date_time, (1980, 1, 1, 0, 0, 0))
            self.assertEqual(zf.getinfo("injected_top.py").date_time, (1980, 1, 1, 0, 0, 0))
            self.assertEqual(zf.getinfo("demo/untouched.bin").date_time, (2024, 5, 6, 7, 8, 10))

            # Mode change 0644 -> 0755 is reflected in external_attr.
            script_mode = stat.S_IMODE(zf.getinfo("demo/script.sh").external_attr >> 16)
            self.assertEqual(script_mode, 0o755)

        # inspect_wheel sees the newly added top-level module automatically.
        inspected = inspect_package.inspect_wheel(dst)
        self.assertIn("injected_top.py", inspected["site_paths"])
        self.assertIn("demo", inspected["site_paths"])

    def test_raw_copy_preserves_untouched_payload_and_is_deterministic(self):
        src = _make_wheel(
            self.tmp / "demo-1.0.0-py3-none-any.whl",
            {
                "demo/__init__.py": b"X = 1\n",
                "demo/large.dat": bytes(range(256)) * 200,
            },
        )
        p = self._write_patch(
            "p.patch",
            "--- a/demo/__init__.py\n+++ b/demo/__init__.py\n@@ -1 +1 @@\n-X = 1\n+X = 2\n",
        )
        dst1 = self.tmp / "out1.whl"
        dst2 = self.tmp / "out2.whl"
        patch_wheel.patch_wheel(src, dst1, [p])
        patch_wheel.patch_wheel(src, dst2, [p])
        self.assertEqual(dst1.read_bytes(), dst2.read_bytes())

        with zipfile.ZipFile(src, "r") as zs, zipfile.ZipFile(dst1, "r") as zd:
            self.assertEqual(zs.getinfo("demo/large.dat").compress_size, zd.getinfo("demo/large.dat").compress_size)
            self.assertEqual(zs.getinfo("demo/large.dat").CRC, zd.getinfo("demo/large.dat").CRC)

    def test_data_descriptor_falls_back_to_stdlib_writer(self):
        src = _make_data_descriptor_wheel(self.tmp / "demo-1.0.0-py3-none-any.whl")
        with zipfile.ZipFile(src, "r") as zf:
            self.assertFalse(patch_wheel._can_raw_copy(src, zf.infolist(), 0))

        p = self._write_patch(
            "p.patch",
            "--- a/demo/__init__.py\n+++ b/demo/__init__.py\n@@ -1 +1 @@\n-VALUE = 1\n+VALUE = 99\n",
        )
        dst = self.tmp / "dd_out" / "demo-1.0.0-py3-none-any.whl"
        patch_wheel.patch_wheel(src, dst, [p])
        contents = self._assert_valid_wheel_and_record(dst)
        self.assertEqual(contents["demo/__init__.py"], b"VALUE = 99\n")
        self.assertEqual(contents["demo/keep.py"], b"KEEP = 1\n")

    def test_rejects_patching_record(self):
        src = _make_wheel(self.tmp / "demo-1.0.0-py3-none-any.whl", {"demo/__init__.py": b"X = 1\n"})
        bad_patch = self._write_patch(
            "bad.patch",
            "--- a/demo-1.0.0.dist-info/RECORD\n+++ b/demo-1.0.0.dist-info/RECORD\n@@ -1 +1 @@\n-x\n+y\n",
        )
        with self.assertRaises(SystemExit) as ctx:
            patch_wheel.patch_wheel(src, self.tmp / "out.whl", [bad_patch])
        self.assertIn("must not modify 'demo-1.0.0.dist-info/RECORD'", str(ctx.exception))

    def test_in_place_patching(self):
        whl = _make_wheel(self.tmp / "demo-1.0.0-py3-none-any.whl", {"demo/__init__.py": b"A = 1\n"})
        p = self._write_patch(
            "p.patch",
            "--- a/demo/__init__.py\n+++ b/demo/__init__.py\n@@ -1 +1 @@\n-A = 1\n+A = 2\n",
        )
        patch_wheel.patch_wheel(whl, whl, [p])
        contents = self._assert_valid_wheel_and_record(whl)
        self.assertEqual(contents["demo/__init__.py"], b"A = 2\n")

    def test_cli_match_patch_and_passthrough(self):
        in_dir = self.tmp / "in_dir"
        in_dir.mkdir()
        _make_wheel(
            in_dir / "demo-1.0.0-cp312-cp312-manylinux_2_17_x86_64.whl",
            {"demo/__init__.py": b"A = 1\nB = 1\n"},
        )
        p_common = self._write_patch(
            "common.patch",
            "--- a/demo/__init__.py\n+++ b/demo/__init__.py\n@@ -1,2 +1,2 @@\n-A = 1\n+A = 2\n B = 1\n",
        )
        p_linux = self._write_patch(
            "linux.patch",
            "--- a/demo/__init__.py\n+++ b/demo/__init__.py\n@@ -1,2 +1,2 @@\n A = 2\n-B = 1\n+B = 3\n",
        )
        p_macos = self._write_patch(
            "macos.patch",
            "--- a/demo/__init__.py\n+++ b/demo/__init__.py\n@@ -1 +1 @@\n-NOPE\n+NOPE\n",
        )

        # Matching globs apply in order (deduped) while non-matching glob is skipped.
        out_dir = self.tmp / "out_dir"
        patch_wheel.main(
            [
                "--wheel-dir",
                str(in_dir),
                "--output-dir",
                str(out_dir),
                "--match-patch",
                "*",
                str(p_common),
                "--match-patch",
                "*manylinux*",
                str(p_common),  # duplicate must not apply twice
                "--match-patch",
                "*manylinux*",
                str(p_linux),
                "--match-patch",
                "*macosx*",
                str(p_macos),
            ]
        )
        out_whl = out_dir / "demo-1.0.0-cp312-cp312-manylinux_2_17_x86_64.whl"
        contents = self._assert_valid_wheel_and_record(out_whl)
        self.assertEqual(contents["demo/__init__.py"], b"A = 2\nB = 3\n")

        # Zero matching globs copies wheel through byte-identically.
        pass_dir = self.tmp / "pass_dir"
        patch_wheel.main(
            [
                "--wheel-dir",
                str(in_dir),
                "--output-dir",
                str(pass_dir),
                "--match-patch",
                "*win_amd64*",
                str(p_macos),
            ]
        )
        orig_whl = in_dir / "demo-1.0.0-cp312-cp312-manylinux_2_17_x86_64.whl"
        pass_whl = pass_dir / "demo-1.0.0-cp312-cp312-manylinux_2_17_x86_64.whl"
        self.assertEqual(orig_whl.read_bytes(), pass_whl.read_bytes())

    def test_unicode_path_0x7075_and_zip64_0x0001_extra_fall_back_cleanly(self):
        # Craft a wheel with an untouched entry carrying a 0x7075 Unicode Path extra
        # (UTF-8 filename in local header without flag bit 11) and another carrying a
        # 0x0001 ZIP64 extra field; raw copy must fall back to stdlib writer cleanly.
        src = self.tmp / "demo-1.0.0-py3-none-any.whl"
        uni_name = "demo/py\u00e9.py"
        uni_utf8 = uni_name.encode("utf-8")
        extra_7075 = struct.pack("<HHBI", 0x7075, 5 + len(uni_utf8), 1, zipfile.crc32(uni_utf8) & 0xFFFFFFFF) + uni_utf8
        extra_zip64 = struct.pack("<HHQ", 0x0001, 8, 0)

        with zipfile.ZipFile(src, "w", compression=zipfile.ZIP_DEFLATED) as zf:
            zf.writestr("demo-1.0.0.dist-info/METADATA", b"Metadata-Version: 2.1\nName: demo\nVersion: 1.0.0\n")
            zf.writestr(
                "demo-1.0.0.dist-info/WHEEL",
                b"Wheel-Version: 1.0\nGenerator: test\nRoot-Is-Purelib: true\nTag: py3-none-any\n",
            )
            zf.writestr("demo/__init__.py", b"X = 1\n")

            zi_uni = zipfile.ZipInfo(uni_name)
            zi_uni.flag_bits = 0  # No bit 11; relies on 0x7075 extra.
            zi_uni.extra = extra_7075
            zf.writestr(zi_uni, b"CAFE = True\n")

            zi_z64 = zipfile.ZipInfo("demo/z64.py")
            zi_z64.extra = extra_zip64
            zf.writestr(zi_z64, b"Z64 = True\n")

            zf.writestr("demo-1.0.0.dist-info/RECORD", b"demo-1.0.0.dist-info/RECORD,,\n")

        with zipfile.ZipFile(src, "r") as zf:
            self.assertFalse(patch_wheel._can_raw_copy(src, zf.infolist(), 0))

        p = self._write_patch(
            "p.patch",
            "--- a/demo/__init__.py\n+++ b/demo/__init__.py\n@@ -1 +1 @@\n-X = 1\n+X = 2\n",
        )
        dst = self.tmp / "extra_out" / "demo-1.0.0-py3-none-any.whl"
        patch_wheel.patch_wheel(src, dst, [p])
        with zipfile.ZipFile(dst, "r") as zf:
            self.assertIsNone(zf.testzip())
            self.assertEqual(zf.read("demo/__init__.py"), b"X = 2\n")
            self.assertEqual(zf.read(uni_name), b"CAFE = True\n")
            self.assertEqual(zf.read("demo/z64.py"), b"Z64 = True\n")

    def test_duplicate_zip_members_written_once(self):
        src = self.tmp / "demo-1.0.0-py3-none-any.whl"
        with zipfile.ZipFile(src, "w", compression=zipfile.ZIP_DEFLATED) as zf:
            zf.writestr("demo/__init__.py", b"X = 1\n")
            zf.writestr("demo/__init__.py", b"X = 1\n")
            zf.writestr("demo-1.0.0.dist-info/RECORD", b"demo-1.0.0.dist-info/RECORD,,\n")

        p = self._write_patch(
            "p.patch",
            "--- a/demo/__init__.py\n+++ b/demo/__init__.py\n@@ -1 +1 @@\n-X = 1\n+X = 2\n",
        )
        dst = self.tmp / "dup_out" / "demo-1.0.0-py3-none-any.whl"
        patch_wheel.patch_wheel(src, dst, [p])
        with zipfile.ZipFile(dst, "r") as zf:
            self.assertIsNone(zf.testzip())
            self.assertEqual(zf.namelist().count("demo/__init__.py"), 1)
            self.assertEqual(zf.read("demo/__init__.py"), b"X = 2\n")

    def test_file_vs_directory_collisions_against_unextracted_entries_rejected(self):
        src = _make_wheel(
            self.tmp / "demo-1.0.0-py3-none-any.whl",
            {
                "demo/sub/keep.py": b"KEEP = 1\n",
                "demo/plain_file": b"PLAIN = 1\n",
            },
        )
        # Creating a file where an unextracted directory exists must fail.
        p_file_over_dir = self._write_patch(
            "file_over_dir.patch",
            "--- /dev/null\n+++ b/demo/sub\n@@ -0,0 +1 @@\n+BAD\n",
        )
        with self.assertRaises(SystemExit) as ctx1:
            patch_wheel.patch_wheel(src, self.tmp / "c1.whl", [p_file_over_dir])
        self.assertIn("already exists", str(ctx1.exception))

        # Creating a file beneath an unextracted regular file must fail.
        p_child_under_file = self._write_patch(
            "child_under_file.patch",
            "--- /dev/null\n+++ b/demo/plain_file/child.py\n@@ -0,0 +1 @@\n+BAD\n",
        )
        with self.assertRaises(SystemExit) as ctx2:
            patch_wheel.patch_wheel(src, self.tmp / "c2.whl", [p_child_under_file])
        self.assertIn("is a file", str(ctx2.exception))

        # Deleting the only file under a directory that still contains an explicit empty
        # subdirectory must reject creating a file at the ancestor directory path.
        src_empty = _make_wheel(
            self.tmp / "empty_sub" / "demo-1.0.0-py3-none-any.whl",
            {"demo/sub/a.py": b"A = 1\n"},
            explicit_dirs=("demo/sub/", "demo/sub/empty/"),
        )
        p_ancestor_over_empty = self._write_patch(
            "ancestor_over_empty.patch",
            "diff --git a/demo/sub/a.py b/demo/sub/a.py\n"
            "deleted file mode 100644\n"
            "--- a/demo/sub/a.py\n"
            "+++ /dev/null\n"
            "@@ -1 +0,0 @@\n"
            "-A = 1\n"
            "diff --git a/demo/sub b/demo/sub\n"
            "new file mode 100644\n"
            "--- /dev/null\n"
            "+++ b/demo/sub\n"
            "@@ -0,0 +1 @@\n"
            "+COLLIDES\n",
        )
        with self.assertRaises(SystemExit) as ctx3:
            patch_wheel.patch_wheel(src_empty, self.tmp / "c3.whl", [p_ancestor_over_empty])
        self.assertIn("already exists", str(ctx3.exception))

    def test_copy_preserves_untouched_source_and_case_only_rename_and_multi_patch_chain(self):
        src = _make_wheel(
            self.tmp / "demo-1.0.0-py3-none-any.whl",
            {
                "demo/orig.py": (b"ORIG = 1\n", 0o100755),
                "demo/Foo.py": b"CASE = 1\n",
                "demo/zero_perm.py": (b"Z = 1\n", 0o100000),
            },
        )
        p1 = self._write_patch(
            "p1.patch",
            "diff --git a/demo/orig.py b/demo/copied.py\n"
            "similarity index 100%\n"
            "copy from demo/orig.py\n"
            "copy to demo/copied.py\n"
            "diff --git a/demo/Foo.py b/demo/foo.py\n"
            "similarity index 100%\n"
            "rename from demo/Foo.py\n"
            "rename to demo/foo.py\n"
            "diff --git a/demo/temp.py b/demo/temp.py\n"
            "new file mode 100644\n"
            "--- /dev/null\n"
            "+++ b/demo/temp.py\n"
            "@@ -0,0 +1 @@\n"
            "+TEMP = 1\n"
            "diff --git a/demo/chained.py b/demo/chained.py\n"
            "new file mode 100644\n"
            "--- /dev/null\n"
            "+++ b/demo/chained.py\n"
            "@@ -0,0 +1 @@\n"
            "+CHAIN = 1\n"
            "diff --git a/demo/zero_perm.py b/demo/zero_perm.py\n"
            "old mode 100644\n"
            "new mode 100755\n",
        )
        p2 = self._write_patch(
            "p2.patch",
            "--- a/demo/temp.py\n"
            "+++ /dev/null\n"
            "@@ -1 +0,0 @@\n"
            "-TEMP = 1\n"
            "--- a/demo/chained.py\n"
            "+++ b/demo/chained.py\n"
            "@@ -1 +1 @@\n"
            "-CHAIN = 1\n"
            "+CHAIN = 2\n",
        )
        dst = self.tmp / "chain_out" / "demo-1.0.0-py3-none-any.whl"
        patch_wheel.patch_wheel(src, dst, [p1, p2])
        contents = self._assert_valid_wheel_and_record(dst)

        # Output wheel file permissions are 0o644 (not mkstemp's 0o600).
        if hasattr(dst.stat(), "st_mode"):
            self.assertEqual(stat.S_IMODE(dst.stat().st_mode) & 0o644, 0o644)

        self.assertIn("demo/orig.py", contents)
        self.assertEqual(contents["demo/copied.py"], b"ORIG = 1\n")
        self.assertNotIn("demo/Foo.py", contents)
        self.assertEqual(contents["demo/foo.py"], b"CASE = 1\n")
        self.assertNotIn("demo/temp.py", contents)
        self.assertEqual(contents["demo/chained.py"], b"CHAIN = 2\n")

        with zipfile.ZipFile(dst, "r") as zf:
            # Untouched copy source retains original timestamp (not clobbered to 1980).
            self.assertEqual(zf.getinfo("demo/orig.py").date_time, (2024, 5, 6, 7, 8, 10))
            # Copied file inherits executable bit from 0755 source.
            self.assertEqual(stat.S_IMODE(zf.getinfo("demo/copied.py").external_attr >> 16), 0o755)
            # 0o100000 zero-perm base mode promoted cleanly to 0755.
            self.assertEqual(stat.S_IMODE(zf.getinfo("demo/zero_perm.py").external_attr >> 16), 0o755)

    def test_no_record_and_crlf_csv_quoted_record(self):
        # Wheel without .dist-info/RECORD patches cleanly without crashing.
        no_rec = _make_wheel(
            self.tmp / "norec" / "demo-1.0.0-py3-none-any.whl",
            {"demo/__init__.py": b"A = 1\n"},
            include_record=False,
        )
        p = self._write_patch(
            "p.patch",
            "--- a/demo/__init__.py\n+++ b/demo/__init__.py\n@@ -1 +1 @@\n-A = 1\n+A = 2\n",
        )
        dst_no_rec = self.tmp / "norec_out" / "demo-1.0.0-py3-none-any.whl"
        patch_wheel.patch_wheel(no_rec, dst_no_rec, [p])
        with zipfile.ZipFile(dst_no_rec, "r") as zf:
            self.assertIsNone(zf.testzip())
            self.assertEqual(zf.read("demo/__init__.py"), b"A = 2\n")

        # Wheel with CRLF RECORD and CSV-quoted filename containing a comma.
        comma_whl = self.tmp / "comma" / "demo-1.0.0-py3-none-any.whl"
        comma_whl.parent.mkdir(parents=True, exist_ok=True)
        comma_file = "demo/a,b.txt"
        comma_data = b"hello,world\n"
        comma_sha, comma_sz = _record_entry(comma_data)
        init_data = b"A = 1\n"
        init_sha, init_sz = _record_entry(init_data)
        crlf_record = (
            f'"{comma_file}",{comma_sha},{comma_sz}\r\n'
            f"demo/__init__.py,{init_sha},{init_sz}\r\n"
            f"demo-1.0.0.dist-info/RECORD,,\r\n"
        ).encode("utf-8")
        with zipfile.ZipFile(comma_whl, "w", compression=zipfile.ZIP_DEFLATED) as zf:
            zf.writestr("demo-1.0.0.dist-info/METADATA", b"Metadata-Version: 2.1\nName: demo\nVersion: 1.0.0\n")
            zf.writestr(
                "demo-1.0.0.dist-info/WHEEL",
                b"Wheel-Version: 1.0\nGenerator: test\nRoot-Is-Purelib: true\nTag: py3-none-any\n",
            )
            zf.writestr(comma_file, comma_data)
            zf.writestr("demo/__init__.py", init_data)
            zf.writestr("demo-1.0.0.dist-info/RECORD", crlf_record)

        dst_comma = self.tmp / "comma_out" / "demo-1.0.0-py3-none-any.whl"
        patch_wheel.patch_wheel(comma_whl, dst_comma, [p])
        with zipfile.ZipFile(dst_comma, "r") as zf:
            rows = list(csv.reader(io.StringIO(zf.read("demo-1.0.0.dist-info/RECORD").decode("utf-8"))))
            rec_map = {r[0]: (r[1], r[2]) for r in rows}
            self.assertEqual(rec_map[comma_file], (comma_sha, comma_sz))
            self.assertEqual(rec_map["demo/__init__.py"], _record_entry(b"A = 2\n"))


if __name__ == "__main__":
    unittest.main()
