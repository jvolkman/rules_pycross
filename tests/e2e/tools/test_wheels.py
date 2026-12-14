#!/usr/bin/env python3
"""Install built e2e wheels into fresh venvs and run each workspace's pytest suite."""

from __future__ import annotations

import argparse
import platform
import subprocess
import sys
import tempfile
from pathlib import Path

_TARGET_WHEEL_GLOBS = {
    "linux_x86_64": "*manylinux*_x86_64.whl",
    "linux_aarch64": "*manylinux*_aarch64.whl",
    "linux_x86_64_musl": "*musllinux*_x86_64.whl",
    "macos": "*macosx*.whl",
}

# Workspaces known not to produce wheels for a given target (denylist so newly added
# build_* workspaces are tested by default rather than silently skipped).
_UNSUPPORTED_WORKSPACES: dict[str, frozenset[str]] = {
    "linux_aarch64": frozenset({"build_cmake", "build_maturin"}),
    "linux_x86_64_musl": frozenset({"build_maturin", "build_pure_python"}),
}


def detect_target(
    sys_platform: str | None = None,
    machine: str | None = None,
    libc_name: str | None = None,
) -> str:
    """Detect the wheel target key for the current host."""
    plat = sys.platform if sys_platform is None else sys_platform
    arch = platform.machine() if machine is None else machine
    if plat == "darwin":
        return "macos"
    if plat == "linux":
        libc = platform.libc_ver()[0] if libc_name is None else libc_name
        if arch == "x86_64":
            return "linux_x86_64" if libc == "glibc" else "linux_x86_64_musl"
        if arch in ("aarch64", "arm64") and libc == "glibc":
            return "linux_aarch64"
        raise ValueError(f"Unsupported host platform: {plat}-{arch} (libc={libc!r})")
    raise ValueError(f"Unsupported host platform: {plat}-{arch}")


def workspace_supported(ws: str, target: str) -> bool:
    """Return True if workspace `ws` produces wheels for `target`."""
    return ws not in _UNSUPPORTED_WORKSPACES.get(target, frozenset())


def select_wheels(artifact_dir: Path, target: str) -> list[Path]:
    """Return sorted wheel paths in `artifact_dir` matching `target` (plus pure wheels)."""
    if not artifact_dir.is_dir():
        raise FileNotFoundError(f"Wheel directory not found: {artifact_dir}")
    platform_glob = _TARGET_WHEEL_GLOBS[target]
    wheels = sorted(
        {
            *artifact_dir.glob(platform_glob),
            *artifact_dir.glob("*none-any*.whl"),
        }
    )
    if not wheels:
        raise FileNotFoundError(f"No wheels matching {platform_glob} or *none-any*.whl in {artifact_dir}")
    return wheels


def test_workspace(repo_root: Path, wheel_dir_prefix: str, ws: str, target: str) -> None:
    """Install `ws`'s wheels for `target` into a temporary venv and run its pytest suite."""
    if not workspace_supported(ws, target):
        print(f"Skipping {ws}: no {target} wheels", flush=True)
        return

    artifact_dir = Path(f"{wheel_dir_prefix}{ws}")
    wheels = select_wheels(artifact_dir, target)

    print(f"::group::Testing {ws}", flush=True)
    try:
        with tempfile.TemporaryDirectory(prefix=f"venv-{ws}-") as tmp:
            venv_dir = Path(tmp) / "venv"
            subprocess.run([sys.executable, "-m", "venv", str(venv_dir)], check=True)
            venv_python = venv_dir / "bin" / "python"
            subprocess.run(
                [str(venv_python), "-m", "pip", "install", "pytest", *(str(w) for w in wheels)],
                check=True,
            )
            subprocess.run(
                [str(venv_python), "-m", "pytest", "tests/", "-v", "-p", "no:cacheprovider"],
                cwd=repo_root / "tests" / "e2e" / ws,
                check=True,
            )
    finally:
        print("::endgroup::", flush=True)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--wheel-dir-prefix",
        required=True,
        help="Path prefix concatenated with each workspace name to locate its wheels.",
    )
    parser.add_argument(
        "--target",
        choices=sorted(_TARGET_WHEEL_GLOBS),
        default=None,
        help="Target wheel platform (auto-detected from host if omitted).",
    )
    parser.add_argument("workspaces", nargs="+", help="e2e build_* workspace names to test.")
    args = parser.parse_args(argv)

    target = args.target or detect_target()
    repo_root = Path(__file__).resolve().parents[3]
    for ws in args.workspaces:
        test_workspace(repo_root, args.wheel_dir_prefix, ws, target)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
