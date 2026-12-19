#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ $# -gt 1 ]]; then
    echo 'Usage: Scripts/check-performance.sh [REPORT_DIRECTORY]' >&2
    exit 2
fi

reports="${1:-.build/performance}"
fixtures=.build/fixtures
cores="${HANDHELD_PERF_CORE_DIR:-Cores/$(uname -m)}"
vulkan="${HANDHELD_PERF_VULKAN_LIBRARY:-dist/Handheld Studio.app/Contents/Frameworks/libMoltenVK.dylib}"
mkdir -p "$reports"

python3 Scripts/fetch-fixtures.py \
    --fixture varooom-3d.gba --fixture quina.nds --fixture 2048-3ds.3dsx --fixture minesweeper.cia
swift build -c release --product HandheldAudit
audit="$(swift build -c release --show-bin-path)/HandheldAudit"

sample() {
    local name="$1"
    shift
    local pending
    pending=$(mktemp "$reports/.${name}.XXXXXX")
    if "$audit" --performance --frames "${HANDHELD_PERF_FRAMES:-600}" \
        --warm-up "${HANDHELD_PERF_WARM_UP:-120}" "$@" >"$pending" 2>"$reports/$name.stderr"; then
        mv "$pending" "$reports/$name.json"
        echo "Wrote $reports/$name.json"
    else
        unlink "$pending"
        cat "$reports/$name.stderr" >&2
        return 1
    fi
}

core_variant() {
    local name
    for name; do
        if [[ -r "$cores/$name" ]]; then
            printf '%s\n' "$cores/$name"
            return 0
        fi
    done
    printf 'Missing performance core in %s. Tried %s.\n' "$cores" "$*" >&2
    return 1
}

mgba=$(core_variant mgba_cheats_libretro.dylib mgba_libretro.dylib)
melonds=$(core_variant melondsds_unified_libretro.dylib melondsds_clock_libretro.dylib melondsds_libretro.dylib)
azahar=$(core_variant azahar_vulkan_libretro.dylib azahar_states_libretro.dylib azahar_libretro.dylib)
sample gba-varooom --core "$mgba" --scenario buttons "$fixtures/varooom-3d.gba"
sample ds-quina --core "$melonds" --scenario quina --interpreter "$fixtures/quina.nds"
sample 3ds-2048-software-idle --core "$azahar" --scenario idle "$fixtures/2048-3ds.3dsx"
sample 3ds-minesweeper-software --core "$azahar" --scenario minesweeper "$fixtures/minesweeper.cia"

if [[ -r "$vulkan" && -r "$cores/azahar_vulkan_libretro.dylib" ]]; then
    sample 3ds-minesweeper-vulkan-2x --core "$cores/azahar_vulkan_libretro.dylib" \
        --scenario minesweeper --vulkan "$vulkan" --scale 2 "$fixtures/minesweeper.cia"
else
    echo 'Skipped 3DS Vulkan. Supply the Azahar Vulkan core and the MoltenVK library to measure it.' >&2
fi
