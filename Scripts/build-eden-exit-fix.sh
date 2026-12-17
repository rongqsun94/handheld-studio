#!/bin/bash
set -euo pipefail

project_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
cache="$project_dir/.build/eden-macos-network"
source_tree="$cache/source"
variant="${1:-standard}"
build_tree="${2:-$cache/qt}"
revision=58c1e20ee58efa3900ba616207d460886214480b

case "$variant" in
    standard) app_name='Eden Exit Fix'; bundle_name=eden; bundle_id=com.yuzu-emu.yuzu ;;
    graphics) app_name='Eden Graphics'; bundle_name=eden; bundle_id=com.yuzu-emu.yuzu ;;
    local) app_name='Eden Local'; bundle_name='Eden LDN'; bundle_id=app.handheldstudio.eden-ldn ;;
    *) printf 'Usage: %s [standard|graphics|local] [configured Qt build directory]\n' "$0" >&2; exit 2 ;;
esac

if [[ "$(uname -m)" != arm64 ]]; then
    printf 'This build recipe targets Apple Silicon.\n' >&2
    exit 1
fi
if [[ -f "$source_tree/GIT-COMMIT" ]]; then
    actual_revision="$(cat "$source_tree/GIT-COMMIT")"
else
    actual_revision="$(git -C "$source_tree" rev-parse HEAD 2>/dev/null || true)"
fi
if [[ "$actual_revision" != "$revision" || ! -f "$build_tree/CMakeCache.txt" ]] ||
    [[ "$(sed -n 's/^CMAKE_HOME_DIRECTORY:INTERNAL=//p' "$build_tree/CMakeCache.txt")" != "$source_tree" ]]; then
    printf 'Prepare the pinned Eden source and configured Qt build in Tests/eden-native-build.md.\n' >&2
    exit 1
fi

set_patch() {
    local name="$1" desired="$2" patch_file
    local -a change inverse
    patch_file="$project_dir/Scripts/patches/$name-v0.2.1.patch"
    # Without -f, BSD patch automatically flips the direction of an already applied hunk.
    change=(-f)
    inverse=(-f -R)
    if [[ "$desired" == absent ]]; then
        change=(-f -R)
        inverse=(-f)
    fi
    if patch -d "$source_tree" -p1 -F 0 "${change[@]}" --dry-run -i "$patch_file" >/dev/null 2>&1; then
        patch -d "$source_tree" -p1 -F 0 "${change[@]}" -i "$patch_file"
    elif ! patch -d "$source_tree" -p1 -F 0 "${inverse[@]}" --dry-run -i "$patch_file" >/dev/null 2>&1; then
        printf 'The patch %s does not match the pinned source.\n' "$patch_file" >&2
        exit 1
    fi
}

# Share graphics, touch, and exit fixes across variants. Only companion bundles
# use the custom networking and profile support.
network=absent
if [[ "$variant" != standard ]]; then network=present; fi
set_patch eden-macos-network "$network"
set_patch eden-macos-network-cli "$network"
set_patch eden-macos-isolated-profile "$network"
set_patch eden-macro-rebase present
set_patch eden-touch-drag present
set_patch eden-debug-output-exit present
set_patch eden-macos-qt-exit present
set_patch eden-macos-swapchain present
set_patch eden-gpu-counter-mapping present
set_patch eden-pipeline-cache-recovery present
set_patch eden-palma-application-section present

cmake --build "$build_tree" --target yuzu --parallel "${EDEN_BUILD_JOBS:-8}"

output_root="$project_dir/.build/eden-exit-fix"
mkdir -p "$output_root"
stage="$(mktemp -d "$output_root/$variant.XXXXXX")"
keep=false
trap 'if ! "$keep"; then rm -rf -- "$stage"; fi' EXIT
bundle="$stage/$app_name.app"
ditto "$build_tree/bin/eden.app" "$bundle"
install -m 644 "$source_tree/LICENSE.txt" "$bundle/Contents/Resources/Eden-LICENSE.txt"

executable="$bundle/Contents/MacOS/eden"
plist="$bundle/Contents/Info.plist"
lipo -verify_arch arm64 "$executable"
minimum="$(xcrun vtool -arch arm64 -show-build "$executable" | awk '$1 == "minos" { print $2 }')"
if [[ -z "$minimum" ]]; then
    printf 'Could not determine the executable deployment target.\n' >&2
    exit 1
fi
for pair in "CFBundleExecutable eden" "CFBundleName $bundle_name" "CFBundleIdentifier $bundle_id" \
    "CFBundleShortVersionString 0.2.1" "CFBundleVersion 0.2.1" "LSMinimumSystemVersion $minimum"; do
    key="${pair%% *}"
    value="${pair#* }"
    /usr/libexec/PlistBuddy -c "Set :$key $value" "$plist" 2>/dev/null ||
        /usr/libexec/PlistBuddy -c "Add :$key string $value" "$plist"
done
/usr/libexec/PlistBuddy -c 'Add :HandheldStudioEdenExitFix bool true' "$plist"
/usr/libexec/PlistBuddy -c 'Add :HandheldStudioEdenQtExitFix bool true' "$plist"
/usr/libexec/PlistBuddy -c 'Add :HandheldStudioEdenPipelineCacheRecovery bool true' "$plist"

codesign --force --sign - "$bundle/Contents/Frameworks/libMoltenVK.dylib"
codesign --force --sign - "$bundle"
codesign --verify --deep --strict "$bundle"
keep=true
shasum -a 256 "$executable"
printf '%s\n' "$bundle"
