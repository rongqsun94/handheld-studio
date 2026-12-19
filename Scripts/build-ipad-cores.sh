#!/bin/bash
set -euo pipefail

if [[ $# -ne 2 || ( $1 != iphoneos && $1 != iphonesimulator ) ]]; then
    printf 'Usage: %s <iphoneos|iphonesimulator> OUTPUT_DIR\n' "$0" >&2
    exit 2
fi

sdk=$1
mkdir -p "$2"
output="$(cd "$2" && pwd)"
root="$(cd "$(dirname "$0")/.." && pwd)"
source "$root/Scripts/ipad-core-contract.sh"
if ! (cd "$root" && shasum -a 256 --check --quiet Scripts/ipad-core-state-inputs.sha256); then
    printf 'The iPad core inputs changed. Revalidate saved states before accepting the new inputs or assigning new format IDs.\n' >&2
    exit 1
fi
cache="$root/.build/ipad-cores/$sdk"
mkdir -p "$cache"
exec 9>"$cache/build.lock"
/usr/bin/lockf 9
patches="$root/Scripts/patches"
minimum_ios=17.0
jobs="${HANDHELD_BUILD_JOBS:-6}"
sdk_path="$(xcrun --sdk "$sdk" --show-sdk-path)"
if [[ "$sdk" == iphoneos ]]; then
    platform=iPhoneOS
else
    platform=iPhoneSimulator
fi

# Use the desktop forks and patches so save files and emulator behavior stay compatible.
providers="$root/Scripts/native-core-manifests"
mgba_revision=0756cfb071bf1031b60777cfa02efa360a015c32
melonds_revision=f394adbacb5722ee97c1b37c8064da9a25818310
engine_revision=16f127dbb587a73371827ce79689c5d237c4b59b
desktop_deps="$root/.build/melonds-build/_deps"

matches_patched_source() (
    local source_dir=$1 revision=$2 patch index
    shift 2
    if [[ $# -eq 0 ]]; then
        git -C "$source_dir" diff --quiet "$revision" --
        return
    fi
    # Verify warm source against the declared patches without another checkout.
    index="$(mktemp "$source_dir/.git/handheld-state-index.XXXXXXXX")" || return 1
    trap 'rm -f -- "$index"' EXIT
    rm -- "$index" || return 1
    export GIT_INDEX_FILE="$index"
    git -C "$source_dir" read-tree "$revision" || return 1
    for patch in "$@"; do
        git -C "$source_dir" apply --cached "$patch" || return 1
    done
    git -C "$source_dir" diff --quiet --
)

prepare_source() {
    local source_dir=$1 upstream=$2 revision=$3 reference=$4
    shift 4
    local stamp="$source_dir/.git/handheld-ipad-source" expected patch
    expected=$({ printf '%s\n' "$revision"; for patch in "$@"; do shasum -a 256 < "$patch"; done; } | shasum -a 256)
    if [[ -f "$stamp" && "$(cat "$stamp")" == "$expected" &&
          "$(git -C "$source_dir" rev-parse HEAD)" == "$revision" ]] &&
       matches_patched_source "$source_dir" "$revision" "$@"; then
        return
    fi
    mkdir -p "$source_dir"
    git -C "$source_dir" init --quiet
    if ! git -C "$source_dir" cat-file -e "$revision^{commit}" 2>/dev/null; then
        # Copy the exact upstream object from a desktop cache when it is available.
        # The remote URL keeps this build independent of any prior desktop build.
        if [[ -d "$reference/.git" ]] && git -C "$reference" cat-file -e "$revision^{commit}" 2>/dev/null; then
            upstream=$reference
        fi
        git -C "$source_dir" fetch --quiet --depth 1 --no-tags "$upstream" "$revision"
    fi
    # Only reset checkouts created by this script in the ignored build directory.
    git -C "$source_dir" checkout --quiet --detach --force "$revision"
    for patch in "$@"; do
        git -C "$source_dir" apply "$patch"
    done
    printf '%s\n' "$expected" > "$stamp"
}

mgba_source="$cache/mgba-source"
mgba_build="$cache/mgba-build"
prepare_source "$mgba_source" https://github.com/libretro/mgba.git "$mgba_revision" \
    "$root/.build/mgba-cheats-source" \
    "$patches/mgba-cheat-reset.patch" "$patches/mgba-mbc3-rtc.patch" \
    "$patches/mgba-gba-rtc-tail.patch" "$patches/mgba-gba-rtc-save.patch" \
    "$patches/mgba-mbc3-carry.patch" "$patches/mgba-native-manifest.patch"

common_flags=(
    -DCMAKE_SYSTEM_NAME=iOS "-DCMAKE_OSX_SYSROOT=$sdk_path"
    -DCMAKE_OSX_ARCHITECTURES=arm64 "-DCMAKE_OSX_DEPLOYMENT_TARGET=$minimum_ios"
    -DCMAKE_BUILD_TYPE=Release
)
SDKROOT="$sdk_path" cmake -S "$mgba_source" -B "$mgba_build" "${common_flags[@]}" \
    "-DHANDHELD_STUDIO_CORE_MANIFEST_SOURCE=$providers/mgba-ipad.c" \
    -DLIBMGBA_ONLY=ON -DBUILD_LIBRETRO=ON
cmake --build "$mgba_build" --parallel "$jobs" --target mgba_libretro

melonds_source="$cache/melonds-source"
melonds_build="$cache/melonds-build"
melonds_deps="$melonds_build/_deps"
prepare_source "$melonds_source" https://github.com/JesseTG/melonds-ds.git "$melonds_revision" \
    "$root/.build/melonds-source" \
    "$patches/melonds-host-clock.patch" \
    "$patches/melonds-secure-area.patch" "$patches/melonds-optional-pcap.patch" \
    "$patches/melonds-native-manifest.patch"
prepare_source "$melonds_deps/melonds-src" https://github.com/JesseTG/melonDS.git "$engine_revision" \
    "$desktop_deps/melonds-src" \
    "$patches/melonds-secure-area-engine.patch" "$patches/melonds-gpu-brightness-reset.patch"

# Expand the upstream short commits and release tags to immutable commit IDs.
while read -r dependency repository revision; do
    prepare_source "$melonds_deps/$dependency-src" "$repository" "$revision" "$desktop_deps/$dependency-src"
done <<'DEPS'
libretro-common https://github.com/libretro/libretro-common.git fa8a1b572a444fcb552007019f8caf68281108aa
embed-binaries https://github.com/andoalon/embed-binaries.git 078b62beba97e8192c99bfb16d5e17220cfc7598
glm https://github.com/g-truc/glm.git 6f14f4792a0cde5d0cf2c910506724d61cb95834
libslirp https://github.com/JesseTG/libslirp-mirror.git e61dbd459c8c06607b3a84694489427e8ec60f17
pntr https://github.com/robloach/pntr.git a47fe167703b0ac3bfad00785b20b0dce6712509
fmt https://github.com/fmtlib/fmt.git 1be298e1bd68957e4cd352e1f676f00e07dcfb57
yamc https://github.com/yohhoy/yamc.git 4e015a7e8eb0d61c34e6928676c8c78881a72d73
span-lite https://github.com/martinmoene/span-lite.git f63fe2974943b5f555b928b10d910e457fbb93d4
date https://github.com/HowardHinnant/date.git 179a6b921ccd6179b5b04dce812a89f71a51b4df
zlib https://github.com/madler/zlib.git da607da739fa6047df13e66a2af6b8bec7c2a498
DEPS

# Disable direct network capture because the iPhone SDK has no libpcap headers.
cmake -S "$melonds_source" -B "$melonds_build" "${common_flags[@]}" \
    "-DHANDHELD_STUDIO_CORE_MANIFEST_SOURCE=$providers/melonds-ipad.c" \
    -DFETCHCONTENT_FULLY_DISCONNECTED=ON "-DMELONDS_REPOSITORY_TAG=$engine_revision" \
    -DENABLE_OPENGL=OFF -DENABLE_COMPUTE_RENDERER=OFF -DENABLE_JIT=OFF \
    -DENABLE_DYNAMIC=OFF -DBUILD_AS_SHARED_LIBRARY=ON
cmake --build "$melonds_build" --parallel "$jobs" --target melondsds_libretro

package_framework() {
    local name=$1 version=$2 binary=$3 license=$4
    local framework="$output/$name.framework"
    local build_id
    verify_ipad_core_binary "$sdk" "$name" "$binary"
    build_id="$(shasum -a 256 < "$binary")"
    build_id="${build_id%% *}"
    mkdir -p "$framework"
    install -m 755 "$binary" "$framework/$name"
    install -m 644 "$license" "$framework/LICENSE.txt"
    xcrun install_name_tool -id "@rpath/$name.framework/$name" "$framework/$name"
    cat > "$framework/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>$name</string>
    <key>CFBundleIdentifier</key><string>com.handheldstudio.cores.$name</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleName</key><string>$name</string>
    <key>CFBundlePackageType</key><string>FMWK</string>
    <key>CFBundleShortVersionString</key><string>$version</string>
    <key>CFBundleSupportedPlatforms</key><array><string>$platform</string></array>
    <key>CFBundleVersion</key><string>1</string>
    <key>HandheldCoreBuildID</key><string>$build_id</string>
    <key>MinimumOSVersion</key><string>$minimum_ios</string>
</dict>
</plist>
PLIST
    # The app's Embed Frameworks build phase can replace this ad-hoc signature.
    codesign --force --sign - "$framework"
    verify_ipad_core_framework "$sdk" "$name" "$framework"
}

package_framework MGBA 0.11.0 "$mgba_build/mgba_libretro.dylib" "$mgba_source/LICENSE"
melonds_binary="$(find "$melonds_build" -name melondsds_libretro.dylib -type f -print -quit)"
if [[ -z "$melonds_binary" ]]; then
    printf 'melonDS DS did not produce its libretro dynamic library.\n' >&2
    exit 1
fi
package_framework MelonDS 1.4.0 "$melonds_binary" "$melonds_build/melondsds-LICENSE.txt"

printf 'Staged %s core frameworks in %s\n' "$sdk" "$output"
