#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

version=1.3.3
revision=e2143d43bcb6762340d8a01f20e7b5fdf104f02f
upstream=https://git.ryujinx.app/projects/Ryubing
cache=.build/ryubing-backed
filename="ryujinx-$version-macos_universal.app.tar.gz"
archive="$cache/$filename"
archive_hash=e4818bb84c98e0d3120691821e90772099e46101273d3f145ffdb10eee2c0dbb
license_hash=781bbdf040b7d0286c47cca6bffdb9148dfe751c0c9cabdf1a1752412a2e56b4
destination=dist/Engines/Ryujinx.app

mkdir -p "$cache" dist/Engines
staging="$(mktemp -d .build/ryubing-download.XXXXXX)"
trap 'rm -rf "$staging"' EXIT

if [[ ! -f "$cache/LICENSE.txt" ]]; then
    curl --fail --location --silent --show-error --retry 2 \
        "$upstream/raw/commit/$revision/LICENSE.txt" -o "$staging/LICENSE.txt"
    printf '%s  %s\n' "$license_hash" "$staging/LICENSE.txt" | shasum -a 256 -c -
    mv "$staging/LICENSE.txt" "$cache/LICENSE.txt"
fi
printf '%s  %s\n' "$license_hash" "$cache/LICENSE.txt" | shasum -a 256 -c -
install -m 644 "$cache/LICENSE.txt" dist/Engines/Ryubing-LICENSE.txt

if [[ ! -e "$destination" ]]; then
    if [[ ! -f "$archive" ]]; then
        curl --fail --location --silent --show-error --retry 2 \
            "$upstream/releases/download/$version/$filename" -o "$staging/$filename"
        printf '%s  %s\n' "$archive_hash" "$staging/$filename" | shasum -a 256 -c -
        mv "$staging/$filename" "$archive"
    fi
    printf '%s  %s\n' "$archive_hash" "$archive" | shasum -a 256 -c -
    tar -xzf "$archive" -C "$staging"
    lipo -verify_arch "$(uname -m)" "$staging/Ryujinx.app/Contents/MacOS/Ryujinx"
    codesign --verify --deep --strict "$staging/Ryujinx.app"
    mv "$staging/Ryujinx.app" "$destination"
fi

lipo -verify_arch "$(uname -m)" "$destination/Contents/MacOS/Ryujinx"
codesign --verify --deep --strict "$destination"
printf '%s/%s\n' "$PWD" "$destination"
