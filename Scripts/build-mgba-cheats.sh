#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

root="$PWD"
source "$root/Scripts/patched-git-source.sh"
source_dir="$root/.build/mgba-cheats-source"
build_dir="$root/.build/mgba-cheats-build"
architecture="$(uname -m)"
revision=0756cfb071bf1031b60777cfa02efa360a015c32
upstream=https://github.com/libretro/mgba.git

if [[ $# -gt 1 || ( $# -eq 1 && "$1" != --stage ) ]]; then
    printf 'Usage: %s [--stage]\n' "$0" >&2
    exit 2
fi

if [[ ! -d "$source_dir/.git" ]]; then
    git init --quiet "$source_dir"
fi
if ! git -C "$source_dir" rev-parse --verify HEAD >/dev/null 2>&1; then
    git -C "$source_dir" fetch --depth 1 "$upstream" "$revision"
    git -C "$source_dir" checkout --quiet --detach FETCH_HEAD
fi
patch_dir="$root/Scripts/patches"
patches=(
    "$patch_dir/mgba-cheat-reset.patch"
    "$patch_dir/mgba-mbc3-rtc.patch"
    "$patch_dir/mgba-gba-rtc-tail.patch"
    "$patch_dir/mgba-gba-rtc-save.patch"
    "$patch_dir/mgba-mbc3-carry.patch"
    "$patch_dir/mgba-enhanced-ereader.patch"
    "$patch_dir/mgba-ereader.patch"
    "$patch_dir/mgba-native-manifest.patch"
)
prepare_patched_git_source "$source_dir" "$revision" apply_git_source_patch "${patches[@]}"

cmake -S "$source_dir" -B "$build_dir" \
    -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_ARCHITECTURES="$architecture" \
    -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 -DLIBMGBA_ONLY=ON -DBUILD_LIBRETRO=ON \
    -DHANDHELD_STUDIO_CORE_MANIFEST_SOURCE="$root/Scripts/native-core-manifests/mgba-cheats.c"
cmake --build "$build_dir" --parallel "${HANDHELD_BUILD_JOBS:-6}" --target mgba_libretro
candidate="$build_dir/mgba_libretro.dylib"
lipo -verify_arch "$architecture" "$candidate"
exports="$(nm -gUj "$candidate")"
if ! grep -qxF '_retro_mgba_load_gba_rtc' <<< "$exports" ||
   ! grep -qxF '_retro_mgba_save_gba_rtc' <<< "$exports"; then
    printf 'mGBA build is missing the expected cartridge clock exports.\n' >&2
    exit 1
fi
python3 "$root/Scripts/core-provenance.py" verify-native-manifests --core mgba_cheats --library "$candidate"
if [[ "${1:-}" == --stage ]]; then
    printf '%s\n' "$candidate"
    exit 0
fi
mkdir -p "Cores/$architecture"
destination="Cores/$architecture/mgba_cheats_libretro.dylib"
install -m 755 "$candidate" "$destination"
printf '%s\n' "$root/$destination"
