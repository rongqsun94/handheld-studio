#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ "$(uname -s)" != Darwin || "$(uname -m)" != arm64 ]]; then
    printf '%s\n' 'The Azahar 2126.2 compatibility bundle requires Apple Silicon macOS.' >&2
    exit 1
fi

version=2126.2
name="azahar-macos-arm64-$version"
cache=.build/azahar-legacy
archive="$cache/$name.zip"
archive_url="https://github.com/azahar-emu/azahar/releases/download/$version/$name.zip"
# Published by the GitHub release API for asset 623252629.
archive_sha=c24dec2bd5111b7d79513d686c5aece6612cdbf9737b2e6ea99cfc426f1d4aef
executable_sha=7095473e809d40b3bfd92e1b77da14319539412a2cc65dda624cd99e8ed842dc
destination="dist/Engines/Azahar $version.app"

verify_bundle() {
    local bundle="$1"
    local executable="$bundle/Contents/MacOS/azahar"
    [[ ! -L "$bundle" ]] || return 1
    lipo -verify_arch arm64 "$executable" || return 1
    printf '%s  %s\n' "$executable_sha" "$executable" | shasum -a 256 -c - >&2 || return 1
    codesign --verify --deep --strict "$bundle"
}

if [[ -e "$destination" || -L "$destination" ]]; then
    if ! verify_bundle "$destination"; then
        printf 'Existing bundle at %s failed verification.\n' "$destination" >&2
        exit 1
    fi
    printf '%s/%s\n' "$PWD" "$destination"
    exit 0
fi

download=
staging=
cleanup() {
    if [[ -n "$download" ]]; then rm -f -- "$download"; fi
    if [[ -n "$staging" ]]; then rm -rf -- "$staging"; fi
}
trap cleanup EXIT

mkdir -p "$cache" dist/Engines
if [[ ! -f "$archive" ]]; then
    download="$(mktemp "$cache/download.XXXXXX")"
    curl --fail --location --silent --show-error --retry 2 "$archive_url" --output "$download"
    printf '%s  %s\n' "$archive_sha" "$download" | shasum -a 256 -c - >&2
    mv -- "$download" "$archive"
    download=
fi
printf '%s  %s\n' "$archive_sha" "$archive" | shasum -a 256 -c - >&2

staging="$(mktemp -d dist/Engines/.azahar-compatibility.XXXXXX)"
ditto -x -k "$archive" "$staging"
candidate="$staging/$name/Azahar.app"

# The ZIP flattened Qt framework links. Only replace verified, identical duplicates.
python3 - "$candidate" <<'PY'
import hashlib
from pathlib import Path
import shutil
import sys


def content_map(directory):
    entries = {}
    for path in directory.rglob("*"):
        relative = path.relative_to(directory)
        if path.is_symlink():
            raise SystemExit(f"Unexpected link in unpacked framework: {path}")
        if path.is_dir():
            entries[relative] = None
        elif path.is_file():
            entries[relative] = hashlib.sha256(path.read_bytes()).digest()
        else:
            raise SystemExit(f"Unexpected entry in unpacked framework: {path}")
    return entries


def restore_link(duplicate, original, target):
    if duplicate.is_symlink() or original.is_symlink():
        raise SystemExit(f"Unexpected link in unpacked framework: {duplicate}")
    if duplicate.is_dir() and original.is_dir() and content_map(duplicate) == content_map(original):
        shutil.rmtree(duplicate)
    elif duplicate.is_file() and original.is_file() and duplicate.read_bytes() == original.read_bytes():
        duplicate.unlink()
    else:
        raise SystemExit(f"Framework duplicate differs from its original: {duplicate}")
    duplicate.symlink_to(target, target_is_directory=original.is_dir())


root = Path(sys.argv[1]) / "Contents/Frameworks"
names = ("Concurrent", "Core", "DBus", "Gui", "Multimedia", "Network", "Svg", "Widgets")
for component in names:
    name = "Qt" + component
    framework = root / f"{name}.framework"
    version = framework / "Versions/A"
    restore_link(framework / "Versions/Current", version, "A")
    restore_link(framework / "Resources", version / "Resources", "Versions/Current/Resources")
    restore_link(framework / name, version / name, f"Versions/Current/{name}")
PY

verify_bundle "$candidate"

# Keep the verified app intact and refuse to replace a concurrently installed bundle.
python3 - "$candidate" "$destination" <<'PY'
import ctypes
import os
import sys

rename = ctypes.CDLL(None, use_errno=True).renamex_np
rename.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint]
rename.restype = ctypes.c_int
rename_exclusive = 4  # Darwin RENAME_EXCL
if rename(os.fsencode(sys.argv[1]), os.fsencode(sys.argv[2]), rename_exclusive) != 0:
    raise SystemExit(f"Could not install {sys.argv[2]}: {os.strerror(ctypes.get_errno())}")
PY

printf '%s/%s\n' "$PWD" "$destination"
