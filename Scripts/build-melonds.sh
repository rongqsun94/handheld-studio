#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

root="$PWD"
source "$root/Scripts/patched-git-source.sh"
arch="$(uname -m)"
revision=f394adbacb5722ee97c1b37c8064da9a25818310
engine_revision=16f127dbb587a73371827ce79689c5d237c4b59b
patch_dir="$root/Scripts/patches"

mode=""
case "${1:-}" in
    --slot2|--clock|--opengl|--unified)
        mode="$1"
        shift
        ;;
esac
output_dir="$root/Cores/$arch"
if [[ $# -eq 2 && "$1" == --stage && -n "$2" ]]; then
    output_dir="$2"
    shift 2
fi
if [[ $# -ne 0 ]]; then
    printf 'Usage: %s [--slot2|--clock|--opengl|--unified] [--stage DIRECTORY]\n' "$0" >&2
    exit 2
fi
enable_jit=OFF
license_output=""
build_jobs="${HANDHELD_BUILD_JOBS:-6}"
case "$mode" in
    ""|--slot2)
        variant=slot2
        source_dir="$root/.build/melonds-source"
        build_dir="$root/.build/melonds-build"
        enable_opengl=OFF
        ;;
    --opengl)
        variant=opengl
        source_dir="$root/.build/melonds-opengl-source"
        build_dir="$root/.build/melonds-opengl-build"
        enable_opengl=ON
        license_output=melondsds-opengl-LICENSE.txt
        ;;
    --clock)
        variant=clock
        source_dir="$root/.build/melonds-clock-source"
        build_dir="$root/.build/melonds-clock-build"
        enable_opengl=ON
        enable_jit=ON
        ;;
    --unified)
        variant=unified
        source_dir="$root/.build/melonds-unified-source"
        build_dir="$root/.build/melonds-unified-build"
        enable_opengl=ON
        enable_jit=ON
        license_output=melondsds-unified-LICENSE.txt
        build_jobs="${HANDHELD_BUILD_JOBS:-2}"
        ;;
esac
core="melondsds_${variant}"
output="${core}_libretro.dylib"

if [[ ! -d "$source_dir/.git" ]]; then
    git clone --depth 1 --branch v1.4.0 https://github.com/JesseTG/melonds-ds.git "$source_dir"
fi
apply_melonds_patch() {
    # For the unified core a manifest replaces the historical version markers.
    case "$2" in
        */melonds-link-polling.patch) git -C "$1" apply "${@:3}" --exclude=CMakeLists.txt "$2" ;;
        */melonds-ds-menu.patch) git -C "$1" apply "${@:3}" --exclude=src/libretro/libretro.cpp "$2" ;;
        *) apply_git_source_patch "$@" ;;
    esac
}

frontend_patches=()
if [[ "$mode" != --clock ]]; then
    frontend_patches+=("$patch_dir/melonds-slot2-sram.patch")
fi
if [[ "$mode" == --opengl || "$mode" == --unified ]]; then
    frontend_patches+=("$patch_dir/melonds-opengl.patch" "$patch_dir/melonds-opengl-restore.patch")
fi
frontend_patches+=("$patch_dir/melonds-host-clock.patch" "$patch_dir/melonds-secure-area.patch"
                   "$patch_dir/melonds-native-manifest.patch")
if [[ "$mode" == --unified ]]; then
    frontend_patches+=("$patch_dir/melonds-link-polling.patch" "$patch_dir/melonds-ds-menu.patch")
fi
prepare_patched_git_source "$source_dir" "$revision" apply_melonds_patch "${frontend_patches[@]}"

engine_dir="$build_dir/_deps/melonds-src"
if [[ ! -d "$engine_dir/.git" ]]; then
    git init --quiet "$engine_dir"
fi
if ! git -C "$engine_dir" rev-parse --verify HEAD >/dev/null 2>&1; then
    git -C "$engine_dir" fetch --depth 1 https://github.com/JesseTG/melonDS.git "$engine_revision"
    git -C "$engine_dir" checkout --quiet --detach FETCH_HEAD
fi
engine_patches=("$patch_dir/melonds-secure-area-engine.patch" "$patch_dir/melonds-slot2-flash-engine.patch")
if [[ "$mode" == --unified ]]; then
    engine_patches+=("$patch_dir/melonds-gpu-brightness-reset.patch" "$patch_dir/melonds-infrared.patch")
fi
prepare_patched_git_source "$engine_dir" "$engine_revision" apply_git_source_patch "${engine_patches[@]}"

python3 "$root/Scripts/core-provenance.py" pin-melonds-support "$build_dir/_deps"

cmake_arguments=(
    -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_ARCHITECTURES="$arch" -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0
    -DFETCHCONTENT_FULLY_DISCONNECTED=ON -DFETCHCONTENT_SOURCE_DIR_MELONDS="$engine_dir" -DMELONDS_REPOSITORY_TAG="$engine_revision"
    -DENABLE_OPENGL="$enable_opengl" -DENABLE_COMPUTE_RENDERER=OFF
    -DENABLE_JIT="$enable_jit" -DBUILD_AS_SHARED_LIBRARY=ON
    "-DHANDHELD_STUDIO_CORE_MANIFEST_SOURCE=$root/Scripts/native-core-manifests/melonds-$variant.c"
)
cmake -S "$source_dir" -B "$build_dir" "${cmake_arguments[@]}"
cmake --build "$build_dir" --parallel "$build_jobs" --target melondsds_libretro
binary="$(find "$build_dir" -name melondsds_libretro.dylib -type f -print -quit)"
if [[ -z "$binary" ]]; then
    printf 'The melonDS DS build did not yield a library.\n' >&2
    exit 1
fi
lipo -verify_arch "$arch" "$binary"
python3 "$root/Scripts/core-provenance.py" verify-native-manifests --core "$core" --library "$binary"
mkdir -p "$output_dir"
install -m 755 "$binary" "$output_dir/$output"
if [[ -n "$license_output" ]]; then
    install -m 644 "$build_dir/melondsds-LICENSE.txt" "$output_dir/$license_output"
fi
printf '%s\n' "$output_dir/$output"
