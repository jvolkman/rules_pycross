import importlib.util
import io
import sys
import tarfile
import types
import unittest
import zipfile
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest import mock

import pycross.private.tools.inspect_package as inspect_package_mod
from pycross.private.tools.inspect_package import PEP517_DEFAULT_BACKEND
from pycross.private.tools.inspect_package import PEP517_DEFAULT_REQUIRES
from pycross.private.tools.inspect_package import _resolve_top_level_paths
from pycross.private.tools.inspect_package import inspect_sdist
from pycross.private.tools.inspect_package import inspect_wheel


class InspectPackageTest(unittest.TestCase):
    def setUp(self):
        self.temp_dir = TemporaryDirectory()
        self.temp_path = Path(self.temp_dir.name)

    def tearDown(self):
        self.temp_dir.cleanup()

    def create_tarball(self, filename, content_dict):
        path = self.temp_path / filename
        with tarfile.open(path, "w:gz") as tar:
            for name, content in content_dict.items():
                file_path = self.temp_path / "tmp_file"
                with open(file_path, "w") as f:
                    f.write(content)
                tar.add(file_path, arcname=name)
        return path

    def create_zip(self, filename, content_dict):
        path = self.temp_path / filename
        with zipfile.ZipFile(path, "w") as zipf:
            for name, content in content_dict.items():
                zipf.writestr(name, content)
        return path

    def test_inspect_sdist_no_pyproject(self):
        sdist_path = self.create_tarball("pkg-1.0.tar.gz", {"pkg-1.0/setup.py": ""})
        result = inspect_sdist(sdist_path)
        self.assertEqual(result["build_backend"], PEP517_DEFAULT_BACKEND)
        self.assertEqual(result["build_requires"], PEP517_DEFAULT_REQUIRES)

    def test_inspect_sdist_with_pyproject(self):
        toml_content = """
        [build-system]
        requires = ["flit_core >=3.2,<4"]
        build-backend = "flit_core.buildapi"
        """
        sdist_path = self.create_tarball("pkg-1.0.tar.gz", {"pkg-1.0/pyproject.toml": toml_content})
        result = inspect_sdist(sdist_path)
        self.assertEqual(result["build_backend"], "flit_core.buildapi")
        self.assertEqual(result["build_requires"], ["flit_core >=3.2,<4"])

    def test_inspect_sdist_no_pyproject_and_no_setup(self):
        sdist_path = self.create_tarball("pkg-1.0.tar.gz", {"pkg-1.0/": ""})
        result = inspect_sdist(sdist_path)
        self.assertEqual(result["build_backend"], PEP517_DEFAULT_BACKEND)
        self.assertEqual(result["build_requires"], PEP517_DEFAULT_REQUIRES)

    def test_inspect_sdist_no_build_backend(self):
        toml_content = """
        [build-system]
        requires = ["setuptools>=40"]
        """
        sdist_path = self.create_tarball("pkg-1.0.tar.gz", {"pkg-1.0/pyproject.toml": toml_content})
        result = inspect_sdist(sdist_path)
        self.assertEqual(result["build_backend"], PEP517_DEFAULT_BACKEND)
        self.assertEqual(result["build_requires"], ["setuptools>=40"])

    def test_inspect_sdist_requires_extras(self):
        toml_content = """
        [build-system]
        requires = ["setuptools[ssl]>=40"]
        """
        sdist_path = self.create_tarball("pkg-1.0.tar.gz", {"pkg-1.0/pyproject.toml": toml_content})
        result = inspect_sdist(sdist_path)
        self.assertEqual(result["build_requires"], ["setuptools[ssl]>=40"])

    def test_inspect_sdist_malformed_pyproject(self):
        sdist_path = self._create_tarball_with_dirs(
            "pkg-1.0.tar.gz",
            {
                "pkg-1.0/pyproject.toml": "[build-system\ninvalid toml ===",
                "pkg-1.0/mypkg/__init__.py": "",
            },
        )
        result = inspect_sdist(sdist_path)
        self.assertEqual(result["build_backend"], PEP517_DEFAULT_BACKEND)
        self.assertEqual(result["build_requires"], PEP517_DEFAULT_REQUIRES)
        self.assertEqual(result["site_paths"], ["mypkg"])
        self.assertEqual(len(result.get("warnings", [])), 1)
        self.assertIn("Failed to parse pyproject.toml", result["warnings"][0])

    def test_inspect_wheel_with_entry_points(self):
        entry_points = """
        [console_scripts]
        foo = pkg.foo:main
        bar = pkg.bar:main
        """
        wheel_path = self.create_zip("pkg-1.0-py3-none-any.whl", {"pkg-1.0.dist-info/entry_points.txt": entry_points})
        result = inspect_wheel(wheel_path)
        self.assertEqual(result["bin_paths"], ["bar", "foo"])

    def test_inspect_wheel_no_entry_points(self):
        wheel_path = self.create_zip("pkg-1.0-py3-none-any.whl", {"pkg-1.0.dist-info/WHEEL": ""})
        result = inspect_wheel(wheel_path)
        self.assertEqual(result["bin_paths"], [])

    def test_wheel_data_directory_entries_ignored(self):
        wheel_path = self.create_zip(
            "pkg-1.0-py3-none-any.whl",
            {
                "pkg-1.0.data/": "",
                "pkg-1.0.data/headers/": "",
                "pkg-1.0.data/headers/greenlet.h": "/* header */",
                "pkg-1.0.data/scripts/": "",
                "pkg-1.0.data/scripts/cli": "#!/bin/sh\n",
                "pkg-1.0.data/data/": "",
                "pkg-1.0.data/data/share/": "",
                "pkg-1.0.data/data/share/doc.txt": "doc",
                "pkg-1.0.data/purelib/": "",
                "pkg-1.0.data/purelib/mod.py": "# mod\n",
                "pkg-1.0.dist-info/": "",
                "pkg-1.0.dist-info/WHEEL": "",
            },
        )
        result = inspect_wheel(wheel_path)
        self.assertEqual(result["include_paths"], ["greenlet.h"])
        self.assertEqual(result["bin_paths"], ["cli"])
        self.assertEqual(result["data_paths"], ["share"])
        self.assertEqual(result["site_paths"], ["mod.py"])

    def test_vendored_patch_engine(self):
        from pycross_patch import apply_patch

        target_file = self.temp_path / "hello.txt"
        target_file.write_text("hello = 'old'\n")
        patch_file = self.temp_path / "fix.patch"
        patch_file.write_text("--- a/hello.txt\n+++ b/hello.txt\n@@ -1 +1 @@\n-hello = 'old'\n+hello = 'new'\n")
        self.assertEqual(apply_patch(self.temp_path, patch_file), {"hello.txt"})
        self.assertEqual(target_file.read_text(), "hello = 'new'\n")

    def _create_tarball_with_dirs(self, filename, files):
        """Create a tarball with proper directory entries.

        Args:
            filename: Name of the tar.gz file.
            files: Dict of {arcname: content_or_None}. If content is None,
                   a directory entry is created.
        """
        path = self.temp_path / filename
        with tarfile.open(path, "w:gz") as tar:
            # Collect directories implicitly from file paths
            dirs_added = set()
            for name, content in files.items():
                if content is None:
                    # Explicit directory entry
                    info = tarfile.TarInfo(name=name.rstrip("/") + "/")
                    info.type = tarfile.DIRTYPE
                    tar.addfile(info)
                    dirs_added.add(name.rstrip("/") + "/")
                else:
                    # Add implicit parent directories
                    parts = name.split("/")
                    for i in range(1, len(parts)):
                        dir_name = "/".join(parts[:i]) + "/"
                        if dir_name not in dirs_added:
                            info = tarfile.TarInfo(name=dir_name)
                            info.type = tarfile.DIRTYPE
                            tar.addfile(info)
                            dirs_added.add(dir_name)
                    # Add the file
                    data = content.encode("utf-8")
                    info = tarfile.TarInfo(name=name)
                    info.size = len(data)
                    tar.addfile(info, io.BytesIO(data))
        return path

    def test_wheel_top_level_paths(self):
        wheel_path = self.create_zip(
            "numpy-1.0-py3-none-any.whl",
            {
                "numpy/__init__.py": "",
                "numpy/core.py": "# core module",
                "numpy-1.0.dist-info/METADATA": "Name: numpy",
            },
        )
        result = inspect_wheel(wheel_path)
        self.assertEqual(result["site_paths"], ["numpy"])

    def test_wheel_top_level_paths_single_file(self):
        wheel_path = self.create_zip(
            "six-1.0-py3-none-any.whl",
            {
                "six.py": "# six module",
                "six-1.0.dist-info/METADATA": "Name: six",
            },
        )
        result = inspect_wheel(wheel_path)
        self.assertEqual(result["site_paths"], ["six.py"])

    def test_wheel_top_level_paths_pth(self):
        wheel_path = self.create_zip(
            "rerun_sdk-1.0-py3-none-any.whl",
            {
                "rerun_sdk.pth": "import rerun_sdk",
                "rerun_sdk/__init__.py": "",
                "rerun_sdk-1.0.dist-info/METADATA": "Name: rerun-sdk",
            },
        )
        result = inspect_wheel(wheel_path)
        self.assertEqual(result["site_paths"], ["rerun_sdk", "rerun_sdk.pth"])

    def test_sdist_standard_layout(self):
        sdist_path = self._create_tarball_with_dirs(
            "mypackage-1.0.tar.gz",
            {
                "mypackage-1.0/mypackage/__init__.py": "",
            },
        )
        result = inspect_sdist(sdist_path)
        self.assertEqual(result["site_paths"], ["mypackage"])

    def test_sdist_src_layout(self):
        sdist_path = self._create_tarball_with_dirs(
            "mypackage-1.0.tar.gz",
            {
                "mypackage-1.0/src/mypackage/__init__.py": "",
            },
        )
        result = inspect_sdist(sdist_path)
        self.assertEqual(result["site_paths"], ["mypackage"])

    def test_sdist_excluded_dirs(self):
        sdist_path = self._create_tarball_with_dirs(
            "pkg-1.0.tar.gz",
            {
                "pkg-1.0/tests/__init__.py": "",
                "pkg-1.0/docs/__init__.py": "",
                "pkg-1.0/mylib/__init__.py": "",
            },
        )
        result = inspect_sdist(sdist_path)
        self.assertEqual(result["site_paths"], ["mylib"])

    def test_sdist_no_init_py(self):
        sdist_path = self._create_tarball_with_dirs(
            "pkg-1.0.tar.gz",
            {
                "pkg-1.0/nopackage/": None,  # directory only, no __init__.py
            },
        )
        result = inspect_sdist(sdist_path)
        self.assertEqual(result["site_paths"], [])

    def test_sdist_ignores_non_package_top_level_dirs(self):
        """Top-level sdist directories without Python modules (.github/, requirements/) are ignored."""
        sdist_path = self._create_tarball_with_dirs(
            "packaging-23.2.tar.gz",
            {
                "packaging-23.2/.github/workflows/x.yml": "name: ci\n",
                "packaging-23.2/requirements/base.txt": "pytest\n",
                "packaging-23.2/packaging/__init__.py": "",
            },
        )
        result = inspect_sdist(sdist_path)
        self.assertEqual(result["site_paths"], ["packaging"])

    def test_sdist_namespace_keeps_data_files_when_python_present(self):
        """Data files inside a namespace directory that also contains Python modules are kept."""
        sdist_path = self._create_tarball_with_dirs(
            "ns-pkg-1.0.tar.gz",
            {
                "ns-pkg-1.0/myns/helper.py": "# module\n",
                "ns-pkg-1.0/myns/py.typed": "",
            },
        )
        result = inspect_sdist(sdist_path)
        self.assertEqual(result["site_paths"], ["myns/helper.py", "myns/py.typed"])

    def test_sdist_top_level_paths_pth(self):
        sdist_path = self._create_tarball_with_dirs(
            "rerun_sdk-1.0.tar.gz",
            {
                "rerun_sdk-1.0/rerun_sdk.pth": "import rerun_sdk",
                "rerun_sdk-1.0/rerun_sdk/__init__.py": "",
                "rerun_sdk-1.0/pyproject.toml": '[build-system]\nrequires = ["setuptools"]\nbuild-backend = "setuptools.build_meta"',
            },
        )
        result = inspect_sdist(sdist_path)
        self.assertEqual(result["site_paths"], ["rerun_sdk", "rerun_sdk.pth"])

    def test_wheel_excludes_dist_info(self):
        wheel_path = self.create_zip(
            "pkg-1.0-py3-none-any.whl",
            {
                "pkg-1.0.dist-info/METADATA": "Name: pkg",
                "pkg-1.0.dist-info/RECORD": "",
                "pkg/__init__.py": "",
                "pkg/module.py": "",
            },
        )
        result = inspect_wheel(wheel_path)
        self.assertEqual(result["site_paths"], ["pkg"])

    # -- Namespace package (PEP 420) tests --

    def test_wheel_namespace_package(self):
        """google-cloud-storage style: google/ has no __init__.py."""
        wheel_path = self.create_zip(
            "google_cloud_storage-2.0-py3-none-any.whl",
            {
                "google/cloud/storage/__init__.py": "",
                "google/cloud/storage/blob.py": "",
                "google/cloud/storage/bucket.py": "",
                "google_cloud_storage-2.0.dist-info/METADATA": "Name: google-cloud-storage",
            },
        )
        result = inspect_wheel(wheel_path)
        self.assertEqual(result["site_paths"], ["google/cloud/storage"])

    def test_wheel_namespace_package_multiple_concrete(self):
        """A wheel that provides multiple concrete packages under one namespace."""
        wheel_path = self.create_zip(
            "google_cloud_all-1.0-py3-none-any.whl",
            {
                "google/cloud/storage/__init__.py": "",
                "google/cloud/storage/blob.py": "",
                "google/cloud/bigquery/__init__.py": "",
                "google/cloud/bigquery/client.py": "",
                "google_cloud_all-1.0.dist-info/METADATA": "Name: google-cloud-all",
            },
        )
        result = inspect_wheel(wheel_path)
        self.assertEqual(
            result["site_paths"],
            ["google/cloud/bigquery", "google/cloud/storage"],
        )

    def test_wheel_namespace_with_mid_level_init(self):
        """google/cloud has __init__.py but google/ does not."""
        wheel_path = self.create_zip(
            "google_cloud_core-1.0-py3-none-any.whl",
            {
                "google/cloud/__init__.py": "",
                "google/cloud/client.py": "",
                "google_cloud_core-1.0.dist-info/METADATA": "Name: google-cloud-core",
            },
        )
        result = inspect_wheel(wheel_path)
        # Should stop at google/cloud since it has __init__.py
        self.assertEqual(result["site_paths"], ["google/cloud"])

    def test_wheel_mixed_regular_and_namespace(self):
        """A wheel with both a regular package and a namespace package."""
        wheel_path = self.create_zip(
            "mixed-1.0-py3-none-any.whl",
            {
                "regular_pkg/__init__.py": "",
                "regular_pkg/module.py": "",
                "namespace/sub/concrete/__init__.py": "",
                "namespace/sub/concrete/stuff.py": "",
                "mixed-1.0.dist-info/METADATA": "Name: mixed",
            },
        )
        result = inspect_wheel(wheel_path)
        self.assertEqual(
            result["site_paths"],
            ["namespace/sub/concrete", "regular_pkg"],
        )

    def test_wheel_namespace_skips_subpackages(self):
        """Shallowest concrete package should subsume deeper ones."""
        wheel_path = self.create_zip(
            "deep-1.0-py3-none-any.whl",
            {
                "ns/mid/__init__.py": "",
                "ns/mid/deep/__init__.py": "",
                "ns/mid/deep/deeper/__init__.py": "",
                "deep-1.0.dist-info/METADATA": "Name: deep",
            },
        )
        result = inspect_wheel(wheel_path)
        # ns/mid has __init__.py, so it's the shallowest — deeper ones are subpackages
        self.assertEqual(result["site_paths"], ["ns/mid"])

    def test_sdist_namespace_package(self):
        """Namespace package in an sdist (standard layout)."""
        sdist_path = self._create_tarball_with_dirs(
            "google-cloud-storage-2.0.tar.gz",
            {
                "google-cloud-storage-2.0/google/cloud/storage/__init__.py": "",
                "google-cloud-storage-2.0/google/cloud/storage/blob.py": "",
                "google-cloud-storage-2.0/pyproject.toml": '[build-system]\nrequires = ["setuptools"]\nbuild-backend = "setuptools.build_meta"',
            },
        )
        result = inspect_sdist(sdist_path)
        self.assertEqual(result["site_paths"], ["google/cloud/storage"])

    def test_sdist_namespace_src_layout(self):
        """Namespace package in an sdist with src-layout."""
        sdist_path = self._create_tarball_with_dirs(
            "google-cloud-storage-2.0.tar.gz",
            {
                "google-cloud-storage-2.0/src/google/cloud/storage/__init__.py": "",
                "google-cloud-storage-2.0/src/google/cloud/storage/blob.py": "",
                "google-cloud-storage-2.0/pyproject.toml": '[build-system]\nrequires = ["setuptools"]\nbuild-backend = "setuptools.build_meta"',
            },
        )
        result = inspect_sdist(sdist_path)
        self.assertEqual(result["site_paths"], ["google/cloud/storage"])

    # -- pkgutil-style / well-known namespace package tests --

    def test_wheel_pkgutil_namespace(self):
        """backports.tarfile style: backports/__init__.py uses pkgutil.extend_path."""
        wheel_path = self.create_zip(
            "backports.tarfile-1.2.0-py3-none-any.whl",
            {
                "backports/__init__.py": "__path__ = __import__('pkgutil').extend_path(__path__, __name__)\n",
                "backports/tarfile/__init__.py": "",
                "backports/tarfile/compat/__init__.py": "",
                "backports.tarfile-1.2.0.dist-info/METADATA": "Name: backports.tarfile",
            },
        )
        self.assertEqual(inspect_wheel(wheel_path)["site_paths"], ["backports/tarfile"])

    def test_wheel_pkgutil_namespace_module(self):
        wheel_path = self.create_zip(
            "backports.entry_points_selectable-1.3.0-py3-none-any.whl",
            {
                "backports/__init__.py": "__path__ = __import__('pkgutil').extend_path(__path__, __name__)\n",
                "backports/entry_points_selectable.py": "",
            },
        )
        self.assertEqual(inspect_wheel(wheel_path)["site_paths"], ["backports/entry_points_selectable.py"])

    def test_wheel_pkg_resources_nested_namespace(self):
        """Old google-cloud style: google/ and google/cloud/ both declare_namespace."""
        declare = "__import__('pkg_resources').declare_namespace(__name__)\n"
        wheel_path = self.create_zip(
            "google_cloud_storage-1.0-py3-none-any.whl",
            {
                "google/__init__.py": declare,
                "google/cloud/__init__.py": "try:\n    import pkg_resources\n    pkg_resources.declare_namespace(__name__)\nexcept ImportError:\n    pass\n",
                "google/cloud/storage/__init__.py": "",
                "google/cloud/storage/blob.py": "",
            },
        )
        self.assertEqual(inspect_wheel(wheel_path)["site_paths"], ["google/cloud/storage"])

    def test_wheel_nvidia_namespace(self):
        """nvidia wheels ship an empty nvidia/__init__.py but share the namespace.

        The shared libraries are linked individually below real directories, so
        libcusparse's `$ORIGIN/../../nvjitlink/lib` RPATH resolves in the venv.
        Directories without shared libraries (include/) are still linked whole.
        """
        wheel_path = self.create_zip(
            "nvidia_cusparse_cu12-12.0-py3-none-manylinux1_x86_64.whl",
            {
                "nvidia/__init__.py": "",
                "nvidia/cusparse/__init__.py": "",
                "nvidia/cusparse/include/__init__.py": "",
                "nvidia/cusparse/include/cusparse.h": "",
                "nvidia/cusparse/lib/__init__.py": "",
                "nvidia/cusparse/lib/libcusparse.so.12": "",
            },
        )
        self.assertEqual(
            inspect_wheel(wheel_path)["site_paths"],
            [
                "nvidia/cusparse/__init__.py",
                "nvidia/cusparse/include",
                "nvidia/cusparse/lib/__init__.py",
                "nvidia/cusparse/lib/libcusparse.so.12",
            ],
        )

    def test_wheel_top_level_package_with_shared_libraries_is_linked_whole(self):
        """Top-level packages keep RPATHs inside the wheel (e.g. auditwheel's .libs dir)."""
        wheel_path = self.create_zip(
            "numpy-2.0-cp313-cp313-manylinux_2_28_x86_64.whl",
            {
                "numpy/__init__.py": "",
                "numpy/_core/__init__.py": "",
                "numpy/_core/_multiarray_umath.cpython-313-x86_64-linux-gnu.so": "",
                "numpy.libs/libscipy_openblas64_-1234abcd.so": "",
            },
        )
        self.assertEqual(
            inspect_wheel(wheel_path)["site_paths"],
            ["numpy", "numpy.libs/libscipy_openblas64_-1234abcd.so"],
        )

    def test_wheel_namespace_keeps_data_files(self):
        """PyQt5-Qt5 style: Qt's data files under a namespace must be linked too.

        Two wheels can share any directory below a namespace (PyQtWebEngine-Qt5 also
        installs into PyQt5/Qt5/translations), so data-only directories without an
        __init__.py are descended like any other namespace directory.
        """
        wheel_path = self.create_zip(
            "pyqt5_qt5-5.15.0-py3-none-manylinux2014_x86_64.whl",
            {
                "PyQt5/Qt5/lib/libQt5Core.so.5": "",
                "PyQt5/Qt5/qml/QtQuick.2/qmldir": "",
                "PyQt5/Qt5/qml/QtQuick.2/libqtquick2plugin.so": "",
                "PyQt5/Qt5/translations/qt_de.qm": "",
                "PyQt5/Qt5/plugins/platforms/libqoffscreen.so": "",
            },
        )
        self.assertEqual(
            inspect_wheel(wheel_path)["site_paths"],
            [
                "PyQt5/Qt5/lib/libQt5Core.so.5",
                "PyQt5/Qt5/plugins/platforms/libqoffscreen.so",
                "PyQt5/Qt5/qml/QtQuick.2/libqtquick2plugin.so",
                "PyQt5/Qt5/qml/QtQuick.2/qmldir",
                "PyQt5/Qt5/translations/qt_de.qm",
            ],
        )

    def test_wheel_pkgutil_namespace_keeps_non_module_files(self):
        """PyQt5 style: type stubs and other files next to a pkgutil __init__.py are linked."""
        wheel_path = self.create_zip(
            "PyQt5-5.15.0-cp38-abi3-manylinux_2_17_x86_64.whl",
            {
                "PyQt5/__init__.py": "import pkgutil\n__path__ = pkgutil.extend_path(__path__, __name__)\n",
                "PyQt5/__pycache__/__init__.cpython-313.pyc": "",
                "PyQt5/QtCore.abi3.so": "",
                "PyQt5/QtCore.pyi": "",
                "PyQt5/py.typed": "",
            },
        )
        self.assertEqual(
            inspect_wheel(wheel_path)["site_paths"],
            ["PyQt5/QtCore.abi3.so", "PyQt5/QtCore.pyi", "PyQt5/py.typed"],
        )

    def test_wheel_purelib_pkgutil_namespace(self):
        wheel_path = self.create_zip(
            "pkg-1.0-py3-none-any.whl",
            {
                "pkg-1.0.data/purelib/ns/__init__.py": "import pkgutil\n__path__ = pkgutil.extend_path(__path__, __name__)\n",
                "pkg-1.0.data/purelib/ns/sub/__init__.py": "",
            },
        )
        self.assertEqual(inspect_wheel(wheel_path)["site_paths"], ["ns/sub"])

    def test_sdist_pkgutil_namespace(self):
        sdist_path = self._create_tarball_with_dirs(
            "backports.tarfile-1.2.0.tar.gz",
            {
                "backports.tarfile-1.2.0/backports/__init__.py": "__path__ = __import__('pkgutil').extend_path(__path__, __name__)\n",
                "backports.tarfile-1.2.0/backports/tarfile/__init__.py": "",
            },
        )
        self.assertEqual(inspect_sdist(sdist_path)["site_paths"], ["backports/tarfile"])

    def test_sdist_top_level_txt_pkgutil_namespace(self):
        """top_level.txt names that are namespace packages resolve to their concrete paths."""
        sdist_path = self._create_tarball_with_dirs(
            "backports.tarfile-1.2.0.tar.gz",
            {
                "backports.tarfile-1.2.0/backports.tarfile.egg-info/top_level.txt": "backports\n_cext\n",
                "backports.tarfile-1.2.0/backports/__init__.py": "__path__ = __import__('pkgutil').extend_path(__path__, __name__)\n",
                "backports.tarfile-1.2.0/backports/tarfile/__init__.py": "",
            },
        )
        # _cext has no files to scan (e.g. a C-only extension), so it's kept as declared.
        self.assertEqual(inspect_sdist(sdist_path)["site_paths"], ["_cext", "backports/tarfile"])

    def test_wheel_pkg_resources_like_package_is_regular(self):
        """setuptools' pkg_resources/__init__.py defines declare_namespace; it's not a namespace."""
        init = (
            '"""Package resource API."""\n'
            "import sys\n"
            "import pkgutil\n"
            "_namespace_packages = {}\n"
            "def declare_namespace(packageName):\n"
            '    """Declare that package \'packageName\' is a namespace package"""\n'
            "    path = pkgutil.extend_path([], packageName)\n"
            "    _namespace_packages[packageName] = path\n"
            "class WorkingSet:\n"
            "    pass\n"
        ) + "# padding\n" * 2000
        wheel_path = self.create_zip(
            "setuptools-75.6.0-py3-none-any.whl",
            {
                "pkg_resources/__init__.py": init,
                "pkg_resources/tests/__init__.py": "",
                "setuptools/__init__.py": "",
            },
        )
        self.assertEqual(inspect_wheel(wheel_path)["site_paths"], ["pkg_resources", "setuptools"])

    def test_namespace_init_classification(self):
        pkgutil_stub = "__path__ = __import__('pkgutil').extend_path(__path__, __name__)\n"
        stub = {"pkg/sub"}
        hybrid = {"pkg/__init__.py", "pkg/sub"}
        regular = {"pkg"}
        cases = {
            # Pure namespace stubs (drop __init__.py).
            "pkgutil_one_liner": (pkgutil_stub, stub),
            "pkgutil_import": ("import pkgutil\n__path__ = pkgutil.extend_path(__path__, __name__)\n", stub),
            "from_import": ("from pkgutil import extend_path\n__path__ = extend_path(__path__, __name__)\n", stub),
            "future_import_stub": (
                "from __future__ import annotations\n"
                "from pkgutil import extend_path\n"
                "__path__ = extend_path(__path__, __name__)\n",
                stub,
            ),
            "docstring_stub": (
                '"""Namespace package.\n\nShared by several distributions.\n"""\n'
                "__import__('pkg_resources').declare_namespace(__name__)\n",
                stub,
            ),
            "try_except_dual_stub": (
                "try:\n"
                "    __import__('pkg_resources').declare_namespace(__name__)\n"
                "except ImportError:\n"
                "    __path__ = __import__('pkgutil').extend_path(__path__, __name__)\n",
                stub,
            ),
            # Code-bearing hybrid namespaces (split dir, keep __init__.py).
            "extend_path_with_version": (pkgutil_stub + "__version__ = '1.0'\n", hybrid),
            "declare_namespace_with_version": (
                "__import__('pkg_resources').declare_namespace(__name__)\n__version__ = '1.0'\n",
                hybrid,
            ),
            "extend_path_under_top_level_if": (
                "import sys\n"
                "if sys.version_info >= (3, 0):\n"
                "    __path__ = __import__('pkgutil').extend_path(__path__, __name__)\n"
                "VALUE = 1\n",
                hybrid,
            ),
            "extend_path_annotated_assign": (
                "__path__: list[str] = __import__('pkgutil').extend_path(__path__, __name__)\nVALUE = 1\n",
                hybrid,
            ),
            # Regular packages (keep whole dir).
            "extend_path_inside_def": (
                "import pkgutil\ndef helper():\n    __path__ = pkgutil.extend_path(__path__, __name__)\n",
                regular,
            ),
            "extend_path_inside_class": (
                "import pkgutil\nclass Helper:\n    __path__ = pkgutil.extend_path(__path__, __name__)\n",
                regular,
            ),
            "comment_mentions_declare_namespace": (
                "# Unlike pkg_resources.declare_namespace, this is a regular package.\nVALUE = 1\n",
                regular,
            ),
            "defines_declare_namespace": ("def declare_namespace(packageName):\n    pass\n", regular),
            "empty": ("", regular),
            "imports_only": ("import pkgutil\n", regular),
            "syntax_error": ("def (\n", regular),
        }
        for name, (init, expected) in cases.items():
            with self.subTest(name):
                files = {"pkg/__init__.py": init, "pkg/sub/__init__.py": ""}
                self.assertEqual(_resolve_top_level_paths(set(files), {"pkg"}, files.get), expected)

    def test_wheel_hybrid_namespace_package(self):
        """Code-bearing extend_path packages (e.g. airflow) split top-level while keeping __init__.py and asset dirs."""
        hybrid_init = "__path__ = __import__('pkgutil').extend_path(__path__, __name__)\n__version__ = '3.4.0'\n"
        wheel_files = {
            "myfw/__init__.py": hybrid_init,
            "myfw/__pycache__/__init__.cpython-314.pyc": b"",
            "myfw/config.py": "SETTING = 1\n",
            "myfw/api/__init__.py": "",
            "myfw/api/routes.py": "",
            "myfw/ui/index.html": "<html></html>",
            "myfw/ui/assets/app.js": "console.log(1);",
            "myfw/providers/builtin/__init__.py": "",
            "myfw/native/ext.so": b"",
            "myfw/native/data.txt": "x",
            "myfw/libs/libfoo.dylib": b"",
            "myfw/libs/README.txt": "lib",
            "myfw/subns/__init__.py": hybrid_init,
            "myfw/subns/child/__init__.py": "",
            "myfw/subns/assets/logo.svg": "<svg/>",
            "myfw_core-3.4.0.dist-info/METADATA": "Name: myfw-core\nVersion: 3.4.0\n",
        }
        wheel_path = self.create_zip("myfw_core-3.4.0-py3-none-any.whl", wheel_files)
        expected = [
            "myfw/__init__.py",
            "myfw/api",
            "myfw/config.py",
            "myfw/libs/README.txt",
            "myfw/libs/libfoo.dylib",
            "myfw/native/data.txt",
            "myfw/native/ext.so",
            "myfw/providers/builtin",
            "myfw/subns/__init__.py",
            "myfw/subns/assets",
            "myfw/subns/child",
            "myfw/ui",
        ]
        self.assertEqual(inspect_wheel(wheel_path)["site_paths"], expected)

        # Install-time validation (find_installed_site_paths) must agree with inspect_wheel.
        lib_dir = self.temp_path / "hybrid_site_packages"
        for rel, content in wheel_files.items():
            if rel.startswith("myfw_core-"):
                continue
            target = lib_dir / rel
            target.parent.mkdir(parents=True, exist_ok=True)
            if isinstance(content, bytes):
                target.write_bytes(content)
            else:
                target.write_text(content, encoding="utf-8")
        self.assertEqual(inspect_package_mod.find_installed_site_paths(lib_dir), expected)

        # Standalone hybrid package with only __init__.py keeps it so sibling wheels can extend it.
        init_only = self.create_zip(
            "meta_ns-1.0-py3-none-any.whl",
            {
                "meta_ns/__init__.py": hybrid_init,
                "meta_ns-1.0.dist-info/METADATA": "Name: meta-ns\nVersion: 1.0\n",
            },
        )
        self.assertEqual(inspect_wheel(init_only)["site_paths"], ["meta_ns/__init__.py"])

    def test_resolve_top_level_paths(self):
        pkgutil_init = "__path__ = __import__('pkgutil').extend_path(__path__, __name__)\n"
        declare_init = "__import__('pkg_resources').declare_namespace(__name__)\n"
        files = {
            "regular/__init__.py": "",
            "regular/mod.py": "",
            "pep420/sub/__init__.py": "",
            "pep420/helper.py": "",
            "pkgutil_ns/__init__.py": pkgutil_init,
            "pkgutil_ns/a/__init__.py": "",
            "declare_ns/__init__.py": declare_init,
            "declare_ns/b.py": "",
            "nvidia/__init__.py": "",
            "nvidia/cudnn/__init__.py": "",
            "empty_init/__init__.py": "",
            "empty_init/sub/__init__.py": "",
        }
        top_level_dirs = {f.split("/", 1)[0] for f in files}
        self.assertEqual(
            _resolve_top_level_paths(set(files), top_level_dirs, files.get),
            {
                "regular",
                "pep420/sub",
                "pep420/helper.py",
                "pkgutil_ns/a",
                "declare_ns/b.py",
                "nvidia/cudnn",
                "empty_init",
            },
        )

        # Without a reader, pkgutil-style namespaces can't be detected.
        self.assertIn("pkgutil_ns", _resolve_top_level_paths(set(files), {"pkgutil_ns"}))

    # -- source_dir tests --

    def test_sdist_source_dir_basic(self):
        """Source subdirectory: package is nested under packages/mylib/."""
        sdist_path = self._create_tarball_with_dirs(
            "monorepo-1.0.tar.gz",
            {
                "monorepo-1.0/README.md": "# monorepo",
                "monorepo-1.0/packages/mylib/pyproject.toml": '[build-system]\nrequires = ["setuptools"]\nbuild-backend = "setuptools.build_meta"',
                "monorepo-1.0/packages/mylib/mylib/__init__.py": "",
                "monorepo-1.0/packages/mylib/mylib/core.py": "# core",
                "monorepo-1.0/packages/otherlib/otherlib/__init__.py": "",
            },
        )
        result = inspect_sdist(sdist_path, source_dir="packages/mylib")
        self.assertEqual(result["site_paths"], ["mylib"])
        self.assertEqual(result["build_backend"], "setuptools.build_meta")
        self.assertEqual(result["build_requires"], ["setuptools"])

    def test_sdist_source_dir_src_layout(self):
        """Source subdirectory with src-layout inside the subdirectory."""
        sdist_path = self._create_tarball_with_dirs(
            "monorepo-1.0.tar.gz",
            {
                "monorepo-1.0/packages/mylib/pyproject.toml": '[build-system]\nrequires = ["flit_core"]\nbuild-backend = "flit_core.buildapi"',
                "monorepo-1.0/packages/mylib/src/mylib/__init__.py": "",
                "monorepo-1.0/packages/mylib/src/mylib/utils.py": "# utils",
            },
        )
        result = inspect_sdist(sdist_path, source_dir="packages/mylib")
        self.assertEqual(result["site_paths"], ["mylib"])
        self.assertEqual(result["build_backend"], "flit_core.buildapi")

    def test_sdist_source_dir_ignores_sibling_packages(self):
        """Source subdirectory should not pick up packages from sibling directories."""
        sdist_path = self._create_tarball_with_dirs(
            "monorepo-1.0.tar.gz",
            {
                "monorepo-1.0/packages/lib_a/pyproject.toml": '[build-system]\nrequires = ["setuptools"]\nbuild-backend = "setuptools.build_meta"',
                "monorepo-1.0/packages/lib_a/lib_a/__init__.py": "",
                "monorepo-1.0/packages/lib_b/pyproject.toml": '[build-system]\nrequires = ["hatchling"]\nbuild-backend = "hatchling.build"',
                "monorepo-1.0/packages/lib_b/lib_b/__init__.py": "",
            },
        )
        result_a = inspect_sdist(sdist_path, source_dir="packages/lib_a")
        result_b = inspect_sdist(sdist_path, source_dir="packages/lib_b")
        self.assertEqual(result_a["site_paths"], ["lib_a"])
        self.assertEqual(result_a["build_backend"], "setuptools.build_meta")
        self.assertEqual(result_b["site_paths"], ["lib_b"])
        self.assertEqual(result_b["build_backend"], "hatchling.build")

    def test_sdist_source_dir_pyproject_scoping(self):
        """With source_dir, the correct pyproject.toml is read (not the root one)."""
        sdist_path = self._create_tarball_with_dirs(
            "monorepo-1.0.tar.gz",
            {
                # Root has a different pyproject.toml
                "monorepo-1.0/pyproject.toml": '[build-system]\nrequires = ["poetry-core"]\nbuild-backend = "poetry.core.masonry.api"',
                "monorepo-1.0/packages/mylib/pyproject.toml": '[build-system]\nrequires = ["meson-python"]\nbuild-backend = "mesonpy"',
                "monorepo-1.0/packages/mylib/mylib/__init__.py": "",
            },
        )
        result = inspect_sdist(sdist_path, source_dir="packages/mylib")
        self.assertEqual(result["build_backend"], "mesonpy")
        self.assertEqual(result["build_requires"], ["meson-python"])

    def test_sdist_source_dir_namespace_package(self):
        """Namespace package within a source subdirectory."""
        sdist_path = self._create_tarball_with_dirs(
            "monorepo-1.0.tar.gz",
            {
                "monorepo-1.0/packages/gcs/pyproject.toml": '[build-system]\nrequires = ["setuptools"]\nbuild-backend = "setuptools.build_meta"',
                "monorepo-1.0/packages/gcs/google/cloud/storage/__init__.py": "",
                "monorepo-1.0/packages/gcs/google/cloud/storage/blob.py": "",
            },
        )
        result = inspect_sdist(sdist_path, source_dir="packages/gcs")
        self.assertEqual(result["site_paths"], ["google/cloud/storage"])

    def test_sdist_source_dir_single_level(self):
        """Source subdirectory at a single level deep."""
        sdist_path = self._create_tarball_with_dirs(
            "repo-1.0.tar.gz",
            {
                "repo-1.0/subpkg/pyproject.toml": '[build-system]\nrequires = ["setuptools"]\nbuild-backend = "setuptools.build_meta"',
                "repo-1.0/subpkg/mypkg/__init__.py": "",
            },
        )
        result = inspect_sdist(sdist_path, source_dir="subpkg")
        self.assertEqual(result["site_paths"], ["mypkg"])

    def test_sdist_no_source_dir_unchanged(self):
        """Without source_dir, behavior is unchanged (regression test)."""
        sdist_path = self._create_tarball_with_dirs(
            "pkg-1.0.tar.gz",
            {
                "pkg-1.0/pyproject.toml": '[build-system]\nrequires = ["setuptools"]\nbuild-backend = "setuptools.build_meta"',
                "pkg-1.0/mypkg/__init__.py": "",
                "pkg-1.0/mypkg/core.py": "# core",
            },
        )
        result = inspect_sdist(sdist_path, source_dir="")
        self.assertEqual(result["site_paths"], ["mypkg"])
        self.assertEqual(result["build_backend"], "setuptools.build_meta")

    # -- egg-info/top_level.txt tests --

    def test_sdist_egg_info_top_level_txt(self):
        """When egg-info/top_level.txt is present, it should be the authoritative source."""
        sdist_path = self._create_tarball_with_dirs(
            "netifaces-0.11.0.tar.gz",
            {
                "netifaces-0.11.0/setup.py": "",
                "netifaces-0.11.0/netifaces.c": "/* C source */",
                "netifaces-0.11.0/netifaces.egg-info/top_level.txt": "netifaces\n",
            },
        )
        result = inspect_sdist(sdist_path)
        self.assertEqual(result["site_paths"], ["netifaces"])

    def test_sdist_egg_info_multiple_modules(self):
        """top_level.txt with multiple entries."""
        sdist_path = self._create_tarball_with_dirs(
            "pkg-1.0.tar.gz",
            {
                "pkg-1.0/setup.py": "",
                "pkg-1.0/foo/__init__.py": "",
                "pkg-1.0/bar/__init__.py": "",
                "pkg-1.0/pkg.egg-info/top_level.txt": "foo\nbar\n",
            },
        )
        result = inspect_sdist(sdist_path)
        self.assertEqual(result["site_paths"], ["bar", "foo"])

    def test_sdist_egg_info_ignored_with_source_dir(self):
        """When source_dir is set, egg-info should be skipped (it may belong to the root)."""
        sdist_path = self._create_tarball_with_dirs(
            "monorepo-1.0.tar.gz",
            {
                "monorepo-1.0/pyproject.toml": '[build-system]\nrequires = ["setuptools"]\nbuild-backend = "setuptools.build_meta"',
                "monorepo-1.0/monorepo.egg-info/top_level.txt": "wrong_package\n",
                "monorepo-1.0/packages/mylib/pyproject.toml": '[build-system]\nrequires = ["setuptools"]\nbuild-backend = "setuptools.build_meta"',
                "monorepo-1.0/packages/mylib/mylib/__init__.py": "",
            },
        )
        result = inspect_sdist(sdist_path, source_dir="packages/mylib")
        # Should use heuristic scan, not the root's egg-info
        self.assertEqual(result["site_paths"], ["mylib"])

    def test_sdist_fallback_without_egg_info(self):
        """Without egg-info, falls back to heuristic scanning (regression test)."""
        sdist_path = self._create_tarball_with_dirs(
            "pkg-1.0.tar.gz",
            {
                "pkg-1.0/pyproject.toml": '[build-system]\nrequires = ["flit_core"]\nbuild-backend = "flit_core.buildapi"',
                "pkg-1.0/mypkg/__init__.py": "",
                "pkg-1.0/mypkg/utils.py": "# utils",
            },
        )
        result = inspect_sdist(sdist_path)
        self.assertEqual(result["site_paths"], ["mypkg"])

    def test_sdist_egg_info_zip(self):
        """top_level.txt in a zip-format sdist."""
        sdist_path = self.create_zip(
            "netifaces-0.11.0.zip",
            {
                "netifaces-0.11.0/setup.py": "",
                "netifaces-0.11.0/netifaces.c": "/* C source */",
                "netifaces-0.11.0/netifaces.egg-info/top_level.txt": "netifaces\n",
            },
        )
        result = inspect_sdist(sdist_path)
        self.assertEqual(result["site_paths"], ["netifaces"])

    # -- Standalone files in namespace packages --

    def test_wheel_namespace_standalone_so(self):
        """PyQt5-sip style: a single .so file under a namespace directory.

        PyQt5/sip.cpython-313-x86_64-linux-gnu.so should resolve to PyQt5/sip,
        NOT claim the entire PyQt5 namespace.
        """
        wheel_path = self.create_zip(
            "PyQt5_sip-12.15.0-cp313-cp313-linux_x86_64.whl",
            {
                "PyQt5/sip.cpython-313-x86_64-linux-gnu.so": b"",
                "PyQt5_sip-12.15.0.dist-info/METADATA": "Name: PyQt5-sip",
            },
        )
        result = inspect_wheel(wheel_path)
        self.assertEqual(result["site_paths"], ["PyQt5/sip.cpython-313-x86_64-linux-gnu.so"])

    def test_wheel_namespace_versioned_so(self):
        """hidapi style: a versioned .so file under a namespace directory.

        hidapi.libs/libusb-1-150b88da.0.so.0.1.0 should be preserved with extension.
        """
        wheel_path = self.create_zip(
            "hidapi-0.14.0.post4-cp313-cp313-linux_x86_64.whl",
            {
                "hidapi.libs/libusb-1-150b88da.0.so.0.1.0": b"",
                "hidapi-0.14.0.post4.dist-info/METADATA": "Name: hidapi",
            },
        )
        result = inspect_wheel(wheel_path)
        self.assertEqual(result["site_paths"], ["hidapi.libs/libusb-1-150b88da.0.so.0.1.0"])

    def test_wheel_namespace_standalone_py(self):
        """A standalone .py file under a namespace directory.

        Should resolve to the module path, not the namespace root.
        """
        wheel_path = self.create_zip(
            "ns_helper-1.0-py3-none-any.whl",
            {
                "mynamespace/helper.py": "# helper",
                "ns_helper-1.0.dist-info/METADATA": "Name: ns-helper",
            },
        )
        result = inspect_wheel(wheel_path)
        self.assertEqual(result["site_paths"], ["mynamespace/helper.py"])

    def test_wheel_namespace_standalone_and_subpackage(self):
        """Mix of standalone files and concrete sub-packages in a namespace.

        The standalone file should be kept alongside the sub-package, not
        subsumed by or overclaiming the namespace.
        """
        wheel_path = self.create_zip(
            "google_stuff-1.0-py3-none-any.whl",
            {
                "google/cloud/storage/__init__.py": "",
                "google/cloud/storage/blob.py": "",
                "google/auth.py": "# auth module",
                "google_stuff-1.0.dist-info/METADATA": "Name: google-stuff",
            },
        )
        result = inspect_wheel(wheel_path)
        self.assertEqual(
            result["site_paths"],
            ["google/auth.py", "google/cloud/storage"],
        )

    # -- pre_build_patches tests --

    def test_sdist_pre_build_patch_modifies_pyproject(self):
        """pre_build_patches modifying pyproject.toml are reflected in inspect_sdist."""
        sdist_path = self._create_tarball_with_dirs(
            "pkg-1.0.tar.gz",
            {
                "pkg-1.0/pyproject.toml": (
                    '[build-system]\nrequires = ["setuptools", "unwanted_dep"]\n'
                    'build-backend = "setuptools.build_meta"\n'
                ),
                "pkg-1.0/mypkg/__init__.py": "",
            },
        )
        patch_file = self.temp_path / "fix-pyproject.patch"
        patch_file.write_text(
            "--- a/pyproject.toml\n"
            "+++ b/pyproject.toml\n"
            "@@ -1,3 +1,3 @@\n"
            " [build-system]\n"
            '-requires = ["setuptools", "unwanted_dep"]\n'
            '-build-backend = "setuptools.build_meta"\n'
            '+requires = ["hatchling"]\n'
            '+build-backend = "hatchling.build"\n'
        )
        result = inspect_sdist(sdist_path, pre_build_patches=[patch_file])
        self.assertEqual(result["build_backend"], "hatchling.build")
        self.assertEqual(result["build_requires"], ["hatchling"])
        self.assertEqual(result["site_paths"], ["mypkg"])

    def test_sdist_pre_build_patch_zip_and_source_dir(self):
        """pre_build_patches apply relative to source_dir when source_dir is set."""
        sdist_path = self.create_zip(
            "monorepo-1.0.zip",
            {
                "monorepo-1.0/packages/mylib/pyproject.toml": (
                    '[build-system]\nrequires = ["setuptools"]\nbuild-backend = "setuptools.build_meta"\n'
                ),
                "monorepo-1.0/packages/mylib/mylib/__init__.py": "",
            },
        )
        patch_file = self.temp_path / "fix-subpkg.patch"
        patch_file.write_text(
            "--- a/pyproject.toml\n"
            "+++ b/pyproject.toml\n"
            "@@ -1,3 +1,3 @@\n"
            " [build-system]\n"
            '-requires = ["setuptools"]\n'
            '-build-backend = "setuptools.build_meta"\n'
            '+requires = ["flit_core"]\n'
            '+build-backend = "flit_core.buildapi"\n'
        )
        result = inspect_sdist(
            sdist_path,
            source_dir="packages/mylib",
            pre_build_patches=[patch_file],
        )
        self.assertEqual(result["build_backend"], "flit_core.buildapi")
        self.assertEqual(result["build_requires"], ["flit_core"])
        self.assertEqual(result["site_paths"], ["mylib"])

    def test_sdist_pre_build_patch_adds_package(self):
        """pre_build_patches adding a new package directory update site_paths."""
        sdist_path = self._create_tarball_with_dirs(
            "pkg-1.0.tar.gz",
            {
                "pkg-1.0/pyproject.toml": '[build-system]\nrequires = ["setuptools"]\nbuild-backend = "setuptools.build_meta"\n',
                "pkg-1.0/mypkg/__init__.py": "",
            },
        )
        patch_file = self.temp_path / "add-pkg.patch"
        patch_file.write_text("--- /dev/null\n+++ b/extra_pkg/__init__.py\n@@ -0,0 +1 @@\n+# extra package\n")
        result = inspect_sdist(sdist_path, pre_build_patches=[patch_file])
        self.assertEqual(result["site_paths"], ["extra_pkg", "mypkg"])

    def test_sdist_pre_build_patch_invalid_fails(self):
        """Malformed or unapplicable pre_build_patches raise SystemExit."""
        sdist_path = self._create_tarball_with_dirs(
            "pkg-1.0.tar.gz",
            {
                "pkg-1.0/pyproject.toml": '[build-system]\nrequires = ["setuptools"]\n',
                "pkg-1.0/mypkg/__init__.py": "",
            },
        )
        bad_parse_patch = self.temp_path / "bad_parse.patch"
        bad_parse_patch.write_text("not a valid patch file\n")
        with self.assertRaises(SystemExit) as ctx:
            inspect_sdist(sdist_path, pre_build_patches=[bad_parse_patch])
        self.assertIn("failed to parse patch file", str(ctx.exception))

        bad_apply_patch = self.temp_path / "bad_apply.patch"
        bad_apply_patch.write_text(
            "--- a/pyproject.toml\n+++ b/pyproject.toml\n@@ -1 +1 @@\n-nonexistent line\n+replacement line\n"
        )
        with self.assertRaises(SystemExit) as ctx:
            inspect_sdist(sdist_path, pre_build_patches=[bad_apply_patch])
        self.assertIn("failed to apply patch file", str(ctx.exception))
        self.assertIn("context mismatch", str(ctx.exception))

    def test_sdist_file_only_tarball_infers_dirs_and_src_layout(self):
        """File-only sdists (no explicit DIRTYPE entries) still infer packages and src layout."""
        flat = self.create_tarball(
            "flat-1.0.tar.gz",
            {
                "flat-1.0/pyproject.toml": '[build-system]\nrequires = ["flit_core"]\nbuild-backend = "flit_core.buildapi"\n',
                "flat-1.0/mypkg/__init__.py": "",
                "flat-1.0/mypkg/core.py": "",
            },
        )
        self.assertEqual(inspect_sdist(flat)["site_paths"], ["mypkg"])

        src_pkg = self.create_tarball(
            "srcpkg-1.0.tar.gz",
            {
                "srcpkg-1.0/pyproject.toml": '[build-system]\nrequires = ["hatchling"]\nbuild-backend = "hatchling.build"\n',
                "srcpkg-1.0/src/mypkg/__init__.py": "",
                "srcpkg-1.0/src/mypkg/core.py": "",
            },
        )
        self.assertEqual(inspect_sdist(src_pkg)["site_paths"], ["mypkg"])

    def test_sdist_file_only_non_package_trees_return_empty_site_paths(self):
        """File-only sdists without top-level __init__.py or src/ return [] to keep [imp] fallback."""
        # Maturin custom python-source layout (e.g. python/mypkg/__init__.py, no DIRTYPE entries).
        maturin_sdist = self.create_tarball(
            "maturin_pkg-1.0.tar.gz",
            {
                "maturin_pkg-1.0/pyproject.toml": (
                    '[build-system]\nrequires = ["maturin>=1.0"]\nbuild-backend = "maturin"\n'
                    '[tool.maturin]\npython-source = "python"\n'
                ),
                "maturin_pkg-1.0/Cargo.toml": '[package]\nname = "maturin_pkg"\nversion = "1.0.0"\n',
                "maturin_pkg-1.0/src/lib.rs": "// rust\n",
                "maturin_pkg-1.0/python/maturin_pkg/__init__.py": "",
            },
        )
        self.assertEqual(inspect_sdist(maturin_sdist)["site_paths"], [])

        # Compiled-only file-only sdist with a stray bench/run.py (no bench/__init__.py).
        compiled_sdist = self.create_tarball(
            "cext_pkg-1.0.tar.gz",
            {
                "cext_pkg-1.0/pyproject.toml": '[build-system]\nrequires = ["maturin>=1.0"]\nbuild-backend = "maturin"\n',
                "cext_pkg-1.0/Cargo.toml": '[package]\nname = "cext_pkg"\nversion = "1.0.0"\n',
                "cext_pkg-1.0/crates/core/src/lib.rs": "// rust\n",
                "cext_pkg-1.0/bench/run.py": "# benchmark\n",
            },
        )
        self.assertEqual(inspect_sdist(compiled_sdist)["site_paths"], [])

        # File-only flat package WITH __init__.py alongside stray bench/run.py keeps only the package.
        mixed_sdist = self.create_tarball(
            "mixed_pkg-1.0.tar.gz",
            {
                "mixed_pkg-1.0/pyproject.toml": '[build-system]\nrequires = ["hatchling"]\nbuild-backend = "hatchling.build"\n',
                "mixed_pkg-1.0/mixed_pkg/__init__.py": "",
                "mixed_pkg-1.0/bench/run.py": "# benchmark\n",
            },
        )
        self.assertEqual(inspect_sdist(mixed_sdist)["site_paths"], ["mixed_pkg"])

    def test_sdist_top_level_txt_single_file_module(self):
        """Single-file .py modules declared in top_level.txt resolve to <name>.py."""
        flat = self._create_tarball_with_dirs(
            "six-1.17.0.tar.gz",
            {
                "six-1.17.0/six.py": "# six\n",
                "six-1.17.0/six.egg-info/top_level.txt": "six\n",
            },
        )
        self.assertEqual(inspect_sdist(flat)["site_paths"], ["six.py"])

        src_single = self.create_tarball(
            "single-1.0.tar.gz",
            {
                "single-1.0/src/single.py": "# single\n",
                "single-1.0/src/single.egg-info/top_level.txt": "single\n",
            },
        )
        self.assertEqual(inspect_sdist(src_single)["site_paths"], ["single.py"])

        # C-only sources under src/<pkg>/ must not flip src_layout and turn a C
        # extension in top_level.txt into a namespace dir of .c files.
        c_only = self._create_tarball_with_dirs(
            "cext-1.0.tar.gz",
            {
                "cext-1.0/src/cext/cext.c": "/* c */\n",
                "cext-1.0/cext.egg-info/top_level.txt": "cext\n",
            },
        )
        self.assertEqual(inspect_sdist(c_only)["site_paths"], ["cext"])

    def test_sdist_ignores_nested_fixture_top_level_txt(self):
        """top_level.txt outside root or src/ (e.g. under tests/) is ignored."""
        sdist = self._create_tarball_with_dirs(
            "pkg-1.0.tar.gz",
            {
                "pkg-1.0/tests/fixtures/fake.egg-info/top_level.txt": "wrong_pkg\n",
                "pkg-1.0/realpkg/__init__.py": "",
            },
        )
        self.assertEqual(inspect_sdist(sdist)["site_paths"], ["realpkg"])

    def test_wheel_windows_pyd_and_entry_points_edge_cases(self):
        """Wheels recognize top-level .pyd extensions and parse dist-info entry_points accurately."""
        wheel = self.create_zip(
            "tool-1.0-cp313-cp313-win_amd64.whl",
            {
                "_ext.cp313-win_amd64.pyd": b"",
                "tool/__init__.py": "",
                "tool/entry_points.txt": "[console_scripts]\nwrong = tool:bad\n",
                "tool-1.0.dist-info/entry_points.txt": (
                    "[console_scripts]\n"
                    "MyCLI = tool.cli:main\n"
                    "pct = tool.cli:main_100%\n"
                    "[gui_scripts]\n"
                    "MyGui = tool.gui:run\n"
                    "[custom.group]\n"
                    "urn:a = tool:a\n"
                    "urn:b = tool:b\n"
                ),
            },
        )
        result = inspect_wheel(wheel)
        self.assertEqual(result["site_paths"], ["_ext.cp313-win_amd64.pyd", "tool"])
        self.assertEqual(result["bin_paths"], ["MyCLI", "MyGui", "pct"])

    def test_sdist_extracts_pyproject_scripts(self):
        """inspect_sdist extracts [project.scripts] and [project.gui-scripts] into bin_paths."""
        sdist = self.create_tarball(
            "cli-1.0.tar.gz",
            {
                "cli-1.0/pyproject.toml": (
                    '[project]\nname = "cli"\n'
                    '[project.scripts]\nMyTool = "cli:main"\n'
                    '[project.gui-scripts]\nMyGui = "cli:gui"\n'
                ),
                "cli-1.0/cli/__init__.py": "",
            },
        )
        result = inspect_sdist(sdist)
        self.assertEqual(result["bin_paths"], ["MyGui", "MyTool"])

    def test_single_pass_archive_opens(self):
        """Unpatched tar.gz sdists and .whl zips are opened only once during inspection."""
        sdist = self.create_tarball(
            "singlepass-1.0.tar.gz",
            {
                "singlepass-1.0/pyproject.toml": '[build-system]\nrequires = ["flit_core"]\n',
                "singlepass-1.0/pkg/__init__.py": "",
            },
        )
        with mock.patch("pycross.private.tools.inspect_package.tarfile.open", wraps=tarfile.open) as open_spy:
            result = inspect_sdist(sdist)
        self.assertEqual(open_spy.call_count, 1)
        self.assertEqual(result["site_paths"], ["pkg"])

        wheel = self.create_zip(
            "singlepass-1.0-py3-none-any.whl",
            {
                "pkg/__init__.py": "",
                "singlepass-1.0.dist-info/entry_points.txt": "[console_scripts]\nrun = pkg:main\n",
            },
        )
        with mock.patch("pycross.private.tools.inspect_package.zipfile.ZipFile", wraps=zipfile.ZipFile) as zip_spy:
            wres = inspect_wheel(wheel)
        self.assertEqual(zip_spy.call_count, 1)
        self.assertEqual(wres["bin_paths"], ["run"])

    def test_sdist_pre_build_patch_file_only_excludes_non_package_trees(self):
        """Patched file-only sdists preserve archive-dir trust and still exclude bench/ and crates/."""
        patch_file = self.temp_path / "bump-requires.patch"
        patch_file.write_text(
            "--- a/pyproject.toml\n"
            "+++ b/pyproject.toml\n"
            "@@ -1,2 +1,2 @@\n"
            " [build-system]\n"
            '-requires = ["maturin>=1.0"]\n'
            '+requires = ["maturin>=1.5"]\n'
        )

        # File-only tarball (no DIRTYPE entries): bench/run.py and crates/ must remain excluded.
        compiled_sdist = self.create_tarball(
            "cext_pkg-1.0.tar.gz",
            {
                "cext_pkg-1.0/pyproject.toml": (
                    '[build-system]\nrequires = ["maturin>=1.0"]\nbuild-backend = "maturin"\n'
                ),
                "cext_pkg-1.0/Cargo.toml": '[package]\nname = "cext_pkg"\nversion = "1.0.0"\n',
                "cext_pkg-1.0/crates/core/src/lib.rs": "// rust\n",
                "cext_pkg-1.0/bench/run.py": "# benchmark\n",
            },
        )
        patched_compiled = inspect_sdist(compiled_sdist, pre_build_patches=[patch_file])
        self.assertEqual(patched_compiled["build_requires"], ["maturin>=1.5"])
        self.assertEqual(patched_compiled["site_paths"], [])

        # File-only zip with a real package alongside stray bench/run.py keeps only the package.
        mixed_zip = self.create_zip(
            "mixed_pkg-1.0.zip",
            {
                "mixed_pkg-1.0/pyproject.toml": (
                    '[build-system]\nrequires = ["maturin>=1.0"]\nbuild-backend = "maturin"\n'
                ),
                "mixed_pkg-1.0/mixed_pkg/__init__.py": "",
                "mixed_pkg-1.0/bench/run.py": "# benchmark\n",
                "mixed_pkg-1.0/crates/core/src/lib.rs": "// rust\n",
            },
        )
        patched_mixed = inspect_sdist(mixed_zip, pre_build_patches=[patch_file])
        self.assertEqual(patched_mixed["site_paths"], ["mixed_pkg"])

        # Explicit DIRTYPE archive keeps trusting explicit namespace directories after patching.
        ns_sdist = self._create_tarball_with_dirs(
            "ns_pkg-1.0.tar.gz",
            {
                "ns_pkg-1.0/pyproject.toml": (
                    '[build-system]\nrequires = ["maturin>=1.0"]\nbuild-backend = "maturin"\n'
                ),
                "ns_pkg-1.0/myns/helper.py": "# namespace module\n",
            },
        )
        patched_ns = inspect_sdist(ns_sdist, pre_build_patches=[patch_file])
        self.assertEqual(patched_ns["site_paths"], ["myns/helper.py"])

        # File-only tarball + patch creating newpkg/__init__.py discovers newpkg while still excluding bench/.
        add_pkg_patch = self.temp_path / "add-newpkg.patch"
        add_pkg_patch.write_text("--- /dev/null\n+++ b/newpkg/__init__.py\n@@ -0,0 +1 @@\n+# new package\n")
        patched_added = inspect_sdist(compiled_sdist, pre_build_patches=[add_pkg_patch])
        self.assertEqual(patched_added["site_paths"], ["newpkg"])

    def test_wheel_and_installed_site_paths_do_not_require_tomllib(self):
        """Importing inspect_package and inspecting wheels/site-packages work without stdlib tomllib (Python 3.10)."""
        wheel = self.create_zip(
            "pkg-1.0-py3-none-any.whl",
            {
                "pkg/__init__.py": "",
                "pkg-1.0.dist-info/METADATA": "Name: pkg",
            },
        )
        lib_dir = self.temp_path / "site-packages"
        (lib_dir / "pkg").mkdir(parents=True)
        (lib_dir / "pkg" / "__init__.py").write_text("", encoding="utf-8")

        spec = importlib.util.spec_from_file_location("_inspect_package_no_tomllib", inspect_package_mod.__file__)
        assert spec is not None and spec.loader is not None
        fresh_mod = importlib.util.module_from_spec(spec)

        with mock.patch.dict(sys.modules, {"tomllib": None}):
            spec.loader.exec_module(fresh_mod)
            self.assertEqual(fresh_mod.inspect_wheel(wheel)["site_paths"], ["pkg"])
            self.assertEqual(fresh_mod.find_installed_site_paths(lib_dir), ["pkg"])

            # Python 3.10 sdist fallback uses pip._vendor.tomli when tomllib is absent.
            fake_tomli = types.ModuleType("pip._vendor.tomli")
            fake_tomli.TOMLDecodeError = ValueError
            fake_tomli.loads = lambda _s: {"build-system": {"build-backend": "fallback.backend", "requires": ["x"]}}
            fake_vendor = types.ModuleType("pip._vendor")
            fake_vendor.tomli = fake_tomli
            fake_pip = types.ModuleType("pip")
            fake_pip._vendor = fake_vendor

            sdist = self.create_tarball(
                "py310-1.0.tar.gz",
                {
                    "py310-1.0/pyproject.toml": '[build-system]\nbuild-backend = "ignored"\n',
                    "py310-1.0/pkg/__init__.py": "",
                },
            )
            with mock.patch.dict(
                sys.modules,
                {"pip": fake_pip, "pip._vendor": fake_vendor, "pip._vendor.tomli": fake_tomli},
            ):
                result = fresh_mod.inspect_sdist(sdist)
            self.assertEqual(result["build_backend"], "fallback.backend")
            self.assertEqual(result["build_requires"], ["x"])

    # -- extract_files_dir / extract_file_patterns tests --

    def test_sdist_extract_files_single_pass_tar_and_zip(self):
        """Requested files are extracted in the single archive pass with exact vs **/ matching."""
        files = {
            "pkg-1.0/pyproject.toml": '[build-system]\nbuild-backend = "maturin"\n[tool.maturin]\nmanifest-path = "crates/py/Cargo.toml"\n',
            "pkg-1.0/Cargo.lock": "root lock\n",
            "pkg-1.0/crates/py/Cargo.lock": "nested lock\n",
            "pkg-1.0/tests/fixtures/pyproject.toml": "# should not match exact pyproject.toml\n",
            "pkg-1.0/pkg/__init__.py": "",
        }
        patterns = ("pyproject.toml", "**/Cargo.lock")

        tar_sdist = self.create_tarball("pkg-1.0.tar.gz", files)
        tar_out = self.temp_path / "tar_extracted"
        with mock.patch("pycross.private.tools.inspect_package.tarfile.open", wraps=tarfile.open) as open_spy:
            res = inspect_sdist(tar_sdist, extract_files_dir=tar_out, extract_file_patterns=patterns)
        self.assertEqual(open_spy.call_count, 1)
        self.assertEqual(res["build_backend"], "maturin")
        self.assertEqual((tar_out / "pyproject.toml").read_text(), files["pkg-1.0/pyproject.toml"])
        self.assertEqual((tar_out / "Cargo.lock").read_text(), "root lock\n")
        self.assertEqual((tar_out / "crates" / "py" / "Cargo.lock").read_text(), "nested lock\n")
        self.assertFalse((tar_out / "tests" / "fixtures" / "pyproject.toml").exists())

        zip_sdist = self.create_zip("pkg-1.0.zip", files)
        zip_out = self.temp_path / "zip_extracted"
        with mock.patch("pycross.private.tools.inspect_package.zipfile.ZipFile", wraps=zipfile.ZipFile) as zip_spy:
            res_zip = inspect_sdist(zip_sdist, extract_files_dir=zip_out, extract_file_patterns=patterns)
        self.assertEqual(zip_spy.call_count, 1)
        self.assertEqual(res_zip["build_backend"], "maturin")
        self.assertEqual((zip_out / "Cargo.lock").read_text(), "root lock\n")
        self.assertEqual((zip_out / "crates" / "py" / "Cargo.lock").read_text(), "nested lock\n")

    def test_sdist_extract_files_respects_source_dir_and_pre_build_patches(self):
        """Archive-root extraction preserves parent workspace Cargo.lock above source_dir and includes patches."""
        # Parent Cargo workspace with Python package in source_dir="py".
        ws_sdist = self.create_tarball(
            "ws-1.0.tar.gz",
            {
                "ws-1.0/Cargo.toml": '[workspace]\nmembers = ["py"]\n',
                "ws-1.0/Cargo.lock": "workspace root lock\n",
                "ws-1.0/py/pyproject.toml": '[build-system]\nrequires = ["maturin"]\nbuild-backend = "maturin"\n',
                "ws-1.0/py/Cargo.toml": '[package]\nname = "py"\nversion = "0.1.0"\n',
                "ws-1.0/py/x/__init__.py": "",
            },
        )
        ws_out = self.temp_path / "ws_out"
        ws_res = inspect_sdist(
            ws_sdist,
            source_dir="py",
            extract_files_dir=ws_out,
            extract_file_patterns=("**/pyproject.toml", "**/Cargo.lock"),
        )
        self.assertEqual(ws_res["build_backend"], "maturin")
        self.assertEqual(ws_res["site_paths"], ["x"])
        self.assertEqual((ws_out / "Cargo.lock").read_text(), "workspace root lock\n")
        self.assertIn('build-backend = "maturin"', (ws_out / "py" / "pyproject.toml").read_text())

        # Patched sdist with source_dir applies patches in source_dir while retaining archive-root Cargo.lock.
        sdist = self.create_tarball(
            "mono-1.0.tar.gz",
            {
                "mono-1.0/pyproject.toml": '[build-system]\nbuild-backend = "setuptools.build_meta"\n',
                "mono-1.0/Cargo.lock": "root lock\n",
                "mono-1.0/bindings/py/pyproject.toml": (
                    '[build-system]\nrequires = ["maturin"]\nbuild-backend = "maturin"\n'
                    '[tool.maturin]\nmanifest-path = "rust/Cargo.toml"\n'
                ),
                "mono-1.0/bindings/py/rust/Cargo.lock": "old lock\n",
            },
        )
        patch_file = self.temp_path / "update-lock.patch"
        patch_file.write_text("--- a/rust/Cargo.lock\n+++ b/rust/Cargo.lock\n@@ -1 +1 @@\n-old lock\n+patched lock\n")

        out_patched = self.temp_path / "out_patched"
        patched_res = inspect_sdist(
            sdist,
            source_dir="bindings/py",
            pre_build_patches=[patch_file],
            extract_files_dir=out_patched,
            extract_file_patterns=("**/pyproject.toml", "**/Cargo.lock"),
        )
        self.assertEqual(patched_res["build_backend"], "maturin")
        self.assertEqual((out_patched / "Cargo.lock").read_text(), "root lock\n")
        self.assertEqual((out_patched / "bindings" / "py" / "rust" / "Cargo.lock").read_text(), "patched lock\n")
        self.assertIn(
            'manifest-path = "rust/Cargo.toml"',
            (out_patched / "bindings" / "py" / "pyproject.toml").read_text(),
        )

    def test_sdist_extract_files_rejects_traversal_and_absolute_paths(self):
        """Archive entries with '..' traversal or leading '/' are never written."""
        sdist = self.temp_path / "evil-1.0.tar.gz"
        with tarfile.open(sdist, "w:gz") as tar:
            for arcname, content in (
                ("../evil/Cargo.lock", b"traversal"),
                ("/abs/Cargo.lock", b"absolute"),
                ("evil-1.0/../../escape/Cargo.lock", b"nested traversal"),
                ("evil-1.0/Cargo.lock", b"safe lock"),
            ):
                info = tarfile.TarInfo(name=arcname)
                info.size = len(content)
                tar.addfile(info, io.BytesIO(content))

        extract_root = self.temp_path / "sandbox" / "extracted"
        inspect_sdist(
            sdist,
            extract_files_dir=extract_root,
            extract_file_patterns=("**/Cargo.lock",),
        )

        written = sorted(p.relative_to(extract_root).as_posix() for p in extract_root.rglob("*") if p.is_file())
        self.assertEqual(written, ["Cargo.lock"])
        self.assertEqual((extract_root / "Cargo.lock").read_text(), "safe lock")
        self.assertFalse((self.temp_path / "sandbox" / "evil").exists())
        self.assertFalse((self.temp_path / "evil").exists())
        self.assertFalse((self.temp_path / "escape").exists())
        self.assertFalse((extract_root / "abs").exists())

    def test_wheel_include_raw_files(self):
        """include_raw_files exposes raw site/data files and console_scripts only when requested."""
        wheel_path = self.create_zip(
            "demo_pkg-1.0.0-py3-none-any.whl",
            {
                "demo_pkg/__init__.py": "",
                "demo_pkg/core.py": "",
                "demo_pkg-1.0.0.data/data/share/demo/info.txt": "hi",
                "demo_pkg-1.0.0.dist-info/METADATA": "Name: demo-pkg\nVersion: 1.0.0\n",
                "demo_pkg-1.0.0.dist-info/entry_points.txt": (
                    "[console_scripts]\n"
                    "demo-cli = demo_pkg.core:main [extra]\n"
                    "[gui_scripts]\n"
                    "demo-gui = demo_pkg.core:gui\n"
                ),
            },
        )
        default_res = inspect_wheel(wheel_path)
        self.assertNotIn("raw_site_files", default_res)
        self.assertNotIn("raw_data_files", default_res)
        self.assertNotIn("console_scripts", default_res)

        raw_res = inspect_wheel(wheel_path, include_raw_files=True)
        self.assertEqual(
            raw_res["raw_site_files"],
            [
                "demo_pkg-1.0.0.dist-info/METADATA",
                "demo_pkg-1.0.0.dist-info/entry_points.txt",
                "demo_pkg/__init__.py",
                "demo_pkg/core.py",
            ],
        )
        self.assertEqual(raw_res["raw_data_files"], ["share/demo/info.txt"])
        self.assertEqual(raw_res["console_scripts"], ["demo-cli=demo_pkg.core:main"])

    def test_sdist_include_raw_files_console_scripts(self):
        """inspect_sdist emits console_scripts from [project.scripts] when include_raw_files is set."""
        sdist_path = self.create_tarball(
            "demo_sdist-1.0.0.tar.gz",
            {
                "demo_sdist-1.0.0/pyproject.toml": (
                    '[project]\nname = "demo-sdist"\n[project.scripts]\nmy-tool = "demo_sdist.cli:run [dev]"\n'
                ),
                "demo_sdist-1.0.0/demo_sdist/__init__.py": "",
            },
        )
        default_res = inspect_sdist(sdist_path)
        self.assertNotIn("console_scripts", default_res)

        raw_res = inspect_sdist(sdist_path, include_raw_files=True)
        self.assertEqual(raw_res["console_scripts"], ["my-tool=demo_sdist.cli:run"])


if __name__ == "__main__":
    unittest.main()
