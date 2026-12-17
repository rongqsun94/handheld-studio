#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

root="$PWD"
work="${HANDHELD_PICA_WORK:-$root/.build/azahar-pica-verification}"
revision=be2001fee08cf8ec7d3366e095e83f6f75da8942
image=docker.io/devkitpro/devkitarm@sha256:d532dbc32d4ed7412ecf2df2a9710070d0f11a01cc7334e28d102871746533cf
source="$root/.build/3ds-local-homebrew-source"
mkdir -p "$work/fixtures"

if ! git -C "$source" cat-file -e "$revision^{commit}" 2>/dev/null; then
    source="$work/examples"
    git init --quiet "$source"
    if ! git -C "$source" cat-file -e "$revision^{commit}" 2>/dev/null; then
        git -C "$source" fetch --depth 1 https://github.com/devkitPro/3ds-examples.git "$revision"
    fi
fi

export LIMA_HOME="$root/.build/ls"
vm=s
if [[ ! -r "$LIMA_HOME/s/lima.yaml" ]]; then
    vm=pica
fi
if [[ ! -r "$LIMA_HOME/$vm/lima.yaml" ]]; then
    limactl start --name="$vm" --tty=false --vm-type=vz --mount-none \
        --cpus=4 --memory=4 --disk=10 --containerd=system template:debian-12
else
    limactl start --tty=false "$vm"
fi

if ! limactl shell "$vm" sudo nerdctl image inspect "$image" >/dev/null 2>&1; then
    if ! limactl shell "$vm" sudo nerdctl pull "$image" >"$work/docker-pull.log" 2>&1; then
        tail -30 "$work/docker-pull.log" >&2
        exit 1
    fi
fi

guest_work="$(limactl shell "$vm" mktemp -d /tmp/handheld-pica.XXXXXX)"
state_work=""
cleanup() {
    if [[ -n "$state_work" ]]; then rm -rf -- "$state_work"; fi
    limactl shell "$vm" rm -rf -- "$guest_work"
}
trap cleanup EXIT
git -C "$source" archive "$revision" graphics/gpu/textured_cube graphics/gpu/normal_mapping \
    | limactl shell "$vm" tar -x -C "$guest_work"
uid="$(limactl shell "$vm" id -u)"
gid="$(limactl shell "$vm" id -g)"
limactl shell "$vm" sudo nerdctl run --rm --network=none --user "$uid:$gid" \
    --volume "$guest_work:/work" --workdir /work "$image" bash -euc '
        "$DEVKITARM/bin/arm-none-eabi-gcc" --version | sed -n "1p"
        make -j4 -C graphics/gpu/textured_cube
        make -j4 -C graphics/gpu/normal_mapping
    '

for scene in textured_cube normal_mapping; do
    output="$work/fixtures/$scene.3dsx"
    limactl shell "$vm" cat "$guest_work/graphics/gpu/$scene/$scene.3dsx" >"$output.part"
    mv "$output.part" "$output"
done
shasum -a 256 "$work/fixtures/textured_cube.3dsx" "$work/fixtures/normal_mapping.3dsx"

audit="$root/dist/Handheld Studio.app/Contents/Helpers/HandheldAudit"
if [[ -x "$audit" ]]; then
    "$audit" --boot "$work/fixtures/textured_cube.3dsx" "$work/fixtures/normal_mapping.3dsx" >"$work/software-audit.json"
    python3 - "$work/software-audit.json" <<'PY'
import json
from pathlib import Path
import sys

for entry in json.loads(Path(sys.argv[1]).read_text())["files"]:
    result = entry["boot"]
    assert result["status"] == "rendered", result
    assert (result["width"], result["height"]) == (400, 480), result
    assert result["distinctFrames"] >= 3, result
    print(f"PASS {Path(entry['path']).name}: {result['distinctFrames']} different sampled frames on {result['coreVersion']}")
PY
fi

state_core="$root/dist/Handheld Studio.app/Contents/Resources/Cores/$(uname -m)/azahar_states_libretro.dylib"
if [[ -r "$state_core" ]]; then
    state_work="$(mktemp -d "$work/state.XXXXXX")"
    xcrun clang -std=c11 -Wall -Wextra -Werror -O2 \
        -I "$root/Sources/RetroBridge/include" "$root/Sources/RetroBridge/RetroBridge.c" \
        "$root/Tests/azahar-pica-state.c" -o "$state_work/check"
    for scene in textured_cube normal_mapping; do
        mkdir -p "$state_work/$scene/system" "$state_work/$scene/saves"
        "$state_work/check" "$state_core" "$work/fixtures/$scene.3dsx" \
            "$state_work/$scene/system" "$state_work/$scene/saves"
    done
fi
