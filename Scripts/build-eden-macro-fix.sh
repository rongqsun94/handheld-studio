#!/bin/bash
set -euo pipefail

project_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
cache="$project_dir/.build/eden-macos-network"
source_tree="$cache/source"
build_tree="${1:-$cache/qt}"
revision=58c1e20ee58efa3900ba616207d460886214480b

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

for name in eden-macro-rebase-v0.2.1.patch eden-touch-drag-v0.2.1.patch; do
    patch_file="$project_dir/Scripts/patches/$name"
    if patch -d "$source_tree" -p1 -N --dry-run -i "$patch_file" >/dev/null 2>&1; then
        patch -d "$source_tree" -p1 -N -i "$patch_file"
    elif ! patch -d "$source_tree" -p1 -R --dry-run -i "$patch_file" >/dev/null 2>&1; then
        printf 'The patch %s does not match the pinned source.\n' "$name" >&2
        exit 1
    fi
done

cmake --build "$build_tree" --target yuzu --parallel "${EDEN_BUILD_JOBS:-8}"

output_root="$project_dir/.build/eden-macro-fix"
mkdir -p "$output_root"
stage="$(mktemp -d "$output_root/package.XXXXXX")"
keep=false
trap 'if ! "$keep"; then rm -rf -- "$stage"; fi' EXIT
bundle="$stage/eden.app"
ditto "$build_tree/bin/eden.app" "$bundle"

executable="$bundle/Contents/MacOS/eden"
plist="$bundle/Contents/Info.plist"
lipo -verify_arch arm64 "$executable"
minimum="$(xcrun vtool -arch arm64 -show-build "$executable" | awk '$1 == "minos" { print $2 }')"
if [[ -z "$minimum" ]]; then
    printf 'Could not determine the executable deployment target.\n' >&2
    exit 1
fi
for pair in "CFBundleExecutable eden" "CFBundleIdentifier com.yuzu-emu.yuzu" \
    "CFBundleShortVersionString 0.2.1" "CFBundleVersion 0.2.1" "LSMinimumSystemVersion $minimum"; do
    key="${pair%% *}"
    value="${pair#* }"
    /usr/libexec/PlistBuddy -c "Set :$key $value" "$plist" 2>/dev/null ||
        /usr/libexec/PlistBuddy -c "Add :$key string $value" "$plist"
done

codesign --force --sign - "$bundle/Contents/Frameworks/libMoltenVK.dylib"
codesign --force --sign - "$bundle"
codesign --verify --deep --strict "$bundle"
keep=true
shasum -a 256 "$executable"
printf '%s\n' "$bundle"
