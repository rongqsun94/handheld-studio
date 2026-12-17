#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ $# -gt 1 || ( $# -eq 1 && "$1" != --verify ) ]]; then
    echo "Usage: $0 [--verify]" >&2
    exit 2
fi

root="$PWD"
work="$root/.build/azahar-camera-fixture"
quirc="$work/quirc"
quirc_revision=542848dd6b9b0eaa9587bbf25b9bc67bd8a71fca
image=docker.io/devkitpro/devkitarm@sha256:d532dbc32d4ed7412ecf2df2a9710070d0f11a01cc7334e28d102871746533cf
mkdir -p "$work"
if ! git -C "$quirc" cat-file -e "$quirc_revision^{commit}" 2>/dev/null; then
    git init --quiet "$quirc"
    git -C "$quirc" fetch --depth 1 https://github.com/dlbeer/quirc.git "$quirc_revision"
fi

scratch="$(mktemp -d "$work/build.XXXXXX")"
vm_work=""
cleanup() {
    rm -rf -- "$scratch"
    if [[ -n "$vm_work" ]]; then limactl shell "$vm" rm -rf -- "$vm_work"; fi
}
trap cleanup EXIT
cp Tests/azahar-camera-guest.c "$scratch/camera.c"
git -C "$quirc" archive "$quirc_revision" lib LICENSE | tar -xf - -C "$scratch"

build_command='set -euo pipefail
    compiler="${DEVKITARM:-$DEVKITPRO/devkitARM}/bin/arm-none-eabi-gcc"
    flags=(-O2 -marm -march=armv6k -mword-relocations -mtune=mpcore -mfpu=vfp -mfloat-abi=hard
           -mtp=soft -ffunction-sections -fdata-sections -I"$DEVKITPRO/libctru/include" -Ilib)
    "$compiler" "${flags[@]}" -Wall -Wextra -Werror -c camera.c -o camera.o
    "$compiler" "${flags[@]}" -specs=3dsx.specs -Wl,--gc-sections -L"$DEVKITPRO/libctru/lib" \
        camera.o lib/*.c -lctru -lm -o camera.elf
    "$DEVKITPRO/tools/bin/3dsxtool" camera.elf camera.3dsx'

if [[ -n "${DEVKITPRO:-}" && -x "${DEVKITARM:-$DEVKITPRO/devkitARM}/bin/arm-none-eabi-gcc" ]]; then
    (cd "$scratch" && bash -c "$build_command")
else
    export LIMA_HOME="$root/.build/ls"
    vm=s
    if [[ ! -r "$LIMA_HOME/s/lima.yaml" ]]; then vm=azahar-camera; fi
    if [[ ! -r "$LIMA_HOME/$vm/lima.yaml" ]]; then
        limactl start --name="$vm" --tty=false --vm-type=vz --mount-none \
            --cpus=4 --memory=4 --disk=10 --containerd=system template:debian-12
    else
        limactl start --tty=false "$vm"
    fi
    if ! limactl shell "$vm" sudo nerdctl image inspect --mode=native "$image" >/dev/null 2>&1; then
        limactl shell "$vm" sudo nerdctl pull "$image"
    fi
    vm_work="$(limactl shell "$vm" mktemp -d /tmp/handheld-azahar-camera.XXXXXX)"
    tar --format ustar -cf - -C "$scratch" camera.c lib | limactl shell "$vm" tar -xf - -C "$vm_work"
    uid="$(limactl shell "$vm" id -u)"
    gid="$(limactl shell "$vm" id -g)"
    limactl shell "$vm" sudo nerdctl run --rm --network=none --user "$uid:$gid" \
        --volume "$vm_work:/work" --workdir /work "$image" bash -c "$build_command"
    limactl shell "$vm" cat "$vm_work/camera.3dsx" > "$scratch/camera.3dsx"
fi
mv "$scratch/camera.3dsx" "$work/camera.3dsx"
printf '%s\n' "$work/camera.3dsx"

if [[ $# -eq 1 ]]; then
    pictures="$root/.build/camera-reference"
    python3 Tests/build-camera-qr-fixtures.py --output "$pictures"
    core="${HANDHELD_AZAHAR_CAMERA_CORE:-$root/dist/Handheld Studio.app/Contents/Resources/Cores/$(uname -m)/azahar_states_libretro.dylib}"
    xcrun clang -std=c11 -Wall -Wextra -Werror -O2 -ISources/RetroBridge/include \
        Sources/RetroBridge/RetroBridge.c Tests/azahar-camera-behavior.c -o "$scratch/check"
    mkdir -p "$scratch/system" "$scratch/saves" "$work/frames"
    "$scratch/check" "$core" "$work/camera.3dsx" "$scratch/system" "$scratch/saves" \
        "$pictures/Camera-QR-A.ppm" "$pictures/Camera-QR-B.ppm" "$work/frames"
fi
