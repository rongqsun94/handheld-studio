#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

root="$PWD"
work="${HANDHELD_DS_MIC_WORK:-$root/.build/ds-microphone-fixture}"
image=docker.io/skylyrac/blocksds@sha256:4beb24adee65fcf352df5c9740ddab752b675fca36868508f325645e6509adb2
if [[ $# -gt 1 || ( $# -eq 1 && "$1" != --verify ) ]]; then
    echo "Usage: $0 [--verify]" >&2
    exit 2
fi
mkdir -p "$work"

export LIMA_HOME="$root/.build/ls"
vm=s
if [[ ! -r "$LIMA_HOME/s/lima.yaml" ]]; then
    vm=ds-mic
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

guest_work="$(limactl shell "$vm" mktemp -d /tmp/handheld-ds-mic.XXXXXX)"
staging=""
verification=""
cleanup() {
    if [[ -n "$staging" ]]; then rm -f -- "$staging"; fi
    if [[ -n "$verification" ]]; then rm -rf -- "$verification"; fi
    limactl shell "$vm" rm -rf -- "$guest_work"
}
trap cleanup EXIT
limactl shell "$vm" tee "$guest_work/microphone.c" < Tests/ds-microphone-guest.c >/dev/null
uid="$(limactl shell "$vm" id -u)"
gid="$(limactl shell "$vm" id -g)"
limactl shell "$vm" sudo nerdctl run --rm --network=none --user "$uid:$gid" \
    --volume "$guest_work:/work" --workdir /work "$image" bash -euc '
        sdk="$BLOCKSDS"
        cc="$WONDERFUL_TOOLCHAIN/toolchain/gcc-arm-none-eabi/bin/arm-none-eabi-gcc"
        "$cc" --version | sed -n "1p"
        "$cc" -D__NDS__ -D__BLOCKSDS__ -DARM9 -mthumb -mcpu=arm946e-s+nofp \
            -O2 -Wall -Wextra -Werror -I"$sdk/libs/libnds/include" \
            -specs="$sdk/sys/crts/ds_arm9.specs" -L"$sdk/libs/libnds/lib" \
            microphone.c -Wl,--start-group -lnds9 -lc -Wl,--end-group -o microphone.elf
        "$sdk/tools/ndstool/ndstool" -c microphone.nds -9 microphone.elf \
            -7 "$sdk/sys/arm7/main_core/arm7_maxmod.elf"
    '

output="$work/microphone.nds"
staging="$(mktemp "$work/microphone.XXXXXX.nds")"
limactl shell "$vm" cat "$guest_work/microphone.nds" > "$staging"
mv "$staging" "$output"
staging=""
shasum -a 256 "$output"

if [[ $# -eq 1 ]]; then
    verification="$(mktemp -d "$work/verify.XXXXXX")"
    packed="$root/dist/Handheld Studio.app/Contents/Resources"
    core_directory="$packed/Cores/$(uname -m)"
    xcrun clang -std=c11 -Wall -Wextra -Werror -O2 -ISources/RetroBridge/include \
        Sources/RetroBridge/RetroBridge.c Tests/ds-microphone-behavior.c -o "$verification/check"
    for core_name in melondsds_libretro melondsds_slot2_libretro; do
        system="$verification/$core_name/system"
        saves="$verification/$core_name/saves"
        mkdir -p "$system" "$saves"
        cartridge=-
        if [[ "$core_name" == melondsds_slot2_libretro ]]; then
            cartridge="$packed/Test Games/varooom-3d.gba"
        fi
        printf '\n%s\n' "$core_name"
        "$verification/check" "$core_directory/$core_name.dylib" "$output" "$cartridge" "$system" "$saves"
    done
fi
