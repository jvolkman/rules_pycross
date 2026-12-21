"""Tests for the modules_mapping tool."""

import json
import tempfile
import unittest
from pathlib import Path

from pycross.private.tools.modules_mapping import build_modules_mapping
from pycross.private.tools.modules_mapping import get_module_name
from pycross.private.tools.modules_mapping import main
from pycross.private.tools.modules_mapping import parse_flags


class GetModuleNameTest(unittest.TestCase):
    """The cases of test_modules_mapping.bzl: the tool mirrors the Starlark implementation."""

    def test_valid(self):
        for site_path, expected in {
            "requests": "requests",
            "google/cloud/storage": "google.cloud.storage",
            "six.py": "six",
            "rerun_sdk.pth": "rerun_sdk",
            "_cffi_backend.cpython-313-x86_64-linux-gnu.so": "_cffi_backend",
            "PyQt5/QtCore.abi3.so": "PyQt5.QtCore",
            "PyQt5/sip.cpython-313-x86_64-linux-gnu.so": "PyQt5.sip",
            "pkg/mod.abi3-x86_64.so": "pkg.mod",
            "pkg/ext.pyd": "pkg.ext",
            "_regex.cp313-win_amd64.pyd": "_regex",
            "pkg/_ext.cp314t-win_arm64.pyd": "pkg._ext",
            "pkg/_ext.abi3t.so": "pkg._ext",
            "pkg/_ext.pypy310-pp73-x86_64-linux-gnu.so": "pkg._ext",
            "zope/interface/__init__.py": "zope.interface",
            "nvidia/cusparse/__init__.py": "nvidia.cusparse",
        }.items():
            self.assertEqual(get_module_name(site_path), expected, site_path)

    def test_rejects_non_modules(self):
        for site_path in [
            "",
            "__init__.py",
            "PyQt5/QtCore.pyi",
            "PyQt5/py.typed",
            "PyQt5/bindings/QtCore/qfile.sip",
            "PyQt5/bindings/QtCore/QtCore.toml",
            "PyQt5/Qt5/qsci/api/python/PyQt5.api",
            "PyQt5/Qt5/lib/libQt5Core.so.5",
            "PyQt5/Qt5/qml/QtQuick.2/libqtquick2plugin.so",
            "PyQt5/Qt5/translations/qt_de.qm",
            "google/api/annotations.proto",
            "google/api/annotations_pb2.pyi",
            "google/cloud/bigquery_storage_v1alpha/gapic_metadata.json",
            "opentelemetry/propagators/py.typed",
            "typings/IPython/__init__.pyi",
            "mmh3/murmurhash3.c",
            "mmh3/murmurhash3.h",
            "examples/gallery/README.md",
            "nvidia/cusparse/lib/libcusparse.so.12",
            "numpy.libs/libscipy_openblas64_-1234abcd.so",
            "foo.bar/baz.py",
            "google_cloud_aiplatform-1.156.0-py3.12-nspkg.pth",
        ]:
            self.assertIsNone(get_module_name(site_path), site_path)


class BuildModulesMappingTest(unittest.TestCase):
    def test_adds_installed_packages(self):
        mapping = build_modules_mapping(
            {"requests": "requests"},
            {
                "grpcio": ["grpc"],
                "protobuf": [
                    "google/_upb/_message.cpython-313-x86_64-linux-gnu.so",
                    "google/protobuf",
                ],
            },
        )
        self.assertEqual(
            mapping,
            {
                "requests": "requests",
                "grpc": "grpcio",
                "google._upb._message": "protobuf",
                "google.protobuf": "protobuf",
            },
        )

    def test_collapses_split_packages(self):
        mapping = build_modules_mapping(
            {"zope.interface": "zope_interface", "zope.interface.common": "zope_interface"},
            {
                "nvidia_cusparse_cu12": [
                    "nvidia/cusparse/__init__.py",
                    "nvidia/cusparse/include",
                    "nvidia/cusparse/lib/__init__.py",
                    "nvidia/cusparse/lib/libcusparse.so.12",
                ],
            },
        )
        self.assertEqual(mapping, {"zope.interface": "zope_interface", "nvidia.cusparse": "nvidia_cusparse_cu12"})

    def test_first_package_by_name_owns_a_shared_module(self):
        installed = {"myns": ["myns/__init__.py", "myns/core.py"]}
        self.assertEqual(
            build_modules_mapping({"myns": "myns_runtime", "myns.runtime_helper": "myns_runtime"}, installed),
            {"myns": "myns", "myns.runtime_helper": "myns_runtime"},
        )
        self.assertEqual(
            build_modules_mapping({"myns": "a_first", "myns.core": "a_first"}, installed),
            {"myns": "a_first"},
        )


class MainTest(unittest.TestCase):
    def test_reads_param_file_and_writes_mapping(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            (tmp_path / "exact.json").write_text('{"requests":"requests"}', encoding="utf-8")
            (tmp_path / "built.json").write_text('["real_pkg", "noxfile.py"]\n', encoding="utf-8")
            (tmp_path / "params").write_text(
                "\n".join(
                    [
                        "--exact-modules",
                        str(tmp_path / "exact.json"),
                        "--installed-site-paths",
                        "built_pkg",
                        str(tmp_path / "built.json"),
                        "--output",
                        str(tmp_path / "out.json"),
                    ]
                )
                + "\n",
                encoding="utf-8",
            )

            main(parse_flags(["--params-file=" + str(tmp_path / "params")]))

            self.assertEqual(
                json.loads((tmp_path / "out.json").read_text(encoding="utf-8")),
                {"noxfile": "built_pkg", "real_pkg": "built_pkg", "requests": "requests"},
            )


if __name__ == "__main__":
    unittest.main()
