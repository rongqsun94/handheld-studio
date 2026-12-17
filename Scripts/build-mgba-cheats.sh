#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

root="$PWD"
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
if [[ "$(git -C "$source_dir" rev-parse HEAD)" != "$revision" ]]; then
    printf 'Unexpected mGBA revision in %s\n' "$source_dir" >&2
    exit 1
fi
patch_dir="$root/Scripts/patches"
patches=(
    "$patch_dir/mgba-cheat-reset.patch"
    "$patch_dir/mgba-mbc3-rtc.patch"
    "$patch_dir/mgba-gba-rtc-tail.patch"
    "$patch_dir/mgba-gba-rtc-save.patch"
    "$patch_dir/mgba-mbc3-carry.patch"
)
# Each patch extends the preceding version marker. Resume after the latest one applied.
first_pending=0
for ((index = ${#patches[@]} - 1; index >= 0; --index)); do
    if git -C "$source_dir" apply --reverse --check "${patches[index]}" 2>/dev/null; then
        first_pending=$((index + 1))
        break
    fi
done
for ((index = first_pending; index < ${#patches[@]}; ++index)); do
    git -C "$source_dir" apply "${patches[index]}"
done

cmake -S "$source_dir" -B "$build_dir" \
    -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_ARCHITECTURES="$architecture" \
    -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 -DLIBMGBA_ONLY=ON -DBUILD_LIBRETRO=ON
cmake --build "$build_dir" --parallel "${HANDHELD_BUILD_JOBS:-6}" --target mgba_libretro
candidate="$build_dir/mgba_libretro.dylib"
lipo -verify_arch "$architecture" "$candidate"
if ! strings "$candidate" | grep -F '+cheat-reset1+rtc1+gba-rtc-tail2+mbc3-carry1' >/dev/null ||
   ! nm -gU "$candidate" | grep -F ' _retro_mgba_load_gba_rtc' >/dev/null ||
   ! nm -gU "$candidate" | grep -F ' _retro_mgba_save_gba_rtc' >/dev/null; then
    printf 'mGBA build is missing the expected cartridge clock patches.\n' >&2
    exit 1
fi
if [[ "${1:-}" == --stage ]]; then
    printf '%s\n' "$candidate"
    exit 0
fi
mkdir -p "Cores/$architecture"
destination="Cores/$architecture/mgba_cheats_libretro.dylib"
install -m 755 "$candidate" "$destination"
printf '%s\n' "$root/$destination"
