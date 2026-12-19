#!/usr/bin/env python3
"""Prepare an exact patched source tree from a pinned archive and verify later reuse."""

import argparse
import fcntl
import filecmp
import hashlib
import os
from pathlib import Path
import stat
import subprocess
import sys
import tempfile


def archive_digest(stream):
    digest = hashlib.sha256()
    for chunk in iter(lambda: stream.read(1024 * 1024), b""):
        digest.update(chunk)
    return digest.hexdigest()


def verify_tree(expected, cached, relative=Path()):
    expected_entries = {entry.name: entry for entry in expected.iterdir()}
    cached_entries = {entry.name: entry for entry in cached.iterdir()}
    for name in sorted(expected_entries.keys() | cached_entries.keys()):
        path = relative / name
        if name not in expected_entries:
            raise ValueError(f"Unexpected cached source entry: {path}")
        if name not in cached_entries:
            raise ValueError(f"Missing cached source entry: {path}")
        original = expected_entries[name]
        current = cached_entries[name]
        mode = original.lstat().st_mode
        if current.lstat().st_mode != mode:
            raise ValueError(f"Cached source type or permissions differ: {path}")
        if stat.S_ISDIR(mode):
            verify_tree(original, current, path)
        elif stat.S_ISLNK(mode):
            if os.readlink(original) != os.readlink(current):
                raise ValueError(f"Cached source link target differs: {path}")
        elif stat.S_ISREG(mode):
            if not filecmp.cmp(original, current, shallow=False):
                raise ValueError(f"Cached source contents differ: {path}")
        else:
            raise ValueError(f"Unsupported source entry: {path}")


def prepare(archive, expected_digest, source, strip_components, patches):
    with archive.open("rb", buffering=0) as archive_stream:
        if archive_digest(archive_stream) != expected_digest:
            raise ValueError(f"Source archive SHA-256 mismatch: {archive}")
        archive_stream.seek(0)
        source.parent.mkdir(parents=True, exist_ok=True)
        lock_path = source.parent / f".{source.name}.lock"
        with lock_path.open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            if source.is_symlink() or (source.exists() and not source.is_dir()):
                raise ValueError(f"Cached source path is not a regular directory: {source}")
            with tempfile.TemporaryDirectory(prefix=f".{source.name}-expected-", dir=source.parent) as scratch:
                expected = Path(scratch) / "tree"
                expected.mkdir()
                subprocess.run(("tar", "-xpf", "-", "--no-same-owner", "-C", expected,
                                "--strip-components", str(strip_components)), check=True, stdin=archive_stream)
                for patch in patches:
                    with patch.open("rb") as stream:
                        subprocess.run(("patch", "-F", "0", "-t", "-N", "-p1", "--no-backup-if-mismatch"),
                                       check=True, cwd=expected, stdin=stream)
                if source.exists():
                    verify_tree(expected, source)
                    print(f"Verified patched source cache: {source}")
                else:
                    expected.rename(source)
                    print(f"Prepared patched source cache: {source}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    prepare_command = commands.add_parser("prepare")
    prepare_command.add_argument("--archive", type=Path, required=True)
    prepare_command.add_argument("--archive-sha256", required=True)
    prepare_command.add_argument("--strip-components", type=int, default=0)
    prepare_command.add_argument("--source", type=Path, required=True)
    prepare_command.add_argument("--patch", type=Path, action="append", default=[])
    args = parser.parse_args()
    if args.strip_components < 0:
        parser.error("--strip-components must be nonnegative")
    os.umask(0o022)
    try:
        prepare(args.archive.absolute(), args.archive_sha256, args.source.absolute(), args.strip_components, args.patch)
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        print(f"{error}. Source cache was left untouched.", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
