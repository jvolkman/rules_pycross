"""Unit tests for venv_manifest, venv_plan_maker, and venv_launcher.py."""

from __future__ import annotations

import os
import struct
import tarfile
import tempfile
import unittest
from pathlib import Path

from pycross.private.tools import venv_launcher
from pycross.private.tools.venv_manifest import MANIFEST_HEADER
from pycross.private.tools.venv_manifest import write_venv_manifest
from pycross.private.tools.venv_plan_maker import PLAN_HEADER
from pycross.private.tools.venv_plan_maker import build_plan
from pycross.private.tools.venv_plan_maker import read_plan_file
from pycross.private.tools.venv_plan_maker import write_plan_file
from pycross.private.tools.venv_plan_maker import write_symlinks_tar


def _make_minimal_elf64(runpath: str) -> bytes:
    """Builds a minimal valid little-endian 64-bit ET_DYN ELF with DT_RUNPATH."""
    dynstr = b"\x00" + runpath.encode("utf-8") + b"\x00"
    dynamic = struct.pack("<qQqQ", 29, 1, 0, 0)

    ehdr_size = 64
    shdr_size = 64
    dynstr_off = ehdr_size
    dynamic_off = dynstr_off + len(dynstr)
    shoff = dynamic_off + len(dynamic)

    e_ident = b"\x7fELF\x02\x01\x01" + b"\x00" * 9
    ehdr = e_ident + struct.pack(
        "<HHIQQQIHHHHHH",
        3,
        62,
        1,
        0,
        0,
        shoff,
        0,
        ehdr_size,
        0,
        0,
        shdr_size,
        3,
        0,
    )

    sh_null = struct.pack("<IIQQQQIIQQ", 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
    sh_dynstr = struct.pack("<IIQQQQIIQQ", 0, 3, 0, 0, dynstr_off, len(dynstr), 0, 0, 1, 0)
    sh_dynamic = struct.pack("<IIQQQQIIQQ", 0, 6, 0, 0, dynamic_off, len(dynamic), 1, 0, 8, 16)
    return ehdr + dynstr + dynamic + sh_null + sh_dynstr + sh_dynamic


class VenvManifestAndPlanTest(unittest.TestCase):
    def test_write_venv_manifest_flags_and_schemes(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td) / "wheel"
            sp = root / "site-packages"
            (sp / "ns_pkg").mkdir(parents=True)
            (sp / "ns_pkg" / "__init__.py").write_text("# comment only\n  \n", encoding="utf-8")
            (sp / "ns_pkg" / "__pycache__").mkdir()
            (sp / "ns_pkg" / "__pycache__" / "__init__.cpython-314.pyc").write_bytes(b"pyc")

            # Native package with escaping $ORIGIN/../nvidia/lib RPATH.
            (sp / "native_esc").mkdir(parents=True)
            (sp / "native_esc" / "__init__.py").write_text("X = 1\n", encoding="utf-8")
            (sp / "native_esc" / "_ext.so").write_bytes(_make_minimal_elf64("$ORIGIN/../nvidia/lib"))

            # Native package with $ORIGIN/.. resolving to site-packages root (".").
            (sp / "native_parent").mkdir(parents=True)
            (sp / "native_parent" / "_ext.so").write_bytes(_make_minimal_elf64("$ORIGIN/.."))

            # Top-level .so with $ORIGIN/. stays inside site-packages root (not escaping).
            (sp / "_top.so").write_bytes(_make_minimal_elf64("$ORIGIN/."))

            # Native package with internal $ORIGIN/libs RPATH (not escaping).
            (sp / "native_int" / "libs").mkdir(parents=True)
            (sp / "native_int" / "_ext.so").write_bytes(_make_minimal_elf64("$ORIGIN/libs"))

            # bin, include, data schemes.
            (root / "bin").mkdir()
            (root / "bin" / "mytool").write_text("#!/bin/sh\n", encoding="utf-8")
            (root / "include" / "hdr").mkdir(parents=True)
            (root / "include" / "hdr" / "a.h").write_text("", encoding="utf-8")
            (root / "data" / "share" / "demo").mkdir(parents=True)
            (root / "data" / "share" / "demo" / "info.txt").write_text("hi", encoding="utf-8")

            manifest = Path(td) / "wheel.venv_manifest.txt"
            write_venv_manifest(root, manifest)

            lines = manifest.read_text(encoding="utf-8").splitlines()
            self.assertEqual(lines[0], MANIFEST_HEADER)
            by_key = {}
            for line in lines[1:]:
                parts = line.split("\t")
                by_key[(parts[0], parts[2])] = (parts[1], parts[3:])

            self.assertEqual(by_key[("L", "ns_pkg")][0], "c")
            self.assertEqual(by_key[("L", "ns_pkg/__pycache__")][0], "c")
            self.assertEqual(by_key[("L", "native_esc")][0], "se")
            self.assertEqual(by_key[("L", "native_parent")][0], "se")
            self.assertEqual(by_key[("L", "native_int")][0], "s")
            self.assertIn("mytool", by_key[("B", "")][1])
            self.assertIn("a.h", by_key[("I", "hdr")][1])
            self.assertIn("info.txt", by_key[("D", "share/demo")][1])

    def test_build_plan_namespace_merge_dedup_and_coarse_vs_all_so(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)

            # Wheel A (v1.0): shared namespace `ns/` with comment-only __init__.py + its .pyc.
            wa = tmp / "wa"
            (wa / "site-packages" / "ns" / "sub_a").mkdir(parents=True)
            (wa / "site-packages" / "ns" / "__init__.py").write_text("# stub\n", encoding="utf-8")
            (wa / "site-packages" / "ns" / "__pycache__").mkdir()
            (wa / "site-packages" / "ns" / "__pycache__" / "__init__.cpython-314.pyc").write_bytes(b"comment-pyc")
            (wa / "site-packages" / "ns" / "sub_a" / "mod.py").write_text("A=1\n", encoding="utf-8")
            (wa / "site-packages" / "a_pkg").mkdir(parents=True)
            (wa / "site-packages" / "a_pkg" / "_c.so").write_bytes(b"not-elf-so")
            (wa / "site-packages" / "bazel.pth").write_text("bad\n", encoding="utf-8")
            ma = tmp / "wa.manifest"
            write_venv_manifest(wa, ma)

            # Wheel A duplicate with PEP 503 spelling variant `Pkg-A` (should be deduplicated).
            wa2 = tmp / "wa2"
            (wa2 / "site-packages" / "should_be_skipped").mkdir(parents=True)
            (wa2 / "site-packages" / "should_be_skipped" / "x.py").write_text("", encoding="utf-8")
            ma2 = tmp / "wa2.manifest"
            write_venv_manifest(wa2, ma2)

            # Wheel B: shared namespace `ns/` with real __init__.py (no .pyc) + escaping RPATH dir.
            wb = tmp / "wb"
            (wb / "site-packages" / "ns" / "sub_b").mkdir(parents=True)
            (wb / "site-packages" / "ns" / "__init__.py").write_text("REAL = True\n", encoding="utf-8")
            (wb / "site-packages" / "ns" / "sub_b" / "mod.py").write_text("B=2\n", encoding="utf-8")
            (wb / "site-packages" / "esc_pkg").mkdir(parents=True)
            (wb / "site-packages" / "esc_pkg" / "_e.so").write_bytes(_make_minimal_elf64("$ORIGIN/../other"))
            mb = tmp / "wb.manifest"
            write_venv_manifest(wb, mb)

            entries = [
                ("repo/wa", "pkg_a", "1.0.0", str(ma)),
                ("repo/wa2", "Pkg-A", "2.0.0", str(ma2)),
                ("repo/wb", "pkg_b", "1.0.0", str(mb)),
            ]

            sp_rel = "lib/python3.14/site-packages"
            roots, dirs, links, plan_hash = build_plan(entries, sp_rel, split_mode="coarse")
            self.assertEqual(roots, ["repo/wa", "repo/wb"])
            link_map = {dest: (idx, target) for dest, idx, target in links}

            # PEP 503 deduplicated Pkg-A v2.0.0 is omitted.
            self.assertNotIn(f"{sp_rel}/should_be_skipped", link_map)
            # Reserved file bazel.pth is never emitted.
            self.assertNotIn(f"{sp_rel}/bazel.pth", link_map)
            # Shared namespace `ns` is split; real __init__.py (wb, idx=1) beats comment-only (wa, idx=0),
            # and comment-only __pycache__/__init__.cpython-314.pyc is suppressed!
            self.assertIn(f"{sp_rel}/ns", dirs)
            self.assertEqual(link_map[f"{sp_rel}/ns/__init__.py"], (1, "site-packages/ns/__init__.py"))
            self.assertNotIn(f"{sp_rel}/ns/__pycache__/__init__.cpython-314.pyc", link_map)
            self.assertEqual(link_map[f"{sp_rel}/ns/sub_a"], (0, "site-packages/ns/sub_a"))
            self.assertEqual(link_map[f"{sp_rel}/ns/sub_b"], (1, "site-packages/ns/sub_b"))
            # In coarse mode (no multi-native namespace), single-owner `a_pkg` stays coarse,
            # while `esc_pkg` (flag `e`) is split to file links.
            self.assertEqual(link_map[f"{sp_rel}/a_pkg"], (0, "site-packages/a_pkg"))
            self.assertIn(f"{sp_rel}/esc_pkg", dirs)
            self.assertEqual(link_map[f"{sp_rel}/esc_pkg/_e.so"], (1, "site-packages/esc_pkg/_e.so"))

            # In all_so mode, `a_pkg` is also split down to files.
            _, dirs_all, links_all, _ = build_plan(entries, sp_rel, split_mode="all_so")
            link_map_all = {dest: (idx, target) for dest, idx, target in links_all}
            self.assertIn(f"{sp_rel}/a_pkg", dirs_all)
            self.assertEqual(link_map_all[f"{sp_rel}/a_pkg/_c.so"], (0, "site-packages/a_pkg/_c.so"))

            # Round-trip plan file (including CRLF resilience) and tar generation.
            plan_path = tmp / "plan.txt"
            write_plan_file(plan_path, sp_rel, "coarse", roots, dirs, links, plan_hash)
            self.assertTrue(plan_path.read_text(encoding="utf-8").startswith(PLAN_HEADER + "\n"))
            plan_crlf = tmp / "plan_crlf.txt"
            plan_crlf.write_bytes(plan_path.read_bytes().replace(b"\n", b"\r\n"))
            self.assertEqual(read_plan_file(plan_crlf), (roots, dirs, links, plan_hash))

            tar_path = tmp / "venv.tar"
            write_symlinks_tar(tar_path, "_main/pkg/_app.venv", roots, dirs, links, plan_hash)
            with tarfile.open(tar_path, "r") as tf:
                members = {m.name: m for m in tf.getmembers()}
                self.assertIn(f"_main/pkg/_app.venv/.venv_plan_{plan_hash}", members)
                sub_a_member = members[f"_main/pkg/_app.venv/{sp_rel}/ns/sub_a"]
                self.assertTrue(sub_a_member.issym())
                self.assertTrue(sub_a_member.linkname.endswith("repo/wa/site-packages/ns/sub_a"))

    def test_has_multi_native_namespace_splits_depth1_only(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)

            # Two distinct native wheels sharing top-level `nvidia/` namespace.
            n1 = tmp / "n1"
            (n1 / "site-packages" / "nvidia" / "cublas" / "lib").mkdir(parents=True)
            (n1 / "site-packages" / "nvidia" / "cublas" / "lib" / "libcublas.so.12").write_bytes(b"so")
            m1 = tmp / "n1.manifest"
            write_venv_manifest(n1, m1)

            n2 = tmp / "n2"
            (n2 / "site-packages" / "nvidia" / "cudnn" / "lib").mkdir(parents=True)
            (n2 / "site-packages" / "nvidia" / "cudnn" / "lib" / "libcudnn.so.9").write_bytes(b"so")
            m2 = tmp / "n2.manifest"
            write_venv_manifest(n2, m2)

            # Consumer native wheel with depth-1 dir and deeper native subdir.
            cons = tmp / "cons"
            (cons / "site-packages" / "consumer" / "capi").mkdir(parents=True)
            (cons / "site-packages" / "consumer" / "__init__.py").write_text("", encoding="utf-8")
            (cons / "site-packages" / "consumer" / "capi" / "_ext.so").write_bytes(b"so")
            mc = tmp / "cons.manifest"
            write_venv_manifest(cons, mc)

            sp_rel = "lib/python3.14/site-packages"
            _, dirs, links, _ = build_plan(
                [
                    ("repo/n1", "nvidia-cublas", "1.0", str(m1)),
                    ("repo/n2", "nvidia-cudnn", "1.0", str(m2)),
                    ("repo/cons", "consumer", "1.0", str(mc)),
                ],
                sp_rel,
                split_mode="coarse",
            )
            link_map = {dest: (idx, target) for dest, idx, target in links}
            # Depth-1 `consumer/` is split so dirname(__file__)/.. sees sibling `nvidia/`,
            # while deeper `consumer/capi` stays a single coarse directory symlink.
            self.assertIn(f"{sp_rel}/consumer", dirs)
            self.assertEqual(link_map[f"{sp_rel}/consumer/capi"], (2, "site-packages/consumer/capi"))
            self.assertNotIn(f"{sp_rel}/consumer/capi", dirs)

    def test_venv_launcher_py_manifest_and_stage2_rewrite(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            # Simulate a runfiles manifest (as on Windows --noenable_runfiles).
            wheel_tree = tmp / "wheel_a"
            (wheel_tree / "site-packages" / "demo").mkdir(parents=True)
            (wheel_tree / "site-packages" / "demo" / "mod.py").write_text("X=1\n", encoding="utf-8")

            stage2 = tmp / "orig_stage2.py"
            stage2.write_text(
                'VENV_ROOT = "_main/pkg/_app.venv"\nVENV_SITE_PACKAGES = "lib/python3.14/site-packages"\nprint("ok")\n',
                encoding="utf-8",
            )

            site_init = tmp / "_bazel_site_init.py"
            site_init.write_text("# init\n", encoding="utf-8")
            pth = tmp / "bazel.pth"
            pth.write_text("import _bazel_site_init\n", encoding="utf-8")

            fake_py_dir = tmp / "py_home"
            fake_py_dir.mkdir()
            fake_py = fake_py_dir / "python.exe"
            fake_py.write_bytes(b"py")

            manifest_file = tmp / "app.runfiles_manifest"
            manifest_file.write_text(
                "\n".join(
                    [
                        f"_main/pkg/_app_stage2_bootstrap.py {stage2}",
                        f"_main/pkg/_app.venv/lib/python3.14/site-packages/bazel.pth {pth}",
                        f"_main/pkg/_app.venv/lib/python3.14/site-packages/_bazel_site_init.py {site_init}",
                        # TreeArtifact wheel roots appear as a single directory entry in Bazel's manifest.
                        f"repo/wheel_a {wheel_tree}",
                    ]
                )
                + "\n",
                encoding="utf-8",
            )
            resolver = venv_launcher._RunfilesResolver(manifest=venv_launcher._load_manifest(manifest_file))
            self.assertEqual(resolver.resolve("_main/pkg/_app_stage2_bootstrap.py"), str(stage2))
            self.assertEqual(
                resolver.resolve("repo/wheel_a/site-packages/demo"),
                str(wheel_tree / "site-packages" / "demo"),
            )
            self.assertEqual(
                resolver.resolve("repo/wheel_a/site-packages/demo/mod.py"),
                str(wheel_tree / "site-packages" / "demo" / "mod.py"),
            )

            dest = tmp / "mat_venv"
            dest.mkdir()
            mat_py = venv_launcher._populate_venv(
                dest_dir=dest,
                resolver=resolver,
                venv_root_rel="_main/pkg/_app.venv",
                py_rel="Scripts/python.exe",
                actual_py=fake_py,
                plan_hash="abc123",
                sp_rel="Lib/site-packages",
                roots=["repo/wheel_a"],
                dirs=["Lib/site-packages"],
                links=[("Lib/site-packages/demo", 0, "site-packages/demo")],
            )
            self.assertTrue(Path(mat_py).exists())
            cfg_text = (dest / "pyvenv.cfg").read_text(encoding="utf-8")
            self.assertIn(f"home = {fake_py_dir}", cfg_text)
            self.assertIn("include-system-site-packages = false", cfg_text)
            self.assertTrue((dest / "Lib/site-packages/bazel.pth").is_file())
            self.assertTrue((dest / "Lib/site-packages/_bazel_site_init.py").is_file())
            self.assertTrue((dest / ".venv_plan_abc123").is_file())

            rewritten = venv_launcher._rewrite_stage2_bootstrap(stage2, dest, "Lib/site-packages")
            rewritten_text = Path(rewritten).read_text(encoding="utf-8")
            self.assertIn(f'VENV_ROOT = "{str(dest).replace(chr(92), chr(92) * 2)}"', rewritten_text)
            self.assertIn('VENV_SITE_PACKAGES = "Lib/site-packages"', rewritten_text)

    def test_venv_launcher_unix_stub_and_symlink_expansion(self) -> None:
        if os.name == "nt":
            self.skipTest("Unix symlink semantics")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            # 1. _read_actual_stub must follow runfiles symlinks to `actual:<path>`.
            stub_real = tmp / "stub_target"
            stub_real.write_text("actual:rules_python/bin/python3\n", encoding="utf-8")
            stub_link = tmp / "python3"
            os.symlink(stub_real, stub_link)
            self.assertEqual(venv_launcher._read_actual_stub(str(stub_link)), "rules_python/bin/python3")

            # 2. _ensure_real_ancestors_under must expand a symlinked wheel directory
            #    rather than writing through into the wheel TreeArtifact.
            wheel_pkg = tmp / "wheel_tree" / "site-packages" / "shared"
            wheel_pkg.mkdir(parents=True)
            (wheel_pkg / "from_wheel.py").write_text("W = 1\n", encoding="utf-8")

            dest = tmp / "dest"
            (dest / "lib/python3.14/site-packages").mkdir(parents=True)
            os.symlink(wheel_pkg, dest / "lib/python3.14/site-packages/shared")

            venv_launcher._ensure_real_ancestors_under(str(dest), "lib/python3.14/site-packages/shared/extra.py")
            expanded = dest / "lib/python3.14/site-packages/shared"
            self.assertFalse(expanded.is_symlink())
            self.assertTrue((expanded / "from_wheel.py").is_symlink())
            self.assertFalse((wheel_pkg / "extra.py").exists())

            # 3. _compute_mat_key changes when saved entries or stage2 bytes change.
            s1 = [venv_launcher._SavedEntry("pyvenv.cfg", is_symlink=False, force_overwrite=True, file_data=b"a")]
            s2 = [venv_launcher._SavedEntry("pyvenv.cfg", is_symlink=False, force_overwrite=True, file_data=b"b")]
            k1 = venv_launcher._compute_mat_key("abc", "/rf", s1, b"stage2-v1")
            k2 = venv_launcher._compute_mat_key("abc", "/rf", s2, b"stage2-v1")
            k3 = venv_launcher._compute_mat_key("abc", "/rf", s1, b"stage2-v2")
            self.assertNotEqual(k1, k2)
            self.assertNotEqual(k1, k3)


if __name__ == "__main__":
    unittest.main()
