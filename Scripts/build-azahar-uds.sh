#!/bin/bash
set -euo pipefail

project_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ "$(uname -m)" != arm64 ]]; then
    printf '%s\n' 'This Azahar UDS build has been tested on Apple Silicon.' >&2
    exit 1
fi

version=2127.1.1
archive_sha=ec69549178fe097c26f9a9146f57585ae0134e57f9f3d7ccb2309168d2d6659e
archive_url="https://github.com/azahar-emu/azahar/releases/download/$version/azahar-unified-source-$version.tar.xz"
cache_dir="$project_dir/.build/azahar-state-workers"
archive="$cache_dir/azahar-$version.tar.xz"
work_dir="$project_dir/.build/azahar-uds-fix"
patch_file="$project_dir/Scripts/patches/azahar-uds-appdata.patch"
source="$work_dir/source"
build_dir="$work_dir/qt"
output_dir="$work_dir/output"
output="$output_dir/Azahar UDS.app"

mkdir -p "$cache_dir" "$output_dir"
staging="$(mktemp -d "$work_dir/staging.XXXXXX")"
trap 'rm -rf -- "$staging"' EXIT

if [[ ! -f "$archive" ]]; then
    curl --fail --location --retry 2 "$archive_url" --output "$staging/source.tar.xz"
    printf '%s  %s\n' "$archive_sha" "$staging/source.tar.xz" | shasum -a 256 -c -
    install -m 644 "$staging/source.tar.xz" "$archive"
fi
printf '%s  %s\n' "$archive_sha" "$archive" | shasum -a 256 -c -

if [[ -d "$source" ]]; then
    patch --dry-run --silent --reverse --directory "$source" -p1 < "$patch_file"
else
    mkdir "$staging/source"
    tar -xf "$archive" -C "$staging/source" --strip-components 1
    patch --directory "$staging/source" -p1 < "$patch_file"
    mv "$staging/source" "$source"
fi

cmake -S "$source" -B "$build_dir" \
    -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 \
    '-DCMAKE_EXE_LINKER_FLAGS=-framework QuartzCore -framework AppKit -framework Foundation' \
    -DENABLE_QT=ON -DENABLE_QT_TRANSLATION=OFF -DENABLE_FFMPEG=OFF \
    -DENABLE_LIBRETRO=OFF -DENABLE_SDL2=OFF -DENABLE_TESTS=OFF -DENABLE_SCRIPTING=OFF \
    -DENABLE_ROOM=ON -DENABLE_ROOM_STANDALONE=OFF -DENABLE_VULKAN=OFF \
    -DENABLE_BUILTIN_KEYBLOB=OFF -DENABLE_DISCORD_RPC=OFF -DENABLE_LTO=OFF
cmake --build "$build_dir" --target bundle --parallel "${AZAHAR_BUILD_JOBS:-8}"

# Azahar's bundle target runs macdeployqt and signs the local application.
candidate="$staging/Azahar UDS.app"
ditto "$build_dir/bundle/azahar.app" "$candidate"
lipo -verify_arch arm64 "$candidate/Contents/MacOS/azahar"
codesign --verify --deep --strict "$candidate"
if [[ -e "$output" ]]; then
    mv "$output" "$staging/previous.app"
fi
if ! mv "$candidate" "$output"; then
    if [[ -e "$staging/previous.app" ]]; then
        mv "$staging/previous.app" "$output"
    fi
    exit 1
fi
printf '%s\n' "$output"
