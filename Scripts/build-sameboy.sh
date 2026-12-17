#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

root="$PWD"
arch="$(uname -m)"
source_dir="$root/.build/sameboy-source"
revision=ea667ad79aa28409f034b1fd6da7304e1844750d
rgbds_dir="$root/.build/rgbds-v1.0.4"
rgbds_archive="$rgbds_dir/rgbds-macos.zip"
rgbds_digest=62d1669bbe3b2bf2cfc2e72076d3c8c00fc023a9cc15d458f0c723bd9d0312c4

if [[ ! -d "$source_dir/.git" ]]; then
    git clone --depth 1 --branch v1.0.5 https://github.com/LIJI32/SameBoy.git "$source_dir"
fi
if [[ "$(git -C "$source_dir" rev-parse HEAD)" != "$revision" ]]; then
    printf 'Unexpected SameBoy revision in %s\n' "$source_dir" >&2
    exit 1
fi
infrared_patch="$root/Scripts/patches/sameboy-link-infrared.patch"
printer_patch="$root/Scripts/patches/sameboy-game-boy-printer.patch"
if ! git -C "$source_dir" apply --reverse --check "$printer_patch"; then
    if ! git -C "$source_dir" apply --reverse --check "$infrared_patch"; then
        git -C "$source_dir" apply "$infrared_patch"
    fi
    git -C "$source_dir" apply "$printer_patch"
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

make_flags=(
    -C "$source_dir" -j "${HANDHELD_BUILD_JOBS:-6}"
    RGBASM="$rgbds_dir/rgbasm" RGBLINK="$rgbds_dir/rgblink" RGBGFX="$rgbds_dir/rgbgfx"
)
MACOSX_DEPLOYMENT_TARGET=14.0 make "${make_flags[@]}" bootroms
MACOSX_DEPLOYMENT_TARGET=14.0 make "${make_flags[@]}" libretro
binary="$source_dir/build/bin/sameboy_libretro.dylib"
lipo -verify_arch "$arch" "$binary"
if ! strings "$binary" | grep -F '+link-ir1+printer1' >/dev/null; then
    printf 'SameBoy build is missing the infrared-only or Game Boy Printer mode.\n' >&2
    exit 1
fi
mkdir -p "Cores/$arch"
install -m 755 "$binary" "Cores/$arch/sameboy_libretro.dylib"
printf '%s\n' "$root/Cores/$arch/sameboy_libretro.dylib"
