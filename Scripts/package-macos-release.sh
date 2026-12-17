#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

source_bundle="dist/Handheld Studio.app"
destination="${1:-dist/Release}"
architecture=arm64
archive=Handheld-Studio-macOS-arm64.zip
cores="Resources/Cores/$architecture"

codesign --verify --deep --strict "$source_bundle"
lipo -verify_arch "$architecture" "$source_bundle/Contents/MacOS/HandheldStudio"
mkdir -p "$destination"
staging="$(mktemp -d "$destination/.macos.XXXXXX")"
trap 'rm -rf -- "$staging"' EXIT
bundle="$staging/Handheld Studio.app"
resources="$bundle/Contents/Resources"
notices="$resources/Third-Party Notices"
samples="$resources/Test Games"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Helpers" "$bundle/Contents/Frameworks" \
    "$bundle/Contents/$cores" "$notices" "$samples"

install -m 644 "$source_bundle/Contents/Info.plist" "$bundle/Contents/Info.plist"
for item in MacOS/HandheldStudio Helpers/HandheldAudit Helpers/xdelta3 Frameworks/libMoltenVK.dylib; do
    install -m 755 "$source_bundle/Contents/$item" "$bundle/Contents/$item"
done
for core in mgba_cheats melondsds_clock melondsds_opengl azahar_states azahar_vulkan; do
    name="${core}_libretro.dylib"
    lipo -verify_arch "$architecture" "$source_bundle/Contents/$cores/$name"
    install -m 755 "$source_bundle/Contents/$cores/$name" "$bundle/Contents/$cores/$name"
done

for item in AppIcon.icns PokemonCatalog.json Ryubing-Wireless-Defaults.json; do
    install -m 644 "$source_bundle/Contents/Resources/$item" "$resources/"
done
install -m 644 LICENSE "$resources/Handheld Studio License.txt"
install -m 644 'Resources/Release Components.md' "$resources/Included Components.md"
install -m 644 Resources/{Azahar,MoltenVK}-LICENSE.txt "$notices/"
install -m 644 Sources/ZstdDecoder/LICENSE "$notices/Zstd-LICENSE.txt"
install -m 644 .build/mgba-cheats-source/LICENSE "$notices/mGBA-LICENSE.txt"
install -m 644 .build/melonds-clock-source/LICENSE "$notices/melonDS-DS-LICENSE.txt"
install -m 644 "$source_bundle/Contents/Resources/melondsds-opengl-LICENSE.txt" "$notices/"
ditto "$source_bundle/Contents/Resources/Xdelta3 Licenses" "$notices/Xdelta3"
ditto Resources/SampleLicenses "$notices/Samples"

for sample in quina.nds 2048-3ds.3dsx; do
    install -m 644 "$source_bundle/Contents/Resources/Test Games/$sample" "$samples/"
done

codesign --force --sign - --entitlements Resources/HandheldStudio.entitlements "$bundle"
codesign --verify --deep --strict "$bundle"
ditto -c -k --sequesterRsrc --keepParent "$bundle" "$staging/$archive"
(
    cd "$staging"
    shasum -a 256 "$archive" > "$archive.sha256"
)
mv -f "$staging/$archive" "$staging/$archive.sha256" "$destination/"
printf '%s/%s\n' "$destination" "$archive"
