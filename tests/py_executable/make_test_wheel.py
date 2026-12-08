"""Builds a minimal valid PEP 427 wheel archive for tests."""

from __future__ import annotations

import argparse
import base64
import hashlib
import json
import zipfile
from pathlib import Path


def _record_entry(arcname: str, data: bytes) -> str:
    digest = base64.urlsafe_b64encode(hashlib.sha256(data).digest()).rstrip(b"=").decode("ascii")
    return f"{arcname},sha256={digest},{len(data)}"


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--name", required=True)
    parser.add_argument("--version", required=True)
    parser.add_argument("--files-json", required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()

    norm_name = args.name.replace("-", "_")
    dist_info = f"{norm_name}-{args.version}.dist-info"
    files_map: dict[str, str] = json.loads(args.files_json)

    metadata = f"Metadata-Version: 2.1\nName: {args.name}\nVersion: {args.version}\n".encode("utf-8")
    wheel_meta = ("Wheel-Version: 1.0\nGenerator: test\nRoot-Is-Purelib: true\nTag: py3-none-any\n").encode("utf-8")

    entries: list[tuple[str, bytes]] = []
    for rel_path in sorted(files_map):
        entries.append((rel_path, files_map[rel_path].encode("utf-8")))
    entries.append((f"{dist_info}/METADATA", metadata))
    entries.append((f"{dist_info}/WHEEL", wheel_meta))

    record_lines = [_record_entry(arc, data) for arc, data in entries]
    record_lines.append(f"{dist_info}/RECORD,,")
    record_bytes = ("\n".join(record_lines) + "\n").encode("utf-8")

    args.output.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(args.output, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        for arc, data in entries:
            zf.writestr(arc, data)
        zf.writestr(f"{dist_info}/RECORD", record_bytes)


if __name__ == "__main__":
    main()
