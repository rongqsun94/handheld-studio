#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

root="$PWD"
source_dir="$root/.build/mgba-splitscreen-source"
build_dir="$root/.build/mgba-splitscreen-build"
arch="$(uname -m)"
revision=a8cb708e04be7d0ba8eabfd6b44349a43bc59607
upstream=https://github.com/Spuds0588/mgba-splitscreen.git
patch="$root/Scripts/patches/mgba-splitscreen-games.patch"
wireless_patch="$root/Scripts/patches/mgba-splitscreen-wireless.patch"
ereader_patch="$root/Scripts/patches/mgba-ereader.patch"
ereader_frontend="$root/Scripts/patches/mgba-ereader-splitscreen.patch"
rtc_tail_patch="$root/Scripts/patches/mgba-gba-rtc-tail.patch"
rtc_save_patch="$root/Scripts/patches/mgba-gba-rtc-save.patch"
rtc_frontend="$root/Scripts/patches/mgba-splitscreen-rtc.patch"
rfu_revision=cee6c249acd626c5b188bc91d042b345f6da0e5a
rfu_upstream="https://raw.githubusercontent.com/ATEMVEGETA/mGBA/$rfu_revision"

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
    printf 'Unexpected mGBA Splitscreen revision in %s\n' "$source_dir" >&2
    exit 1
fi
fetch_rfu_file() {
    local relative="$1" digest="$2" destination="$source_dir/$1"
    if [[ ! -f "$destination" ]]; then
        curl --fail --location --silent --show-error --retry 2 --proto '=https' \
            "$rfu_upstream/$relative" --output "$destination.part"
        printf '%s  %s\n' "$digest" "$destination.part" | shasum -a 256 -c -
        mv "$destination.part" "$destination"
    fi
    printf '%s  %s\n' "$digest" "$destination" | shasum -a 256 -c -
}

# The MPL-2.0 RFU driver uses the same GBA SIO interface as this core.
fetch_rfu_file src/gba/sio/rfu.c 58b00134d688c432eb50421071e5a3b913b833d2a809856480d753fc8d71f294
fetch_rfu_file include/mgba/internal/gba/sio/rfu.h fa097e6f943ff4d19952be73a58b43a6c1c44250d7081aae88afd8807ec9ac95
if ! git -C "$source_dir" apply --reverse --check "$ereader_patch" 2>/dev/null; then
    git -C "$source_dir" apply "$ereader_patch"
fi
if ! git -C "$source_dir" apply --reverse --check "$rtc_frontend" 2>/dev/null; then
    if ! git -C "$source_dir" apply --reverse --check "$ereader_frontend" 2>/dev/null; then
        if ! git -C "$source_dir" apply --reverse --check "$wireless_patch" 2>/dev/null; then
            if ! git -C "$source_dir" apply --reverse --check "$patch" 2>/dev/null; then
                git -C "$source_dir" apply "$patch"
            fi
            git -C "$source_dir" apply "$wireless_patch"
        fi
        git -C "$source_dir" apply "$ereader_frontend"
    fi
    git -C "$source_dir" apply "$rtc_frontend"
fi

# Reuse the same cartridge clock and desktop trailer implementation as single play.
rtc_shared_paths=(
    --include=include/mgba/internal/gba/cart/gpio.h
    --include=include/mgba/internal/gba/savedata.h
    --include=src/gba/cart/gpio.c
    --include=src/gba/savedata.c
)
if ! git -C "$source_dir" apply "${rtc_shared_paths[@]}" --reverse --check "$rtc_save_patch" 2>/dev/null; then
    if ! git -C "$source_dir" apply "${rtc_shared_paths[@]}" --reverse --check "$rtc_tail_patch" 2>/dev/null; then
        git -C "$source_dir" apply "${rtc_shared_paths[@]}" "$rtc_tail_patch"
    fi
    git -C "$source_dir" apply "${rtc_shared_paths[@]}" "$rtc_save_patch"
fi
cmake -S "$source_dir" -B "$build_dir" \
    -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_ARCHITECTURES="$arch" -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 \
    -DLIBMGBA_ONLY=ON -DBUILD_LIBRETRO_SPLITSCREEN=ON
cmake --build "$build_dir" --parallel "${HANDHELD_BUILD_JOBS:-6}" --target mgba_splitscreen_libretro
binary="$build_dir/mgba_splitscreen_libretro.dylib"
lipo -verify_arch "$arch" "$binary"
if ! strings "$binary" | grep -F '+rfu1+ereader1+gba-rtc-link1' >/dev/null ||
   ! nm -gU "$binary" | grep -F ' _retro_mgba_load_gba_link_rtc' >/dev/null ||
   ! nm -gU "$binary" | grep -F ' _retro_mgba_save_gba_link_rtc' >/dev/null; then
    printf 'mGBA Splitscreen build is missing linked GBA RTC trailer support.\n' >&2
    exit 1
fi
if [[ "${1:-}" == --stage ]]; then
    printf '%s\n' "$binary"
    exit 0
fi
mkdir -p "Cores/$arch"
install -m 755 "$binary" "Cores/$arch/mgba_splitscreen_libretro.dylib"
printf '%s\n' "$root/Cores/$arch/mgba_splitscreen_libretro.dylib"
