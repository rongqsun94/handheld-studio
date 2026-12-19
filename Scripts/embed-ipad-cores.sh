#!/bin/bash
set -euo pipefail

# Xcode's noninteractive shell does not include Homebrew paths.
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
root="$(cd "$(dirname "$0")/.." && pwd)"
source "$root/Scripts/ipad-core-contract.sh"
core_build="$root/.build/ipad-cores/Frameworks/$PLATFORM_NAME"
"$root/Scripts/build-ipad-cores.sh" "$PLATFORM_NAME" "$core_build"

destination="$TARGET_BUILD_DIR/$FRAMEWORKS_FOLDER_PATH"
mkdir -p "$destination"
for name in MGBA MelonDS; do
    source="$core_build/$name.framework"
    embedded="$destination/$name.framework"
    ditto "$source" "$embedded"
    if [[ ${CODE_SIGNING_ALLOWED:-NO} == YES && -n ${EXPANDED_CODE_SIGN_IDENTITY:-} ]]; then
        codesign --force --sign "$EXPANDED_CODE_SIGN_IDENTITY" --timestamp=none "$embedded"
    fi
    # With Xcode signing disabled, ditto preserves the builder's ad-hoc signature.
    verify_ipad_core_framework "$PLATFORM_NAME" "$name" "$embedded"
done
