#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

architecture="${1:-$(uname -m)}"
case "$architecture" in
    arm64|x86_64) ;;
    *) printf 'Unsupported xdelta3 architecture: %s\n' "$architecture" >&2; exit 1 ;;
esac

version='3.2.2'
xz_version='5.8.3'
blake_version='1.8.5'
build_root="$PWD/.build/xdelta3"
output="$build_root/$architecture"
stamp="$version +xz$xz_version +blake$blake_version +fgk +no-external-compression"
if [[ -x "$output/xdelta3" && -f "$output/Version" && "$(cat "$output/Version")" == "$stamp" &&
      -f "$output/Licenses/Xdelta3.txt" && -f "$output/Licenses/XZ-liblzma.txt" &&
      -f "$output/Licenses/BLAKE3.txt" ]]; then
    exit 0
fi

mkdir -p "$build_root/archives"
stage="$(mktemp -d "$build_root/.stage.XXXXXX")"
trap 'rm -rf "$stage"' EXIT

verified_archive() {
    local url="$1" expected="$2" destination="$3"
    if [[ -f "$destination" ]] && printf '%s  %s\n' "$expected" "$destination" | shasum -a 256 -c -s; then
        return
    fi
    curl --proto '=https' --tlsv1.2 --fail --location --silent --show-error --retry 2 \
        --output "$stage/archive.tar.gz" "$url"
    printf '%s  %s\n' "$expected" "$stage/archive.tar.gz" | shasum -a 256 -c
    mv -f "$stage/archive.tar.gz" "$destination"
}

xdelta_archive="$build_root/archives/xdelta3-$version.tar.gz"
xz_archive="$build_root/archives/xz-$xz_version.tar.gz"
blake_archive="$build_root/archives/BLAKE3-$blake_version.tar.gz"
verified_archive "https://github.com/jmacd/xdelta/releases/download/v$version/xdelta3-$version.tar.gz" \
    d839ae8c1f1bf5d0abfd66f152ec089a65a20d56c1f6d8d36cb7716a6c766d0e "$xdelta_archive"
verified_archive "https://github.com/tukaani-project/xz/releases/download/v$xz_version/xz-$xz_version.tar.gz" \
    3d3a1b973af218114f4f889bbaa2f4c037deaae0c8e815eec381c3d546b974a0 "$xz_archive"
verified_archive "https://codeload.github.com/BLAKE3-team/BLAKE3/tar.gz/refs/tags/$blake_version" \
    220bd81286e2a0585beac66d41ac3f4c2c33ae8a4e339fc88cf22d5e00514fe9 "$blake_archive"

mkdir -p "$stage/xdelta" "$stage/xz" "$stage/blake3"
tar -xzf "$xdelta_archive" --strip-components=1 -C "$stage/xdelta"
tar -xzf "$xz_archive" --strip-components=1 -C "$stage/xz"
tar -xzf "$blake_archive" --strip-components=1 -C "$stage/blake3"

cmake -S "$stage/xdelta" -B "$stage/build" \
    -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 -DCMAKE_OSX_ARCHITECTURES="$architecture" \
    -DCMAKE_C_FLAGS='-DEXTERNAL_COMPRESSION=0 -DSHELL_TESTS=0' \
    -DXD3_BUILD_TESTS=OFF -DXD3_BUILD_LIB=OFF -DXD3_SECONDARY_FGK=ON \
    -DXD3_LZMA_FETCH=ON -DXD3_ARMOR=ON -DFETCHCONTENT_FULLY_DISCONNECTED=ON \
    -DFETCHCONTENT_SOURCE_DIR_LIBLZMA="$stage/xz" -DFETCHCONTENT_SOURCE_DIR_BLAKE3="$stage/blake3"
cmake --build "$stage/build" --target xdelta3 --parallel 4
lipo -verify_arch "$architecture" "$stage/build/xdelta3"

mkdir -p "$output/Licenses"
install -m 644 "$stage/xdelta/LICENSE" "$output/Licenses/Xdelta3.txt"
install -m 644 "$stage/xz/COPYING.0BSD" "$output/Licenses/XZ-liblzma.txt"
install -m 644 "$stage/blake3/LICENSE_A2" "$output/Licenses/BLAKE3.txt"
mv -f "$stage/build/xdelta3" "$output/xdelta3"
printf '%s\n' "$stamp" > "$stage/Version"
mv -f "$stage/Version" "$output/Version"
