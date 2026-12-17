#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

arch="$(uname -m)"
case "$arch" in
    arm64|x86_64) ;;
    *) echo "Unsupported architecture: $arch" >&2; exit 1 ;;
esac

destination="Cores/$arch"
mkdir -p "$destination"
temporary="$(mktemp -d)"
trap 'rm -rf "$temporary"' EXIT
base="https://buildbot.libretro.com/nightly/apple/osx/$arch/latest"
for core in mgba melondsds azahar; do
    filename="${core}_libretro.dylib"
    if [[ -f "$destination/$filename" && "${1:-}" != "--refresh" ]]; then
        continue
    fi
    curl --fail --silent --show-error --location --retry 2 "$base/$filename.zip" -o "$temporary/$filename.zip"
    unzip -p "$temporary/$filename.zip" "$filename" > "$temporary/$filename"
    lipo -verify_arch "$arch" "$temporary/$filename"
    mv "$temporary/$filename" "$destination/$filename"
    shasum -a 256 "$destination/$filename"
done
