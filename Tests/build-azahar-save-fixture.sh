#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

case "${1:-}" in
    ""|--verify|--romfs) ;;
    *) echo "Usage: $0 [--verify|--romfs]" >&2; exit 2 ;;
esac
if [[ $# -gt 1 ]]; then exit 2; fi

root="$PWD"
default_work="$root/.build/azahar-save-fixture"
if [[ "${1:-}" == --romfs ]]; then default_work="$root/.build/azahar-romfs-state-fixture"; fi
work="${HANDHELD_3DS_SAVE_WORK:-$default_work}"
image=docker.io/devkitpro/devkitarm@sha256:d532dbc32d4ed7412ecf2df2a9710070d0f11a01cc7334e28d102871746533cf
tools_revision=26a73b75d37db9c5be2e6ea172ddfc0c6f278bea
title_id=000400000F57A100
mkdir -p "$work"
work="$(cd "$work" && pwd)"
tools_repo="$work/3dstools"

if ! git -C "$tools_repo" cat-file -e "$tools_revision^{commit}" 2>/dev/null; then
    git init --quiet "$tools_repo"
    git -C "$tools_repo" fetch --depth 1 https://github.com/devkitPro/3dstools.git "$tools_revision"
fi

export LIMA_HOME="$root/.build/ls"
vm=s
if [[ ! -r "$LIMA_HOME/s/lima.yaml" ]]; then
    vm=azahar-save
fi
if [[ ! -r "$LIMA_HOME/$vm/lima.yaml" ]]; then
    limactl start --name="$vm" --tty=false --vm-type=vz --mount-none \
        --cpus=4 --memory=4 --disk=10 --containerd=system template:debian-12
else
    limactl start --tty=false "$vm"
fi

if ! limactl shell "$vm" sudo nerdctl image inspect --mode=native "$image" >/dev/null 2>&1; then
    limactl shell "$vm" sudo nerdctl pull "$image"
fi

scratch="$(mktemp -d "$work/build.XXXXXX")"
guest=""
cleanup() {
    rm -rf -- "$scratch"
    if [[ -n "$guest" ]]; then limactl shell "$vm" rm -rf -- "$guest"; fi
}
trap cleanup EXIT
guest="$(limactl shell "$vm" mktemp -d /tmp/handheld-azahar-save.XXXXXX)"
limactl shell "$vm" tee "$guest/counter.c" < Tests/azahar-save-guest.c >/dev/null
if [[ "${1:-}" == --romfs ]]; then
    limactl shell "$vm" mkdir "$guest/assets"
    python3 - "$scratch" <<'PY'
from pathlib import Path
import random
import sys

work = Path(sys.argv[1])
asset = bytearray(random.Random(355).randbytes(1_048_576))
for counter in range(4):
    position = 32 + 300000 * counter
    asset[position:position + 2] = bytes((0x38 + counter, 0x50 + counter))
(work / "payload.bin").write_bytes(asset)
smdh = bytearray(0x36c0)
smdh[:4] = b"SMDH"
title = "Handheld Studio RomFS Counter".encode("utf-16le")
for index in range(16):
    start = 8 + index * 0x200
    smdh[start:start + len(title)] = title
(work / "counter.smdh").write_bytes(smdh)
PY
    limactl shell "$vm" tee "$guest/assets/payload.bin" < "$scratch/payload.bin" >/dev/null
    limactl shell "$vm" tee "$guest/counter.smdh" < "$scratch/counter.smdh" >/dev/null
fi
uid="$(limactl shell "$vm" id -u)"
gid="$(limactl shell "$vm" id -g)"
limactl shell "$vm" sudo nerdctl run --rm --network=none --user "$uid:$gid" \
    --volume "$guest:/work" --workdir /work "$image" bash -euc '
        compiler_flags=()
        romfs_args=()
        if [[ -d assets ]]; then
            compiler_flags+=(-DHANDHELD_TEST_OPEN_ROMFS)
            romfs_args+=(--smdh=counter.smdh --romfs=assets)
        fi
        "$DEVKITARM/bin/arm-none-eabi-gcc" -O2 -Wall -Wextra -Werror -marm -march=armv6k \
            -mword-relocations -mtune=mpcore -mfloat-abi=hard -mtp=soft -ffunction-sections \
            -fdata-sections -I"$DEVKITPRO/libctru/include" -specs=3dsx.specs \
            -L"$DEVKITPRO/libctru/lib" -Wl,--gc-sections "${compiler_flags[@]}" counter.c -lctru -o counter.elf
        "$DEVKITPRO/tools/bin/3dsxtool" counter.elf counter.3dsx "${romfs_args[@]}"
    '
limactl shell "$vm" cat "$guest/counter.3dsx" > "$scratch/counter.3dsx"

mkdir -p "$scratch/3dstools" "$scratch/objects"
git -C "$tools_repo" archive "$tools_revision" | tar -xf - -C "$scratch/3dstools"
python3 - "$scratch/3dstools/src/CxiBuilder.cpp" <<'PY'
from pathlib import Path
import sys

source = Path(sys.argv[1])
original = source.read_text()
# This pinned cxitool zeroes only the NCCH header's size in the larger extended header.
partial = "memset(&exh, 0, sizeof(hdr));"
assert original.count(partial) == 1
source.write_text(original.replace(partial, "memset(&exh, 0, sizeof(exh));"))
PY
(
    cd "$scratch/3dstools"
    for source in src/blz.c src/polarssl/*.c src/libyaml/*.c; do
        xcrun clang -I. -std=gnu99 -w -O2 -c "$source" -o "$scratch/objects/${source##*/}.o"
    done
    xcrun clang++ -I. -std=gnu++14 -w -O2 '-DPACKAGE_STRING="cxitool"' \
        src/cxitool.cpp src/CxiBuilder.cpp src/CxiSettings.cpp src/CxiExeFS.cpp src/CxiRomFS.cpp \
        src/3dsx_loader.cpp src/crypto.cpp src/YamlReader.cpp "$scratch"/objects/*.o -o "$scratch/cxitool"
)
"$scratch/cxitool" --name HHSave --code CTR-HB-HH3D --tid "$title_id" \
    "$scratch/counter.3dsx" "$scratch/counter.cxi"
python3 - "$scratch" "$title_id" <<'PY'
from pathlib import Path
import struct
import sys

working = Path(sys.argv[1])
content = (working / "counter.cxi").read_bytes()
unit = 0x200
assert content[0x100:0x104] == b"NCCH" and content[0x18F] & 4
assert struct.unpack_from("<I", content, 0x104)[0] * unit == len(content)
assert struct.unpack_from("<Q", content, 0x118)[0] == int(sys.argv[2], 16)
cartridge = bytearray(0x4000)
cartridge[0x100:0x104] = b"NCSD"
struct.pack_into("<I", cartridge, 0x104, (len(cartridge) + len(content)) // unit)
struct.pack_into("<II", cartridge, 0x120, len(cartridge) // unit, len(content) // unit)
cartridge[0x108:0x110] = cartridge[0x190:0x198] = content[0x108:0x110]
(working / "counter.cci").write_bytes(cartridge + content)
PY

for format in 3dsx cxi cci; do mv "$scratch/counter.$format" "$work/counter.$format"; done
shasum -a 256 "$work/counter.cxi" "$work/counter.cci"

if [[ "${1:-}" == --verify ]]; then
    core="$root/dist/Handheld Studio.app/Contents/Resources/Cores/$(uname -m)/azahar_states_libretro.dylib"
    xcrun clang -std=c11 -Wall -Wextra -Werror -O2 -ISources/RetroBridge/include \
        Sources/RetroBridge/RetroBridge.c Tests/azahar-save-behavior.c -o "$scratch/check"
    for profile in a b; do mkdir -p "$scratch/$profile/system" "$scratch/$profile/saves"; done
    "$scratch/check" --isolation "$core" "$work/counter.cci" \
        "$scratch/a/system" "$scratch/a/saves" "$scratch/b/system" "$scratch/b/saves"
    "$scratch/check" "$core" "$work/counter.cxi" "$scratch/a/system" "$scratch/a/saves" 1
    "$scratch/check" "$core" "$work/counter.cxi" "$scratch/b/system" "$scratch/b/saves" 2
fi
