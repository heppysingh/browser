#!/usr/bin/env python3
"""Unpack an AERA browser runtime.xz archive back into a staged directory.

Inverse of pack.py: validates the AERAWEB1 stream, path safety and padding,
restores regular files with their recorded permissions, and recreates internal
symlinks for mode-0 alias entries.
"""
import argparse
import hashlib
import os
from pathlib import Path
import struct
import subprocess


def safe_path(path):
    return (
        path
        and len(path.encode("utf-8")) < 240
        and all(part not in ("", ".", "..") for part in path.split("/"))
        and not path.startswith("/")
    )


class StreamReader:
    def __init__(self, stream):
        self.stream = stream
        self.pos = 0
        self.digest = hashlib.sha256()

    def read_exact(self, size):
        chunks = []
        remaining = size
        while remaining > 0:
            block = self.stream.read(remaining)
            if not block:
                raise EOFError(f"Unexpected EOF after {self.pos} bytes")
            self.digest.update(block)
            chunks.append(block)
            self.pos += len(block)
            remaining -= len(block)
        return b"".join(chunks)


def unpack(archive, output):
    output = output.resolve()
    output.mkdir(parents=True, exist_ok=True)
    if any(output.iterdir()):
        raise ValueError(f"Output directory is not empty: {output}")

    proc = subprocess.Popen(
        ["xz", "-dc", str(archive)],
        stdout=subprocess.PIPE,
    )
    assert proc.stdout is not None
    reader = StreamReader(proc.stdout)
    symlinks = []
    try:
        header = reader.read_exact(12)
        if header[:8] != b"AERAWEB1":
            raise ValueError("Invalid AERA runtime header")
        (member_count,) = struct.unpack("<I", header[8:12])
        if member_count == 0 or member_count > 4096:
            raise ValueError(f"Invalid member count: {member_count}")

        for _ in range(member_count):
            name_len, mode, data_len = struct.unpack("<HHQ", reader.read_exact(12))
            name = reader.read_exact(name_len).decode("utf-8")
            if not safe_path(name):
                raise ValueError(f"Unsafe path in runtime archive: {name}")
            pad = (-reader.pos) % 4
            if pad:
                zeros = reader.read_exact(pad)
                if zeros != b"\0" * pad:
                    raise ValueError(f"Non-zero alignment padding before {name}")
            if data_len > 100 * 1024 * 1024:
                raise ValueError(f"Oversize member: {name}")
            data = reader.read_exact(data_len)
            dest = output / name
            dest.parent.mkdir(parents=True, exist_ok=True)
            if mode == 0:
                target_rel = data.decode("utf-8")
                if not safe_path(target_rel):
                    raise ValueError(f"Unsafe symlink target for {name}: {target_rel}")
                symlinks.append((dest, output / target_rel))
            elif mode in (0o644, 0o755):
                dest.write_bytes(data)
                os.chmod(dest, mode)
            else:
                raise ValueError(f"Unsupported mode {oct(mode)} for {name}")

        if proc.stdout.read(1):
            raise ValueError("Trailing bytes after final runtime member")
    finally:
        proc.stdout.close()
        rc = proc.wait()
        if rc != 0:
            raise RuntimeError(f"xz decompression failed with exit code {rc}")

    for link_path, target_path in symlinks:
        if not target_path.exists():
            raise ValueError(f"Dangling symlink target: {link_path} -> {target_path}")
        rel = os.path.relpath(target_path, link_path.parent)
        os.symlink(rel, link_path)

    print(
        f"Unpacked {member_count} members ({reader.pos} expanded bytes, "
        f"sha256={reader.digest.hexdigest()}) into {output}"
    )


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path, help="Path to runtime.xz")
    parser.add_argument("output", type=Path, help="Empty directory to extract into")
    args = parser.parse_args()
    unpack(args.archive.resolve(strict=True), args.output)
