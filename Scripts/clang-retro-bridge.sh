#!/bin/bash
set -euo pipefail

bridge="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../Sources/RetroBridge" && pwd)"
for argument in "$@"; do
    case "$argument" in
        -DHANDHELD_NATIVE_OPENGL|-DHANDHELD_NATIVE_OPENGL=*)
            set -- "$@" -framework IOSurface -framework CoreFoundation
            break
            ;;
    esac
done
exec xcrun clang -I "$bridge/include" \
    "$bridge/RetroAudio.c" \
    "$bridge/RetroBridge.c" \
    "$bridge/RetroContent.c" \
    "$bridge/RetroCore.c" \
    "$bridge/RetroCheats.c" \
    "$bridge/RetroDSWiFi.c" \
    "$bridge/RetroEnvironment.c" \
    "$bridge/RetroHardware.c" \
    "$bridge/RetroInput.c" \
    "$bridge/RetroLaunch.c" \
    "$bridge/RetroPeripherals.c" \
    "$bridge/RetroPersistence.c" \
    "$bridge/RetroVideo.c" \
    "$@"
