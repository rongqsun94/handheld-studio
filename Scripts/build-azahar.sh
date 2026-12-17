#!/bin/bash
set -euo pipefail

project_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
arch="$(uname -m)"
if [[ "$arch" != arm64 ]]; then
    printf 'This Azahar build has been tested on Apple Silicon.\n' >&2
    exit 1
fi

mode=""
if [[ "${1:-}" == --vulkan || "${1:-}" == --local-room ]]; then
    mode="$1"
    shift
fi
output_dir="$project_dir/Cores/$arch"
if [[ $# -eq 2 && "$1" == --stage && -n "$2" ]]; then
    output_dir="$2"
    shift 2
fi
if [[ $# -ne 0 ]]; then
    printf 'Usage: %s [--local-room|--vulkan] [--stage DIRECTORY]\n' "$0" >&2
    exit 2
fi

enable_vulkan=OFF
case "$mode" in
    ""|--vulkan)
        patches=("$project_dir/Scripts/patches/azahar-state-workers.patch"
                 "$project_dir/Scripts/patches/azahar-save-roots.patch"
                 "$project_dir/Scripts/patches/azahar-still-camera.patch"
                 "$project_dir/Scripts/patches/azahar-software-stereo.patch")
        output_name=azahar_states_libretro.dylib
        target=citra_libretro
        build_name=azahar_libretro.dylib
        build_flags=(-DENABLE_LIBRETRO=ON)
        if [[ "$mode" == --vulkan ]]; then
            patches+=("$project_dir/Scripts/patches/azahar-libretro-vulkan.patch"
                      "$project_dir/Scripts/patches/azahar-texture-decode.patch")
            enable_vulkan=ON
            output_name=azahar_vulkan_libretro.dylib
        fi
        patches+=("$project_dir/Scripts/patches/azahar-libretro-cheats.patch"
                  "$project_dir/Scripts/patches/azahar-libretro-motion.patch"
                  "$project_dir/Scripts/patches/azahar-state-stream.patch"
                  "$project_dir/Scripts/patches/azahar-host-clock.patch"
                  "$project_dir/Scripts/patches/azahar-compression-state-rebind.patch")
        ;;
    --local-room)
        patches=("$project_dir/Scripts/patches/azahar-local-room.patch")
        output_name=azahar-local-room
        target=citra_room_standalone
        build_name=azahar-room
        build_flags=(-DENABLE_LIBRETRO=OFF -DENABLE_ROOM=ON -DENABLE_ROOM_STANDALONE=ON
                     -DENABLE_WEB_SERVICE=OFF -DENABLE_OPENAL=OFF -DENABLE_CUBEB=OFF -DENABLE_LIBUSB=OFF)
        ;;
esac

version=2127.1.1
archive_sha=ec69549178fe097c26f9a9146f57585ae0134e57f9f3d7ccb2309168d2d6659e
archive_url="https://github.com/azahar-emu/azahar/releases/download/$version/azahar-unified-source-$version.tar.xz"
patch_sha="$(cat "${patches[@]}" | shasum -a 256 | cut -d ' ' -f 1)"
cache_dir="$project_dir/.build/azahar-state-workers"
work_dir="$cache_dir/$version-$patch_sha"
archive="$cache_dir/azahar-$version.tar.xz"
source="$work_dir/source"
binary_dir="$work_dir/build"
output="$output_dir/$output_name"
staging="$(mktemp -d "${TMPDIR:-/tmp}/handheld-azahar-build.XXXXXX")"
trap 'rm -rf -- "$staging"' EXIT

mkdir -p "$work_dir" "$output_dir"
if [[ ! -f "$archive" ]]; then
    curl --fail --location --retry 2 "$archive_url" --output "$staging/source.tar.xz"
    printf '%s  %s\n' "$archive_sha" "$staging/source.tar.xz" | shasum -a 256 -c -
    install -m 644 "$staging/source.tar.xz" "$archive"
fi
printf '%s  %s\n' "$archive_sha" "$archive" | shasum -a 256 -c -

if [[ ! -d "$source" ]]; then
    mkdir "$staging/source"
    tar -xf "$archive" -C "$staging/source" --strip-components 1
    for patch_file in "${patches[@]}"; do
        patch --directory "$staging/source" -p1 < "$patch_file"
    done
    mv "$staging/source" "$source"
fi

cmake -S "$source" -B "$binary_dir" \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_OSX_ARCHITECTURES="$arch" \
    -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 \
    -DENABLE_QT=OFF \
    -DENABLE_SDL2=OFF \
    -DENABLE_TESTS=OFF \
    -DENABLE_SCRIPTING=OFF \
    -DENABLE_VULKAN="$enable_vulkan" \
    -DENABLE_BUILTIN_KEYBLOB=OFF \
    -DENABLE_DISCORD_RPC=OFF \
    -DENABLE_LTO=OFF \
    "${build_flags[@]}"
cmake --build "$binary_dir" --target "$target" --parallel "${AZAHAR_BUILD_JOBS:-6}"

install -m 755 "$binary_dir/bin/Release/$build_name" "$staging/$output_name"
lipo -verify_arch "$arch" "$staging/$output_name"
if [[ "$mode" != --local-room ]] &&
    ! strings "$staging/$output_name" | grep -F '+host-clock1+rom-rebind1' >/dev/null; then
    printf 'Missing Azahar ROM state rebind support.\n' >&2
    exit 1
fi
mv "$staging/$output_name" "$output"
shasum -a 256 "$output"
