#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

destination="${1:-dist/Release}"
source_bundle="${2:-dist/Handheld Studio.app}"
architecture=arm64
archive=Handheld-Studio-macOS-arm64.zip
cores="Resources/Cores/$architecture"

codesign --verify --deep --strict "$source_bundle"
lipo -verify_arch "$architecture" "$source_bundle/Contents/MacOS/HandheldStudio"
mkdir -p "$destination"
staging="$(mktemp -d "$destination/.macos.XXXXXX")"
record_storage() {
    if [[ -n "${HANDHELD_CI_RELEASE_STORAGE_REPORT:-}" ]]; then
        python3 Scripts/check-release-ci-storage.py --project "$PWD" --report "$HANDHELD_CI_RELEASE_STORAGE_REPORT" \
            --phase "$1" --staging "$staging" --archive "$destination/$archive" >&2
    fi
}
cleanup() {
    local status=$? cleanup_status=0
    trap - EXIT
    record_storage package-before-cleanup || cleanup_status=$?
    rm -rf -- "$staging" || cleanup_status=1
    if (( status == 0 )); then status=$cleanup_status; fi
    exit "$status"
}
trap cleanup EXIT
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
release_variants="$(python3 Scripts/core-provenance.py release-variants)"
while IFS= read -r core; do
    name="${core}_libretro.dylib"
    lipo -verify_arch "$architecture" "$source_bundle/Contents/$cores/$name"
    install -m 755 "$source_bundle/Contents/$cores/$name" "$bundle/Contents/$cores/$name"
done <<< "$release_variants"
python3 Scripts/core-provenance.py bundle-manifest \
    --bundle-dir "$bundle/Contents/$cores" \
    --from-manifest "$source_bundle/Contents/Resources/CoreProvenance.json" \
    --manifest "$resources/CoreProvenance.json"

for item in AppIcon.icns PokemonCatalog.json Ryubing-Wireless-Defaults.json; do
    install -m 644 "$source_bundle/Contents/Resources/$item" "$resources/"
done
for localization in "$source_bundle"/Contents/Resources/*.lproj; do
    [[ -d "$localization" ]] || continue
    ditto "$localization" "$resources/${localization##*/}"
done
ditto "$source_bundle/Contents/Resources/HandheldStudio_StudioCoreSupport.bundle" \
    "$resources/HandheldStudio_StudioCoreSupport.bundle"
install -m 644 LICENSE "$resources/Handheld Studio License.txt"
install -m 644 'Resources/Release Components.md' "$resources/Included Components.md"
install -m 644 Resources/{Azahar,MoltenVK,mGBA}-LICENSE.txt "$notices/"
install -m 644 Sources/ZstdDecoder/LICENSE "$notices/Zstd-LICENSE.txt"
install -m 644 "$source_bundle/Contents/Resources/melondsds-unified-LICENSE.txt" "$notices/"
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
record_storage package-before-publish
mv -f "$staging/$archive" "$staging/$archive.sha256" "$destination/"
printf '%s/%s\n' "$destination" "$archive"
