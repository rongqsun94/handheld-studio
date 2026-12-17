#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

root="$PWD"
arch="$(uname -m)"
revision=f394adbacb5722ee97c1b37c8064da9a25818310
engine_revision=16f127dbb587a73371827ce79689c5d237c4b59b
patch="$root/Scripts/patches/melonds-slot2-sram.patch"
clock_patch="$root/Scripts/patches/melonds-host-clock.patch"
secure_area_patch="$root/Scripts/patches/melonds-secure-area.patch"
secure_area_engine_patch="$root/Scripts/patches/melonds-secure-area-engine.patch"
slot2_flash_engine_patch="$root/Scripts/patches/melonds-slot2-flash-engine.patch"

mode=""
if [[ "${1:-}" == --clock || "${1:-}" == --opengl ]]; then
    mode="$1"
    shift
fi
output_dir="$root/Cores/$arch"
if [[ $# -eq 2 && "$1" == --stage && -n "$2" ]]; then
    output_dir="$2"
    shift 2
fi
if [[ $# -ne 0 ]]; then
    printf 'Usage: %s [--clock|--opengl] [--stage DIRECTORY]\n' "$0" >&2
    exit 2
fi
enable_jit=OFF
case "$mode" in
    "")
        source_dir="$root/.build/melonds-source"
        build_dir="$root/.build/melonds-build"
        output=melondsds_slot2_libretro.dylib
        enable_opengl=OFF
        ;;
    --opengl)
        source_dir="$root/.build/melonds-opengl-source"
        build_dir="$root/.build/melonds-opengl-build"
        output=melondsds_opengl_libretro.dylib
        enable_opengl=ON
        ;;
    --clock)
        source_dir="$root/.build/melonds-clock-source"
        build_dir="$root/.build/melonds-clock-build"
        output=melondsds_clock_libretro.dylib
        enable_opengl=ON
        enable_jit=ON
        ;;
esac

if [[ ! -d "$source_dir/.git" ]]; then
    git clone --depth 1 --branch v1.4.0 https://github.com/JesseTG/melonds-ds.git "$source_dir"
fi
if [[ "$(git -C "$source_dir" rev-parse HEAD)" != "$revision" ]]; then
    printf 'Unexpected melonDS DS revision in %s\n' "$source_dir" >&2
    exit 1
fi
apply_slot2_patch() {
    if ! git -C "$source_dir" apply --reverse --check "$patch" 2>/dev/null; then
        git -C "$source_dir" apply "$patch"
    fi
}

if [[ "$mode" == --opengl ]]; then
    opengl_patch="$root/Scripts/patches/melonds-opengl.patch"
    restore_patch="$root/Scripts/patches/melonds-opengl-restore.patch"
    # Later patches extend the previous version marker, so check newest first.
    if ! git -C "$source_dir" apply --reverse --check "$restore_patch" 2>/dev/null; then
        if ! git -C "$source_dir" apply --reverse --check "$opengl_patch" 2>/dev/null; then
            apply_slot2_patch
            git -C "$source_dir" apply "$opengl_patch"
        fi
        git -C "$source_dir" apply "$restore_patch"
    fi
elif [[ "$mode" != --clock ]]; then
    apply_slot2_patch
fi
if ! git -C "$source_dir" apply --reverse --check "$clock_patch" 2>/dev/null; then
    git -C "$source_dir" apply "$clock_patch"
fi
if ! git -C "$source_dir" apply --reverse --check "$secure_area_patch" 2>/dev/null; then
    git -C "$source_dir" apply "$secure_area_patch"
fi

engine_dir="$build_dir/_deps/melonds-src"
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
if ! git -C "$engine_dir" apply --reverse --check "$secure_area_engine_patch" 2>/dev/null; then
    git -C "$engine_dir" apply "$secure_area_engine_patch"
fi
if ! git -C "$engine_dir" apply --reverse --check "$slot2_flash_engine_patch" 2>/dev/null; then
    git -C "$engine_dir" apply "$slot2_flash_engine_patch"
fi

cmake -S "$source_dir" -B "$build_dir" \
    -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_ARCHITECTURES="$arch" -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 \
    -DFETCHCONTENT_SOURCE_DIR_MELONDS="$engine_dir" -DMELONDS_REPOSITORY_TAG="$engine_revision" \
    -DENABLE_OPENGL="$enable_opengl" -DENABLE_COMPUTE_RENDERER=OFF \
    -DENABLE_JIT="$enable_jit" -DBUILD_AS_SHARED_LIBRARY=ON
cmake --build "$build_dir" --parallel "${HANDHELD_BUILD_JOBS:-6}" --target melondsds_libretro
binary="$(find "$build_dir" -name melondsds_libretro.dylib -type f -print -quit)"
if [[ -z "$binary" ]]; then
    printf 'The melonDS DS build did not yield a library.\n' >&2
    exit 1
fi
if [[ "$mode" == --opengl ]] && ! strings "$binary" | grep -F '+opengl1+restore1' >/dev/null; then
    printf 'The melonDS DS build lacks the patched OpenGL renderer.\n' >&2
    exit 1
fi
if ! nm -gU "$binary" | grep -E ' _retro_melonds_set_host_clock$' >/dev/null; then
    printf 'The melonDS DS build lacks the host clock switch.\n' >&2
    exit 1
fi
if ! strings "$binary" | grep -F 'The Nintendo DS cartridge secure area could not be decoded.' >/dev/null; then
    printf 'The melonDS DS build lacks secure area validation.\n' >&2
    exit 1
fi
if ! strings "$binary" | grep -F 'GBA Slot-2 Flash ignored invalid bank selection' >/dev/null; then
    printf 'The melonDS DS build lacks the Slot-2 Flash fixes.\n' >&2
    exit 1
fi
lipo -verify_arch "$arch" "$binary"
mkdir -p "$output_dir"
install -m 755 "$binary" "$output_dir/$output"
if [[ "$mode" == --opengl ]]; then
    install -m 644 "$build_dir/melondsds-LICENSE.txt" "$output_dir/melondsds-opengl-LICENSE.txt"
fi
printf '%s\n' "$output_dir/$output"
