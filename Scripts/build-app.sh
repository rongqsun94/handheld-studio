#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

configuration="${1:-release}"
architecture="$(uname -m)"
cores="Cores/$architecture"
release_candidate=false
destination="dist/Handheld Studio.app"
if [[ "$configuration" == release-candidate ]]; then
    if [[ "$architecture" != arm64 ]]; then
        printf 'The macOS release candidate requires an arm64 build host.\n' >&2
        exit 1
    fi
    release_candidate=true
    configuration=release
    destination=".build/release-candidate/Handheld Studio.app"
    moltenvk="${HANDHELD_MOLTENVK_LIBRARY:-$(./Scripts/fetch-moltenvk.sh)}"
else
    moltenvk="${HANDHELD_MOLTENVK_LIBRARY:-dist/Engines/Azahar.app/Contents/Frameworks/libMoltenVK.dylib}"
fi
if { "$release_candidate" || [[ -n "${HANDHELD_MOLTENVK_LIBRARY:-}" ]]; } && [[ ! -f "$moltenvk" ]]; then
    printf 'MoltenVK library does not exist: %s\n' "$moltenvk" >&2
    exit 1
fi
if "$release_candidate"; then
    release_variants="$(python3 Scripts/core-provenance.py release-variants)"
    variants=()
    while IFS= read -r core; do
        variants+=("$core")
    done <<< "$release_variants"
    python3 Scripts/fetch-fixtures.py --fixture quina.nds --fixture 2048-3ds.3dsx
else
    ./Scripts/fetch-cores.sh
    variants=(mgba_cheats)
    if [[ "$architecture" == arm64 ]]; then
        variants+=(azahar_vulkan sameboy mgba_splitscreen melondsds_unified)
    fi
fi
variant_arguments=()
for name in "${variants[@]}"; do
    variant_arguments+=(--core "$name")
done
python3 Scripts/core-provenance.py ensure-variants "${variant_arguments[@]}"
ds_unified_license="$cores/melondsds-unified-LICENSE.txt"
pocketwalker_host="$cores/pocketwalker-host"
pocketwalker_license="$cores/PocketWalker-LICENSE.txt"
if ! "$release_candidate" && [[ "$architecture" == arm64 ]] && { [[ ! -x "$pocketwalker_host" || ! -f "$pocketwalker_license" ]] ||
    [[ "$("$pocketwalker_host" --version)" != 'pocketwalker-host 86026a0 +handheld1' ]]; }; then
    ./Scripts/build-pocketwalker.sh
fi
xdelta_package=".build/xdelta3/$architecture"
./Scripts/build-xdelta.sh "$architecture"

swift build -c "$configuration" --product HandheldStudio
swift build -c "$configuration" --product HandheldAudit
if ! "$release_candidate"; then
    swift build -c "$configuration" --product EdenRoomHost
fi
binary_directory="$(swift build -c "$configuration" --show-bin-path)"
staging="$(mktemp -d .build/app.XXXXXX)"
trap 'rm -rf "$staging"' EXIT
bundle="$staging/Handheld Studio.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Helpers" "$bundle/Contents/Resources/Cores/$architecture" \
    "$(dirname "$destination")"

iconset="$staging/AppIcon.iconset"
mkdir -p "$iconset"
for size in 16 32 128 256 512; do
    retina_size=$((size * 2))
    sips -z "$size" "$size" Resources/AppIcon.png --out "$iconset/icon_${size}x${size}.png" >/dev/null
    sips -z "$retina_size" "$retina_size" Resources/AppIcon.png --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$iconset" -o "$bundle/Contents/Resources/AppIcon.icns"

install -m 755 "$binary_directory/HandheldStudio" "$bundle/Contents/MacOS/HandheldStudio"
install -m 755 "$binary_directory/HandheldAudit" "$bundle/Contents/Helpers/HandheldAudit"
codesign --force --sign - "$bundle/Contents/Helpers/HandheldAudit"
install -m 755 "$xdelta_package/xdelta3" "$bundle/Contents/Helpers/xdelta3"
codesign --force --sign - "$bundle/Contents/Helpers/xdelta3"
mkdir -p "$bundle/Contents/Resources/Xdelta3 Licenses"
install -m 644 "$xdelta_package/Licenses/"*.txt Resources/Xdelta3-Source.txt "$bundle/Contents/Resources/Xdelta3 Licenses/"
if ! "$release_candidate"; then
    install -m 755 "$binary_directory/EdenRoomHost" "$bundle/Contents/Helpers/EdenRoomHost"
    codesign --force --sign - "$bundle/Contents/Helpers/EdenRoomHost"
    if [[ -x "$pocketwalker_host" && -f "$pocketwalker_license" ]]; then
        install -m 755 "$pocketwalker_host" "$bundle/Contents/Helpers/pocketwalker-host"
        install -m 644 "$pocketwalker_license" "$bundle/Contents/Resources/PocketWalker-LICENSE.txt"
        codesign --force --sign - "$bundle/Contents/Helpers/pocketwalker-host"
    fi
    if [[ -f "$cores/azahar-local-room" ]]; then
        install -m 755 "$cores/azahar-local-room" "$bundle/Contents/Helpers/azahar-local-room"
        codesign --force --sign - "$bundle/Contents/Helpers/azahar-local-room"
    fi
    relay=".build/ryubing-ldn-server/package"
    if [[ "$architecture" == arm64 && -x "$relay/ryubing-ldn" ]]; then
        install -m 755 "$relay/ryubing-ldn" "$bundle/Contents/Helpers/ryubing-ldn"
        codesign --force --sign - "$bundle/Contents/Helpers/ryubing-ldn"
        mkdir -p "$bundle/Contents/Resources/Ryubing LDN Licenses"
        install -m 644 "$relay/"*.txt "$bundle/Contents/Resources/Ryubing LDN Licenses/"
    fi
fi
install -m 644 Resources/PokemonCatalog.json Resources/Ryubing-Wireless-Defaults.json "$bundle/Contents/Resources/"
install -m 644 Resources/mGBA-LICENSE.txt "$bundle/Contents/Resources/"
xcrun xcstringstool compile Resources/RuntimeAlerts.xcstrings --output-directory "$bundle/Contents/Resources"
ditto "$binary_directory/HandheldStudio_StudioCoreSupport.bundle" \
    "$bundle/Contents/Resources/HandheldStudio_StudioCoreSupport.bundle"
if [[ "$architecture" == arm64 && -f "$moltenvk" ]]; then
    lipo -verify_arch "$architecture" "$moltenvk"
    mkdir -p "$bundle/Contents/Frameworks"
    install -m 755 "$moltenvk" "$bundle/Contents/Frameworks/libMoltenVK.dylib"
    install -m 644 Resources/MoltenVK-LICENSE.txt "$bundle/Contents/Resources/"
    codesign --force --sign - "$bundle/Contents/Frameworks/libMoltenVK.dylib"
fi
if [[ "$architecture" == arm64 ]]; then
    install -m 644 "$ds_unified_license" Resources/Azahar-LICENSE.txt "$bundle/Contents/Resources/"
fi
if ! "$release_candidate"; then
    stock_cores=(mgba)
    if [[ "$architecture" != arm64 ]]; then
        stock_cores+=(melondsds azahar)
    fi
    for core in "${stock_cores[@]}"; do
        install -m 755 "$cores/${core}_libretro.dylib" "$bundle/Contents/Resources/Cores/$architecture/"
        codesign --force --sign - "$bundle/Contents/Resources/Cores/$architecture/${core}_libretro.dylib"
    done
fi
for name in "${variants[@]}"; do
    bundled="$bundle/Contents/Resources/Cores/$architecture/${name}_libretro.dylib"
    install -m 755 "$cores/${name}_libretro.dylib" "$bundled"
    codesign --force --sign - "$bundled"
done
python3 Scripts/core-provenance.py bundle-manifest \
    --bundle-dir "$bundle/Contents/Resources/Cores/$architecture" \
    --manifest "$bundle/Contents/Resources/CoreProvenance.json"

cat > "$bundle/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "https://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Handheld Studio</string>
    <key>CFBundleDisplayName</key><string>Handheld Studio</string>
    <key>CFBundleIdentifier</key><string>local.handheld-studio</string>
    <key>CFBundleExecutable</key><string>HandheldStudio</string>
    <key>CFBundleDevelopmentRegion</key><string>zh-Hans</string>
    <key>CFBundleIconFile</key><string>AppIcon.icns</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleShortVersionString</key><string>0.86.3</string>
    <key>CFBundleVersion</key><string>85</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.games</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSCameraUsageDescription</key><string>你开启 Mac 相机后，Handheld Studio 将实时画面提供给当前运行的 3DS 游戏，用于表情识别和扫码。</string>
    <key>NSMicrophoneUsageDescription</key><string>你开启 Mac 麦克风后，Handheld Studio 将声音提供给当前运行的 DS 游戏。</string>
</dict>
</plist>
PLIST
install -m 644 Sources/ZstdDecoder/LICENSE "$bundle/Contents/Resources/Zstd-LICENSE.txt"

fixtures=".build/fixtures"
if "$release_candidate"; then
    samples="$bundle/Contents/Resources/Test Games"
    mkdir -p "$samples"
    install -m 644 "$fixtures/quina.nds" "$fixtures/2048-3ds.3dsx" "$samples/"
else
    stereo_fixture=".build/azahar-stereo-fixture/stereo.3dsx"
    ds_graphics_fixture=".build/ds-opengl-fixtures/diagnostic.nds"
    switch_motion_fixture=".build/switch-motion-fixture/motion.nro"
    switch_dual_joy_con_fixture=".build/switch-dual-joy-con-fixture/dual-joy-con.nro"
    three_ds_motion_fixture=".build/3ds-motion-studio/3DS Motion Diagnostic.3dsx"
    if [[ -d "$fixtures" || -f "$stereo_fixture" || -f "$ds_graphics_fixture" || -f "$switch_motion_fixture" ||
          -f "$switch_dual_joy_con_fixture" || -f "$three_ds_motion_fixture" ]]; then
        samples="$bundle/Contents/Resources/Test Games"
        mkdir -p "$samples"
        for name in dmg-acid2.gb conways-conquerors.gbc varooom-3d.gba quina.nds 2048-3ds.3dsx minesweeper.cia 2048-switch.nro; do
            if [[ -f "$fixtures/$name" ]]; then
                install -m 644 "$fixtures/$name" "$samples/$name"
            fi
        done
        if [[ -f "$stereo_fixture" ]]; then
            install -m 644 "$stereo_fixture" "$samples/3DS Stereo Demo.3dsx"
        fi
        if [[ -f "$ds_graphics_fixture" ]]; then
            install -m 644 "$ds_graphics_fixture" "$samples/DS 3D Resolution Demo.nds"
            install -m 644 Tests/ds-opengl-licenses.txt "$samples/DS 3D Resolution Demo Licenses.txt"
        fi
        if [[ -f "$switch_motion_fixture" ]]; then
            install -m 644 "$switch_motion_fixture" "$samples/Switch Motion Diagnostic.nro"
        fi
        if [[ -f "$switch_dual_joy_con_fixture" ]]; then
            install -m 644 "$switch_dual_joy_con_fixture" "$samples/Switch Dual Joy-Con Diagnostic.nro"
        fi
        if [[ -f "$three_ds_motion_fixture" ]]; then
            install -m 644 "$three_ds_motion_fixture" "$samples/3DS Motion Diagnostic.3dsx"
        fi
        install -m 644 FIXTURES.md "$bundle/Contents/Resources/Fixture sources.md"
    fi

    # Put each intact signed app directly in the standard location for helper code.
    embed_engine() {
        local name="$1" executable="$2" source="dist/Engines/$1"
        [[ -d "$source" ]] || return 0
        if ! lipo -verify_arch "$architecture" "$source/Contents/MacOS/$executable"; then
            printf 'Companion %s is unavailable for %s\n' "$name" "$architecture" >&2
            return 0
        fi
        codesign --verify --deep --strict "$source"
        ditto "$source" "$bundle/Contents/Helpers/$name"
    }
    embed_engine 'eden.app' eden
    embed_engine 'Eden Exit Fix.app' eden
    embed_engine 'Eden Graphics.app' eden
    embed_engine 'Eden Local.app' eden
    embed_engine 'Ryujinx.app' Ryujinx
    embed_engine 'Azahar.app' azahar
    embed_engine 'Azahar 2126.2.app' azahar
    embed_engine 'Azahar UDS.app' azahar
    embed_engine 'melonDS.app' melonDS
    embed_engine 'melonDS DSi.app' melonDS

    notices="$bundle/Contents/Resources/Companion Engines"
    mkdir -p "$notices"
    install -m 644 'Resources/Companion Engine Sources.md' Resources/Azahar-LICENSE.txt \
        Resources/Azahar-2126.2-LICENSE.txt Resources/melonDS-1.1-LICENSE.txt "$notices/"
    for name in Eden-Exit-Fix-LICENSE.txt Eden-Graphics-LICENSE.txt Eden-Local-LICENSE.txt Ryubing-LICENSE.txt; do
        if [[ -f "dist/Engines/$name" ]]; then
            install -m 644 "dist/Engines/$name" "$notices/"
        fi
    done
fi

codesign --force --sign - --entitlements Resources/HandheldStudio.entitlements "$bundle"
codesign --verify --deep --strict "$bundle"
if [[ -e "$destination" ]]; then
    mv "$destination" "$staging/previous.app"
fi
mv "$bundle" "$destination"
printf '%s/%s\n' "$PWD" "$destination"
