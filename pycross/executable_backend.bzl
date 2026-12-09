"""Public entry point for the `rules_python` executable backend toolchain."""

load(
    "//pycross/private:executable_backend.bzl",
    _pycross_executable_backend_toolchain = "pycross_executable_backend_toolchain",
)

pycross_executable_backend_toolchain = _pycross_executable_backend_toolchain
