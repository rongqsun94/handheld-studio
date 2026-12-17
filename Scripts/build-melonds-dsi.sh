#!/bin/bash
set -euo pipefail

project_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ "$(uname -s)" != Darwin || "$(uname -m)" != arm64 ]]; then
    printf '%s\n' 'The melonDS DSi companion build requires an Apple Silicon Mac.' >&2
    exit 1
fi

revision=068ef39083b4983819ee4ee25c748ff4be59f049
archive_sha=21024840bd0ab2c665650de1ca7237bb41e186c0a9d8e825ba00ce37a70f6b2e
archive_url="https://codeload.github.com/melonDS-emu/melonDS/tar.gz/$revision"
dependency_patch="$project_dir/Scripts/patches/melonds-dsi-companion.patch"
patch_sha="$(shasum -a 256 "$dependency_patch" | cut -d ' ' -f 1)"
cache_dir="$project_dir/.build/melonds-dsi-companion"
archive="$cache_dir/melonds-068ef390.tar.gz"
build_dir="$cache_dir/$revision-$patch_sha"
source="$build_dir/source"
output="${MELONDS_DSI_OUTPUT_DIR:-$project_dir/dist/Engines}"
minimum_macos=27.2
mkdir -p "$cache_dir" "$build_dir" "$output"
staging="$(mktemp -d "$cache_dir/package.XXXXXX")"
trap 'rm -rf -- "$staging"' EXIT

qt="${MELONDS_DSI_QT_ROOT:-$project_dir/.build/azahar-uds-fix/qt/externals/qt/6.10.3/macos}"
if [[ ! -x "$qt/bin/macdeployqt" && -z "${MELONDS_DSI_QT_ROOT:-}" ]]; then qt="$(brew --prefix qt@6)"; fi
if [[ ! -x "$qt/bin/macdeployqt" ]]; then
    printf '%s\n' 'Set MELONDS_DSI_QT_ROOT to an installed Qt 6 SDK containing macdeployqt and Qt Multimedia.' >&2
    exit 1
fi
if ! command -v pkg-config >/dev/null; then
    printf '%s\n' 'Install the build dependencies with brew install pkgconf sdl2 libarchive enet zstd faad2.' >&2
    exit 1
fi
archive_prefix="$(brew --prefix libarchive)"
sdl_prefix="$(brew --prefix sdl2)"
export PKG_CONFIG_PATH="$archive_prefix/lib/pkgconfig:$sdl_prefix/lib/pkgconfig${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"
if ! pkg-config --exists sdl2 libarchive libenet libzstd faad2; then
    printf '%s\n' 'Install the build dependencies with brew install sdl2 libarchive enet zstd faad2.' >&2
    exit 1
fi

if [[ ! -f "$archive" ]]; then
    curl --fail --location --retry 2 "$archive_url" --output "$staging/source.tar.gz"
    printf '%s  %s\n' "$archive_sha" "$staging/source.tar.gz" | shasum -a 256 -c -
    mv "$staging/source.tar.gz" "$archive"
fi
printf '%s  %s\n' "$archive_sha" "$archive" | shasum -a 256 -c -
if [[ ! -d "$source" ]]; then
    mkdir "$staging/source"
    tar -xf "$archive" -C "$staging/source" --strip-components 1
    patch --batch --directory "$staging/source" -p1 < "$dependency_patch"
    mv "$staging/source" "$source"
fi

cmake -S "$source" -B "$build_dir/build" \
    -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_ARCHITECTURES=arm64 \
    -DCMAKE_OSX_DEPLOYMENT_TARGET="$minimum_macos" -DCMAKE_PREFIX_PATH="$qt;$archive_prefix" \
    -DCMAKE_POLICY_VERSION_MINIMUM=3.5 -DENABLE_LTO_RELEASE=OFF -DENABLE_GDBSTUB=OFF
cmake --build "$build_dir/build" --target melonDS --parallel "${MELONDS_DSI_BUILD_JOBS:-6}"

bundle="$staging/melonDS DSi.app"
/usr/bin/ditto "$build_dir/build/melonDS.app" "$bundle"
"$qt/bin/macdeployqt" "$bundle" -always-overwrite -no-strip -libpath="$qt/lib"
frameworks="$bundle/Contents/Frameworks"
plugins="$bundle/Contents/PlugIns"
test -f "$plugins/platforms/libqcocoa.dylib"
test -f "$plugins/multimedia/libdarwinmediaplugin.dylib"
test -f "$plugins/imageformats/libqjpeg.dylib"

# Current Homebrew SDL2 is a compatibility library that loads SDL3 at runtime.
# macdeployqt only finds linked libraries, so include the loader's adjacent fallback.
if strings "$frameworks/libSDL2-2.0.0.dylib" | grep -F '@loader_path/libSDL3.dylib' >/dev/null; then
    install -m 755 "$(brew --prefix sdl3)/lib/libSDL3.dylib" "$frameworks/libSDL3.dylib"
    install_name_tool -id '@loader_path/libSDL3.dylib' "$frameworks/libSDL3.dylib"
fi

info="$bundle/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string org.handheldstudio.melonds-dsi "$info"
plutil -insert CFBundleDisplayName -string 'melonDS DSi' "$info"
plutil -insert LSMinimumSystemVersion -string "$minimum_macos" "$info"
plutil -insert HandheldStudioDSICompanionVersion -integer 1 "$info"
plutil -remove CFBundleDocumentTypes "$info"
install -m 644 "$source/LICENSE" "$bundle/Contents/Resources/melonDS-LICENSE.txt"
install -m 644 "$source/freebios/drastic_bios_readme.txt" "$bundle/Contents/Resources/FreeBIOS-LICENSE.txt"
printf 'melonDS upstream %s\nhttps://github.com/melonDS-emu/melonDS/tree/%s\n' "$revision" "$revision" \
    > "$bundle/Contents/Resources/Upstream Source.txt"

find "$frameworks" "$plugins" -type f -name '*.dylib' -print0 | while IFS= read -r -d '' binary; do
    codesign --force --sign - "$binary"
done
find "$frameworks" -depth -type d -name '*.framework' -print0 | while IFS= read -r -d '' framework; do
    codesign --force --sign - "$framework"
done
entitlements="$staging/media-entitlements.plist"
cat > "$entitlements" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>com.apple.security.device.camera</key>
    <true/>
    <key>com.apple.security.device.audio-input</key>
    <true/>
</dict>
</plist>
PLIST
codesign --force --sign - --entitlements "$entitlements" "$bundle"
codesign --verify --deep --strict "$bundle"
lipo -verify_arch arm64 "$bundle/Contents/MacOS/melonDS"

final="$output/melonDS DSi.app"
if [[ -e "$final" || -L "$final" ]]; then mv "$final" "$staging/previous.app"; fi
if ! mv "$bundle" "$final"; then
    if [[ -e "$staging/previous.app" ]]; then mv "$staging/previous.app" "$final"; fi
    exit 1
fi
printf '%s\n' "$final"
