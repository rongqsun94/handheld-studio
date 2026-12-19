#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ $# -gt 1 ]]; then
    echo 'Usage: Scripts/check-metal-presentation.sh [REPORT_DIRECTORY]' >&2
    exit 2
fi

reports="${1:-.build/performance}"
mkdir -p "$reports"
scratch="$(mktemp -d "$reports/.metal-presentation.XXXXXX")"
cleanup() {
    for item in module.modulemap probe report.json; do
        [[ ! -f "$scratch/$item" ]] || unlink "$scratch/$item"
    done
    rmdir "$scratch"
}
trap cleanup EXIT
cat > "$scratch/module.modulemap" <<MODULE
module RetroBridge {
    header "$PWD/Sources/RetroBridge/include/RetroBridge.h"
    export *
}
MODULE

xcrun --sdk macosx swiftc -O -I "$scratch" Scripts/check-metal-presentation.swift \
    Sources/StudioCoreSupport/{RetroMedia,RetroButton}.swift -o "$scratch/probe"
"$scratch/probe" "${HANDHELD_METAL_FRAMES:-600}" "${HANDHELD_METAL_WARM_UP:-100}" >"$scratch/report.json"
mv "$scratch/report.json" "$reports/metal-presentation.json"
echo "Wrote $reports/metal-presentation.json"
