#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

configuration="${1:-release}"
architecture="$(uname -m)"
cores="Cores/$architecture"
if [[ ! -f "$cores/mgba_libretro.dylib" || ! -f "$cores/melondsds_libretro.dylib" || ! -f "$cores/azahar_libretro.dylib" ]]; then
    ./Scripts/fetch-cores.sh
fi
mgba_clock_core="$cores/mgba_cheats_libretro.dylib"
if [[ ! -f "$mgba_clock_core" ]] ||
    ! strings "$mgba_clock_core" | grep -F '+cheat-reset1+rtc1+gba-rtc-tail2+mbc3-carry1' >/dev/null; then
    ./Scripts/build-mgba-cheats.sh
fi
azahar_core="$cores/azahar_states_libretro.dylib"
if [[ "$architecture" == arm64 ]] && { [[ ! -f "$azahar_core" ]] ||
    ! strings "$azahar_core" | grep -F '+state-workers1+save-roots1+camera1+stereo1' >/dev/null ||
    ! strings "$azahar_core" | grep -F '+cheats1+motion1+state-stream1+host-clock1+rom-rebind1' >/dev/null ||
    ! strings "$azahar_core" | grep -F 'Handheld Studio SI motion bridge +motion1' >/dev/null; }; then
    ./Scripts/build-azahar.sh
fi
moltenvk="dist/Engines/Azahar.app/Contents/Frameworks/libMoltenVK.dylib"
azahar_vulkan_core="$cores/azahar_vulkan_libretro.dylib"
if [[ "$architecture" == arm64 && -f "$moltenvk" ]] && { [[ ! -f "$azahar_vulkan_core" ]] ||
    ! strings "$azahar_vulkan_core" | grep -F '+state-workers1+save-roots1+camera1+stereo1+vk1+textures1' >/dev/null ||
    ! strings "$azahar_vulkan_core" | grep -F '+cheats1+motion1+state-stream1+host-clock1+rom-rebind1' >/dev/null ||
    ! strings "$azahar_vulkan_core" | grep -F 'Handheld Studio SI motion bridge +motion1' >/dev/null; }; then
    ./Scripts/build-azahar.sh --vulkan
fi
sameboy_core="$cores/sameboy_libretro.dylib"
if [[ "$architecture" == arm64 ]] && { [[ ! -f "$sameboy_core" ]] ||
    ! strings "$sameboy_core" | grep -F '+link-ir1+printer1' >/dev/null; }; then
    ./Scripts/build-sameboy.sh
fi
gba_link_core="$cores/mgba_splitscreen_libretro.dylib"
if [[ "$architecture" == arm64 ]] && { [[ ! -f "$gba_link_core" ]] ||
    ! strings "$gba_link_core" | grep -F '+rfu1+ereader1+gba-rtc-link1' >/dev/null; }; then
    ./Scripts/build-mgba-splitscreen.sh
fi
gba_ereader_core="$cores/mgba_ereader_libretro.dylib"
if [[ "$architecture" == arm64 ]] && { [[ ! -f "$gba_ereader_core" ]] ||
    ! strings "$gba_ereader_core" | grep -F '+ereader1' >/dev/null; }; then
    ./Scripts/build-mgba-ereader.sh
fi
supports_ds_runtime() {
    [[ -f "$1" ]] &&
        nm -gU "$1" | grep -E ' _retro_melonds_set_host_clock$' >/dev/null &&
        strings "$1" | grep -F 'The Nintendo DS cartridge secure area could not be decoded.' >/dev/null
}

supports_ds_slot2_flash() {
    supports_ds_runtime "$1" &&
        strings "$1" | grep -F 'GBA Slot-2 Flash ignored invalid bank selection' >/dev/null
}

ds_clock_core="$cores/melondsds_clock_libretro.dylib"
if [[ "$architecture" == arm64 ]] && ! supports_ds_slot2_flash "$ds_clock_core"; then
    ./Scripts/build-melonds.sh --clock
fi
ds_slot2_core="$cores/melondsds_slot2_libretro.dylib"
if [[ "$architecture" == arm64 ]] && ! supports_ds_slot2_flash "$ds_slot2_core"; then
    ./Scripts/build-melonds.sh
fi
ds_infrared_core="$cores/melondsds_infrared_libretro.dylib"
if [[ "$architecture" == arm64 ]] && { ! supports_ds_runtime "$ds_infrared_core" ||
    ! strings "$ds_infrared_core" | grep -F '+ds-link1+ds-menu1' >/dev/null; }; then
    ./Scripts/build-melonds-infrared.sh
fi
ds_opengl_core="$cores/melondsds_opengl_libretro.dylib"
ds_opengl_license="$cores/melondsds-opengl-LICENSE.txt"
if [[ "$architecture" == arm64 ]] && { ! supports_ds_slot2_flash "$ds_opengl_core" ||
    [[ ! -f "$ds_opengl_license" ]] ||
    ! strings "$ds_opengl_core" | grep -F '+slot2-sram1+opengl1+restore1' >/dev/null; }; then
    ./Scripts/build-melonds.sh --opengl
fi
pocketwalker_host="$cores/pocketwalker-host"
pocketwalker_license="$cores/PocketWalker-LICENSE.txt"
if [[ "$architecture" == arm64 ]] && { [[ ! -x "$pocketwalker_host" || ! -f "$pocketwalker_license" ]] ||
    [[ "$("$pocketwalker_host" --version)" != 'pocketwalker-host 86026a0 +handheld1' ]]; }; then
    ./Scripts/build-pocketwalker.sh
fi
xdelta_package=".build/xdelta3/$architecture"
./Scripts/build-xdelta.sh "$architecture"

swift build -c "$configuration" --product HandheldStudio
swift build -c "$configuration" --product HandheldAudit
swift build -c "$configuration" --product EdenRoomHost
binary_directory="$(swift build -c "$configuration" --show-bin-path)"
staging="$(mktemp -d .build/app.XXXXXX)"
trap 'rm -rf "$staging"' EXIT
bundle="$staging/Handheld Studio.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Helpers" "$bundle/Contents/Resources/Cores/$architecture" dist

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
install -m 755 "$binary_directory/EdenRoomHost" "$bundle/Contents/Helpers/EdenRoomHost"
codesign --force --sign - "$bundle/Contents/Helpers/EdenRoomHost"
install -m 755 "$xdelta_package/xdelta3" "$bundle/Contents/Helpers/xdelta3"
codesign --force --sign - "$bundle/Contents/Helpers/xdelta3"
mkdir -p "$bundle/Contents/Resources/Xdelta3 Licenses"
install -m 644 "$xdelta_package/Licenses/"*.txt Resources/Xdelta3-Source.txt "$bundle/Contents/Resources/Xdelta3 Licenses/"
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
install -m 644 Resources/PokemonCatalog.json Resources/Ryubing-Wireless-Defaults.json "$bundle/Contents/Resources/"
if [[ "$architecture" == arm64 && -f "$azahar_vulkan_core" && -f "$moltenvk" ]]; then
    lipo -verify_arch "$architecture" "$moltenvk"
    mkdir -p "$bundle/Contents/Frameworks"
    install -m 755 "$moltenvk" "$bundle/Contents/Frameworks/libMoltenVK.dylib"
    install -m 755 "$azahar_vulkan_core" "$bundle/Contents/Resources/Cores/$architecture/"
    install -m 644 Resources/MoltenVK-LICENSE.txt Resources/Azahar-LICENSE.txt "$bundle/Contents/Resources/"
    codesign --force --sign - "$bundle/Contents/Frameworks/libMoltenVK.dylib"
    codesign --force --sign - "$bundle/Contents/Resources/Cores/$architecture/azahar_vulkan_libretro.dylib"
fi
if [[ -f "$ds_opengl_license" ]]; then
    install -m 644 "$ds_opengl_license" "$bundle/Contents/Resources/"
fi
for core in mgba melondsds azahar; do
    install -m 755 "$cores/${core}_libretro.dylib" "$bundle/Contents/Resources/Cores/$architecture/"
    codesign --force --sign - "$bundle/Contents/Resources/Cores/$architecture/${core}_libretro.dylib"
done
for name in melondsds_clock melondsds_slot2 melondsds_infrared melondsds_opengl azahar_states mgba_splitscreen mgba_cheats mgba_ereader sameboy; do
    if [[ -f "$cores/${name}_libretro.dylib" ]]; then
        bundled="$bundle/Contents/Resources/Cores/$architecture/${name}_libretro.dylib"
        install -m 755 "$cores/${name}_libretro.dylib" "$bundled"
        codesign --force --sign - "$bundled"
    fi
done

cat > "$bundle/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "https://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Handheld Studio</string>
    <key>CFBundleDisplayName</key><string>Handheld Studio</string>
    <key>CFBundleIdentifier</key><string>local.handheld-studio</string>
    <key>CFBundleExecutable</key><string>HandheldStudio</string>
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

codesign --force --sign - --entitlements Resources/HandheldStudio.entitlements "$bundle"
codesign --verify --deep --strict "$bundle"
destination="dist/Handheld Studio.app"
if [[ -e "$destination" ]]; then
    mv "$destination" "$staging/previous.app"
fi
mv "$bundle" "$destination"
printf '%s/%s\n' "$PWD" "$destination"
