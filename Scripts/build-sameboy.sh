#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

root="$PWD"
source "$root/Scripts/patched-accessory-source.sh"
arch="$(uname -m)"
source_dir="$root/.build/sameboy-source"
revision=ea667ad79aa28409f034b1fd6da7304e1844750d
rgbds_dir="$root/.build/rgbds-v1.0.4"
rgbds_archive="$rgbds_dir/rgbds-macos.zip"
rgbds_digest=62d1669bbe3b2bf2cfc2e72076d3c8c00fc023a9cc15d458f0c723bd9d0312c4
if [[ $# -gt 1 || ( $# -eq 1 && "$1" != --prepare-rgbds ) ]]; then
    printf 'Usage: %s [--prepare-rgbds]\n' "$0" >&2
    exit 2
fi

mkdir -p "$rgbds_dir"
if [[ ! -f "$rgbds_archive" ]]; then
    curl --fail --location --silent --show-error --retry 2 \
        https://github.com/gbdev/rgbds/releases/download/v1.0.4/rgbds-macos.zip \
        --output "$rgbds_archive.part"
    mv "$rgbds_archive.part" "$rgbds_archive"
fi
printf '%s  %s\n' "$rgbds_digest" "$rgbds_archive" | shasum -a 256 -c -
unzip -oq "$rgbds_archive" rgbasm rgblink rgbgfx rgbfix -d "$rgbds_dir"
if [[ $# -eq 1 ]]; then exit 0; fi

if [[ ! -d "$source_dir/.git" ]]; then
    git clone --depth 1 --branch v1.0.5 https://github.com/LIJI32/SameBoy.git "$source_dir"
fi
if [[ -L "$source_dir/build" || ( -e "$source_dir/build" && ! -d "$source_dir/build" ) ]]; then
    printf 'Unexpected SameBoy output path: %s/build\n' "$source_dir" >&2
    exit 1
fi
manifest_headers="$root/Sources/RetroBridge/include"
manifest_files=(
    "$manifest_headers/StudioCoreManifest.h"
    "$manifest_headers/StudioCoreAccessoryCapabilities.h"
    "$root/Scripts/native-core-manifests/sameboy.c"
)
manifest_paths=(libretro/StudioCoreManifest.h libretro/StudioCoreAccessoryCapabilities.h libretro/studio_core_manifest.c)
for index in "${!manifest_files[@]}"; do
    digest="$(shasum -a 256 < "${manifest_files[index]}")"
    verify_accessory_cache_file "$source_dir/${manifest_paths[index]}" "${digest%% *}"
done
prepare_patched_accessory_source "$source_dir" "$revision" apply_git_source_patch build "${manifest_paths[@]}" -- \
    "$root/Scripts/patches/sameboy-link-infrared.patch" \
    "$root/Scripts/patches/sameboy-game-boy-printer.patch" \
    "$root/Scripts/patches/sameboy-native-manifest.patch"
for index in "${!manifest_files[@]}"; do
    destination="$source_dir/${manifest_paths[index]}"
    if [[ ! -e "$destination" ]]; then install -m 644 "${manifest_files[index]}" "$destination"; fi
done

make_flags=(
    -C "$source_dir" -j "${HANDHELD_BUILD_JOBS:-6}"
    RGBASM="$rgbds_dir/rgbasm" RGBLINK="$rgbds_dir/rgblink" RGBGFX="$rgbds_dir/rgbgfx"
)
MACOSX_DEPLOYMENT_TARGET=14.0 make "${make_flags[@]}" bootroms
MACOSX_DEPLOYMENT_TARGET=14.0 make "${make_flags[@]}" HANDHELD_STUDIO_MANIFEST=1 libretro
binary="$source_dir/build/bin/sameboy_libretro.dylib"
lipo -verify_arch "$arch" "$binary"
python3 "$root/Scripts/core-provenance.py" verify-native-manifests --core sameboy --library "$binary"
mkdir -p "Cores/$arch"
if ! cmp -s "$binary" "Cores/$arch/sameboy_libretro.dylib"; then
    install -m 755 "$binary" "Cores/$arch/sameboy_libretro.dylib"
fi
printf '%s\n' "$root/Cores/$arch/sameboy_libretro.dylib"
