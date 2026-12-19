#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

image=docker.io/devkitpro/devkitarm@sha256:d532dbc32d4ed7412ecf2df2a9710070d0f11a01cc7334e28d102871746533cf
if [[ $# -eq 1 && "$1" == --toolchain-image ]]; then
    printf '%s\n' "$image"
    exit 0
fi

if [[ $# -gt 1 || ( $# -eq 1 && "$1" != --public-example ) ]]; then
    echo "Usage: $0 [--public-example|--toolchain-image]" >&2
    exit 2
fi

root="$PWD"
work="$root/.build/azahar-stereo-fixture"
revision=be2001fee08cf8ec7d3366e095e83f6f75da8942
example=graphics/gpu/stereoscopic_2d
mkdir -p "$work"
scratch="$(mktemp -d "$work/build.XXXXXX")"
vm_work=""
cleanup() {
    rm -rf -- "$scratch"
    if [[ -n "$vm_work" ]]; then limactl shell "$vm" rm -rf -- "$vm_work"; fi
}
trap cleanup EXIT

cp Tests/azahar-stereo-guest.c "$scratch/stereo.c"
if [[ $# -eq 1 ]]; then
    source="$root/.build/3ds-local-homebrew-source"
    if ! git -C "$source" cat-file -e "$revision^{commit}" 2>/dev/null; then
        source="$work/examples"
        git init --quiet "$source"
        if ! git -C "$source" cat-file -e "$revision^{commit}" 2>/dev/null; then
            git -C "$source" fetch --depth 1 https://github.com/devkitPro/3ds-examples.git "$revision"
        fi
    fi
    git -C "$source" archive "$revision" "$example" | tar -xf - -C "$scratch"
fi

build_command='set -euo pipefail
    compiler="${DEVKITARM:-$DEVKITPRO/devkitARM}/bin/arm-none-eabi-gcc"
    flags=(-O2 -marm -march=armv6k -mword-relocations -mtune=mpcore -mfpu=vfp -mfloat-abi=hard
           -mtp=soft -ffunction-sections -fdata-sections -I"$DEVKITPRO/libctru/include")
    "$compiler" "${flags[@]}" -Wall -Wextra -Werror -c stereo.c -o stereo.o
    "$compiler" "${flags[@]}" -specs=3dsx.specs -Wl,--gc-sections -L"$DEVKITPRO/libctru/lib" \
        stereo.o -lcitro2d -lcitro3d -lctru -lm -o stereo.elf
    "$DEVKITPRO/tools/bin/3dsxtool" stereo.elf stereo.3dsx
    if [[ -d graphics/gpu/stereoscopic_2d ]]; then
        make -C graphics/gpu/stereoscopic_2d
    fi'

if [[ -n "${DEVKITPRO:-}" && -x "${DEVKITARM:-$DEVKITPRO/devkitARM}/bin/arm-none-eabi-gcc" ]]; then
    (cd "$scratch" && bash -c "$build_command")
else
    export LIMA_HOME="$root/.build/ls"
    vm=s
    if [[ ! -r "$LIMA_HOME/s/lima.yaml" ]]; then vm=azahar-stereo; fi
    if [[ ! -r "$LIMA_HOME/$vm/lima.yaml" ]]; then
        limactl start --name="$vm" --tty=false --vm-type=vz --mount-none \
            --cpus=4 --memory=4 --disk=10 --containerd=system template:debian-12
    else
        limactl start --tty=false "$vm"
    fi
    if ! limactl shell "$vm" sudo nerdctl image inspect --mode=native "$image" >/dev/null 2>&1; then
        limactl shell "$vm" sudo nerdctl pull "$image"
    fi
    vm_work="$(limactl shell "$vm" mktemp -d /tmp/handheld-azahar-stereo.XXXXXX)"
    tar --format ustar -cf - -C "$scratch" . | limactl shell "$vm" tar -xf - -C "$vm_work"
    uid="$(limactl shell "$vm" id -u)"
    gid="$(limactl shell "$vm" id -g)"
    limactl shell "$vm" sudo nerdctl run --rm --network=none --user "$uid:$gid" \
        --volume "$vm_work:/work" --workdir /work "$image" bash -c "$build_command"
    limactl shell "$vm" cat "$vm_work/stereo.3dsx" > "$scratch/stereo.3dsx"
    if [[ $# -eq 1 ]]; then
        limactl shell "$vm" cat "$vm_work/$example/stereoscopic_2d.3dsx" > "$scratch/$example/stereoscopic_2d.3dsx"
    fi
fi

mv "$scratch/stereo.3dsx" "$work/stereo.3dsx"
printf '%s\n' "$work/stereo.3dsx"
if [[ $# -eq 1 ]]; then
    mv "$scratch/$example/stereoscopic_2d.3dsx" "$work/stereoscopic_2d.3dsx"
    printf '%s\n' "$work/stereoscopic_2d.3dsx"
fi
