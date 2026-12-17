#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

root="$PWD"
source_dir="$root/.build/mgba-ereader-source"
build_dir="$root/.build/mgba-ereader-build"
architecture="$(uname -m)"
revision=0756cfb071bf1031b60777cfa02efa360a015c32
upstream=https://github.com/libretro/mgba.git
cheats="$root/Scripts/patches/mgba-cheat-reset.patch"
scanner="$root/Scripts/patches/mgba-ereader.patch"
frontend="$root/Scripts/patches/mgba-ereader-libretro.patch"

if [[ ! -d "$source_dir/.git" ]]; then
    git init --quiet "$source_dir"
fi
if ! git -C "$source_dir" rev-parse --verify HEAD >/dev/null 2>&1; then
    git -C "$source_dir" fetch --depth 1 "$upstream" "$revision"
    git -C "$source_dir" checkout --quiet --detach FETCH_HEAD
fi
if [[ "$(git -C "$source_dir" rev-parse HEAD)" != "$revision" ]]; then
    printf 'Unexpected mGBA revision in %s\n' "$source_dir" >&2
    exit 1
fi
if ! git -C "$source_dir" apply --reverse --check "$scanner" 2>/dev/null; then
    git -C "$source_dir" apply "$scanner"
fi
if ! git -C "$source_dir" apply --reverse --check "$frontend" 2>/dev/null; then
    if ! git -C "$source_dir" apply --reverse --check "$cheats" 2>/dev/null; then
        git -C "$source_dir" apply "$cheats"
    fi
    git -C "$source_dir" apply "$frontend"
fi

cmake -S "$source_dir" -B "$build_dir" \
    -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_ARCHITECTURES="$architecture" \
    -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 -DLIBMGBA_ONLY=ON -DBUILD_LIBRETRO=ON
cmake --build "$build_dir" --parallel "${HANDHELD_BUILD_JOBS:-6}" --target mgba_libretro
candidate="$build_dir/mgba_libretro.dylib"
lipo -verify_arch "$architecture" "$candidate"
mkdir -p "Cores/$architecture"
destination="Cores/$architecture/mgba_ereader_libretro.dylib"
install -m 755 "$candidate" "$destination"
printf '%s\n' "$root/$destination"
