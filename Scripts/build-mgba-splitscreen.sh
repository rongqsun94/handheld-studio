#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

root="$PWD"
source "$root/Scripts/patched-accessory-source.sh"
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
manifest_patch="$root/Scripts/patches/mgba-splitscreen-native-manifest.patch"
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
# The MPL-2.0 RFU driver uses the same GBA SIO interface as this core.
rfu_paths=(src/gba/sio/rfu.c include/mgba/internal/gba/sio/rfu.h)
rfu_digests=(
    58b00134d688c432eb50421071e5a3b913b833d2a809856480d753fc8d71f294
    fa097e6f943ff4d19952be73a58b43a6c1c44250d7081aae88afd8807ec9ac95
)
for index in "${!rfu_paths[@]}"; do
    verify_accessory_cache_file "$source_dir/${rfu_paths[index]}" "${rfu_digests[index]}"
done

# Reuse the same cartridge clock and desktop trailer implementation as single play.
rtc_shared_paths=(
    --include=include/mgba/internal/gba/cart/gpio.h
    --include=include/mgba/internal/gba/savedata.h
    --include=src/gba/cart/gpio.c
    --include=src/gba/savedata.c
)
apply_splitscreen_patch() {
    case "$2" in
        "$rtc_tail_patch"|"$rtc_save_patch") git -C "$1" apply "${@:3}" "${rtc_shared_paths[@]}" "$2" ;;
        *) apply_git_source_patch "$@" ;;
    esac
}
prepare_patched_accessory_source "$source_dir" "$revision" apply_splitscreen_patch "${rfu_paths[@]}" -- \
    "$ereader_patch" "$patch" "$wireless_patch" "$ereader_frontend" "$rtc_frontend" "$manifest_patch" \
    "$rtc_tail_patch" "$rtc_save_patch"

fetch_rfu_file() (
    local relative=$1 digest=$2 destination="$source_dir/$1" download
    if [[ -e "$destination" || -L "$destination" ]]; then
        verify_accessory_cache_file "$destination" "$digest"
        return
    fi
    download="$(mktemp "$root/.build/mgba-rfu.XXXXXX")"
    trap 'rm -- "$download"' EXIT
    curl --fail --location --silent --show-error --retry 2 --proto '=https' \
        "$rfu_upstream/$relative" --output "$download"
    verify_accessory_cache_file "$download" "$digest"
    chmod 644 "$download"
    mv "$download" "$destination"
    trap - EXIT
)
for index in "${!rfu_paths[@]}"; do
    fetch_rfu_file "${rfu_paths[index]}" "${rfu_digests[index]}"
done

cmake -S "$source_dir" -B "$build_dir" \
    -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_ARCHITECTURES="$arch" -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 \
    -DHANDHELD_STUDIO_SPLITSCREEN_MANIFEST_SOURCE="$root/Scripts/native-core-manifests/mgba-splitscreen.c" \
    -DLIBMGBA_ONLY=ON -DBUILD_LIBRETRO_SPLITSCREEN=ON
cmake --build "$build_dir" --parallel "${HANDHELD_BUILD_JOBS:-6}" --target mgba_splitscreen_libretro
binary="$build_dir/mgba_splitscreen_libretro.dylib"
lipo -verify_arch "$arch" "$binary"
python3 "$root/Scripts/core-provenance.py" verify-native-manifests --core mgba_splitscreen --library "$binary"
if [[ "${1:-}" == --stage ]]; then
    printf '%s\n' "$binary"
    exit 0
fi
mkdir -p "Cores/$arch"
install -m 755 "$binary" "Cores/$arch/mgba_splitscreen_libretro.dylib"
printf '%s\n' "$root/Cores/$arch/mgba_splitscreen_libretro.dylib"
