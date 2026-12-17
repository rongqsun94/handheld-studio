#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

root="$PWD"
work="$root/.build/3ds-motion-studio"
image=docker.io/devkitpro/devkitarm@sha256:d532dbc32d4ed7412ecf2df2a9710070d0f11a01cc7334e28d102871746533cf
mkdir -p "$work"
scratch="$(mktemp -d "$work/build.XXXXXX")"
vm_work=""
cleanup() {
    rm -rf -- "$scratch"
    if [[ -n "$vm_work" ]]; then limactl shell "$vm" rm -rf -- "$vm_work"; fi
}
trap cleanup EXIT

cp Tests/azahar-motion-guest.c "$scratch/motion.c"
build_command='set -euo pipefail
    compiler="${DEVKITARM:-$DEVKITPRO/devkitARM}/bin/arm-none-eabi-gcc"
    "$compiler" -O2 -Wall -Wextra -Werror -marm -march=armv6k -mword-relocations -mtune=mpcore \
        -mfpu=vfp -mfloat-abi=hard -mtp=soft -ffunction-sections -fdata-sections \
        -I"$DEVKITPRO/libctru/include" -L"$DEVKITPRO/libctru/lib" -specs=3dsx.specs \
        -Wl,--gc-sections motion.c -lctru -o motion.elf
    "$DEVKITPRO/tools/bin/3dsxtool" motion.elf motion.3dsx'

if [[ -n "${DEVKITPRO:-}" && -x "${DEVKITARM:-$DEVKITPRO/devkitARM}/bin/arm-none-eabi-gcc" ]]; then
    (cd "$scratch" && bash -c "$build_command")
else
    export LIMA_HOME="$root/.build/ls"
    vm=s
    if [[ ! -r "$LIMA_HOME/s/lima.yaml" ]]; then vm=azahar-motion; fi
    if [[ -r "$LIMA_HOME/$vm/lima.yaml" ]]; then
        limactl start --tty=false "$vm"
    else
        limactl start --name="$vm" --tty=false --vm-type=vz --mount-none \
            --cpus=4 --memory=4 --disk=10 --containerd=system template:debian-12
    fi
    if ! limactl shell "$vm" sudo nerdctl image inspect --mode=native "$image" >/dev/null 2>&1; then
        limactl shell "$vm" sudo nerdctl pull "$image"
    fi
    vm_work="$(limactl shell "$vm" mktemp -d /tmp/handheld-azahar-motion.XXXXXX)"
    limactl shell "$vm" tee "$vm_work/motion.c" < "$scratch/motion.c" >/dev/null
    owner="$(limactl shell "$vm" id -u):$(limactl shell "$vm" id -g)"
    limactl shell "$vm" sudo nerdctl run --rm --network=none --user "$owner" \
        --volume "$vm_work:/work" --workdir /work "$image" bash -c "$build_command"
    limactl shell "$vm" cat "$vm_work/motion.3dsx" > "$scratch/motion.3dsx"
fi

test -s "$scratch/motion.3dsx"
output="$work/3DS Motion Diagnostic.3dsx"
mv "$scratch/motion.3dsx" "$output"
printf '%s\n' "$output"
