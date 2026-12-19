#!/bin/bash
set -euo pipefail

root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
destination="${1:-$root/.build/release-drivers/libMoltenVK.dylib}"
release=2127.1.1
asset="azahar-macos-arm64-$release"
archive_sha256=d5f8642611be4c6cdff71b77f865ed2bbfca0fff4334df710db90e613edeb67c
driver_sha256=8833367df4952335989a6159e3e612dea656d9131a9efc04c0d9add79b83ff80

matches_sha256() {
    local digest
    digest="$(shasum -a 256 < "$1")"
    [[ "${digest%% *}" == "$2" ]]
}

if [[ ! -f "$destination" ]] || ! matches_sha256 "$destination" "$driver_sha256"; then
    directory="$(dirname -- "$destination")"
    mkdir -p -- "$directory"
    staging="$(mktemp -d "$directory/.moltenvk.XXXXXX")"
    trap 'rm -rf -- "$staging"' EXIT

    curl --proto '=https' --tlsv1.2 --fail --location --silent --show-error --retry 2 --max-time 300 \
        "https://github.com/azahar-emu/azahar/releases/download/$release/$asset.zip" \
        --output "$staging/$asset.zip"
    if ! matches_sha256 "$staging/$asset.zip" "$archive_sha256"; then
        printf 'SHA-256 mismatch for %s.zip.\n' "$asset" >&2
        exit 1
    fi
    driver="$staging/libMoltenVK.dylib"
    unzip -p "$staging/$asset.zip" "$asset/Azahar.app/Contents/Frameworks/libMoltenVK.dylib" > "$driver"
    if ! matches_sha256 "$driver" "$driver_sha256"; then
        printf 'SHA-256 mismatch for the extracted MoltenVK driver.\n' >&2
        exit 1
    fi
    lipo -verify_arch arm64 "$driver"
    chmod 755 "$driver"
    mv -f -- "$driver" "$destination"
fi

lipo -verify_arch arm64 "$destination"
printf '%s/%s\n' "$(cd -- "$(dirname -- "$destination")" && pwd)" "${destination##*/}"
