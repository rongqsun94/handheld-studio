#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

root="$PWD"
arch="$(uname -m)"
source_dir="$root/.build/melonds-infrared-source"
build_dir="$root/.build/melonds-infrared-build"
engine_dir="$build_dir/_deps/melonds-src"
frontend_revision=f394adbacb5722ee97c1b37c8064da9a25818310
engine_revision=16f127dbb587a73371827ce79689c5d237c4b59b
engine_patch="$root/Scripts/patches/melonds-infrared.patch"
frontend_patch="$root/Scripts/patches/melonds-link-polling.patch"
menu_patch="$root/Scripts/patches/melonds-ds-menu.patch"
clock_patch="$root/Scripts/patches/melonds-host-clock.patch"
secure_area_patch="$root/Scripts/patches/melonds-secure-area.patch"
secure_area_engine_patch="$root/Scripts/patches/melonds-secure-area-engine.patch"
gpu_brightness_patch="$root/Scripts/patches/melonds-gpu-brightness-reset.patch"
manifest_patch="$root/Scripts/patches/melonds-native-manifest.patch"
manifest_markers="$root/Scripts/patches/melonds-infrared-manifest-markers.patch"
output_dir="$root/Cores/$arch"
if [[ $# -eq 2 && "$1" == --stage && -n "$2" ]]; then
    output_dir="$2"
    shift 2
fi
if [[ $# -ne 0 ]]; then
    printf 'Usage: %s [--stage DIRECTORY]\n' "$0" >&2
    exit 2
fi

if [[ ! -d "$source_dir/.git" ]]; then
    git clone --depth 1 --branch v1.4.0 https://github.com/JesseTG/melonds-ds.git "$source_dir"
fi
if [[ "$(git -C "$source_dir" rev-parse HEAD)" != "$frontend_revision" ]]; then
    printf 'Unexpected melonDS DS revision in %s\n' "$source_dir" >&2
    exit 1
fi
if ! git -C "$source_dir" apply --reverse --check "$manifest_markers" 2>/dev/null; then
    if ! git -C "$source_dir" apply --reverse --check "$frontend_patch" 2>/dev/null; then
        git -C "$source_dir" apply "$frontend_patch"
    fi
    if ! git -C "$source_dir" apply --reverse --check "$menu_patch" 2>/dev/null; then
        git -C "$source_dir" apply "$menu_patch"
    fi
    git -C "$source_dir" apply "$manifest_markers"
fi
if ! git -C "$source_dir" apply --reverse --check "$manifest_patch" 2>/dev/null; then
    git -C "$source_dir" apply "$manifest_patch"
fi
if ! git -C "$source_dir" apply --reverse --check "$clock_patch" 2>/dev/null; then
    git -C "$source_dir" apply "$clock_patch"
fi
if ! git -C "$source_dir" apply --reverse --check "$secure_area_patch" 2>/dev/null; then
    git -C "$source_dir" apply "$secure_area_patch"
fi

if [[ ! -d "$engine_dir/.git" ]]; then
    git init --quiet "$engine_dir"
fi
if ! git -C "$engine_dir" rev-parse --verify HEAD >/dev/null 2>&1; then
    git -C "$engine_dir" fetch --depth 1 https://github.com/JesseTG/melonDS.git "$engine_revision"
    git -C "$engine_dir" checkout --quiet --detach FETCH_HEAD
fi
if [[ "$(git -C "$engine_dir" rev-parse HEAD)" != "$engine_revision" ]]; then
    printf 'Unexpected melonDS engine revision in %s\n' "$engine_dir" >&2
    exit 1
fi
if ! git -C "$engine_dir" apply --reverse --check "$engine_patch"; then
    git -C "$engine_dir" apply "$engine_patch"
fi
if ! git -C "$engine_dir" apply --reverse --check "$secure_area_engine_patch" 2>/dev/null; then
    git -C "$engine_dir" apply "$secure_area_engine_patch"
fi
if ! git -C "$engine_dir" apply --reverse --check "$gpu_brightness_patch" 2>/dev/null; then
    git -C "$engine_dir" apply "$gpu_brightness_patch"
fi

python3 "$root/Scripts/core-provenance.py" pin-melonds-support "$build_dir/_deps"

cmake -S "$source_dir" -B "$build_dir" \
    -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_ARCHITECTURES="$arch" -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 \
    -DHANDHELD_STUDIO_CORE_MANIFEST_SOURCE="$root/Scripts/native-core-manifests/melonds-infrared.c" \
    -DFETCHCONTENT_FULLY_DISCONNECTED=ON -DFETCHCONTENT_SOURCE_DIR_MELONDS="$engine_dir" -DMELONDS_REPOSITORY_TAG="$engine_revision" \
    -DENABLE_OPENGL=OFF -DENABLE_JIT=OFF -DBUILD_AS_SHARED_LIBRARY=ON
cmake --build "$build_dir" --parallel "${HANDHELD_BUILD_JOBS:-6}" --target melondsds_libretro
binary="$build_dir/src/libretro/melondsds_libretro.dylib"
lipo -verify_arch "$arch" "$binary"
python3 "$root/Scripts/core-provenance.py" verify-native-manifests --core melondsds_infrared --library "$binary"
python3 "$root/Tests/ds-encrypted-boot-behavior.py" --infrared-core "$binary"
mkdir -p "$output_dir"
install -m 755 "$binary" "$output_dir/melondsds_infrared_libretro.dylib"
printf '%s\n' "$output_dir/melondsds_infrared_libretro.dylib"
