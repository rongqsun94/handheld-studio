#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ $# -gt 1 || ( $# -eq 1 && "$1" != --public-examples ) ]]; then
    echo "Usage: $0 [--public-examples]" >&2
    exit 2
fi

root="$PWD"
work="$root/.build/ds-opengl-fixtures"
blocks_image=docker.io/skylyrac/blocksds@sha256:4beb24adee65fcf352df5c9740ddab752b675fca36868508f325645e6509adb2
devkit_image=docker.io/devkitpro/devkitarm@sha256:d532dbc32d4ed7412ecf2df2a9710070d0f11a01cc7334e28d102871746533cf
mkdir -p "$work"
scratch="$(mktemp -d "$work/build.XXXXXX")"
guest=""
cleanup() {
    rm -rf -- "$scratch"
    if [[ -n "$guest" ]]; then limactl shell "$vm" rm -rf -- "$guest"; fi
}
trap cleanup EXIT

cp Tests/ds-opengl-guest.c "$scratch/diagnostic.c"
checkout_example() {
    local repo="$1" revision="$2" path="$3" checkout="$4"
    if [[ ! -d "$checkout/.git" ]]; then git init --quiet "$checkout"; fi
    if ! git -C "$checkout" cat-file -e "$revision^{commit}" 2>/dev/null; then
        git -C "$checkout" fetch --depth 1 "$repo" "$revision"
    fi
    git -C "$checkout" archive "$revision" "$path" | tar -xf - -C "$scratch"
}
blocks_example=examples/graphics_3d/colored_polygon
devkit_example=Graphics/3D/Simple_Tri
if [[ $# -eq 1 ]]; then
    checkout_example https://github.com/blocksds/sdk.git 4cb20e427ba475a9d3feb83ba6b86f536c9447e8 \
        "$blocks_example" "$root/.build/ds-opengl-blocksds-examples"
    checkout_example https://github.com/devkitPro/nds-examples.git f1ba715a451c6407f8b0f805999d0153062ff552 \
        "$devkit_example" "$root/.build/ds-opengl-devkitpro-examples"
fi

export LIMA_HOME="$root/.build/ls"
vm=s
if [[ ! -r "$LIMA_HOME/s/lima.yaml" ]]; then vm=ds-opengl; fi
if [[ ! -r "$LIMA_HOME/$vm/lima.yaml" ]]; then
    limactl start --name="$vm" --tty=false --vm-type=vz --mount-none \
        --cpus=4 --memory=4 --disk=10 --containerd=system template:debian-12
else
    limactl start --tty=false "$vm"
fi

ensure_image() {
    if ! limactl shell "$vm" sudo nerdctl image inspect --mode=native "$1" >/dev/null 2>&1; then
        limactl shell "$vm" sudo nerdctl pull "$1"
    fi
}
ensure_image "$blocks_image"
if [[ $# -eq 1 ]]; then ensure_image "$devkit_image"; fi

guest="$(limactl shell "$vm" mktemp -d /tmp/handheld-ds-opengl.XXXXXX)"
tar --format ustar -cf - -C "$scratch" . | limactl shell "$vm" tar -xf - -C "$guest"
uid="$(limactl shell "$vm" id -u)"
gid="$(limactl shell "$vm" id -g)"
run_image() {
    limactl shell "$vm" sudo nerdctl run --rm --network=none --user "$uid:$gid" \
        --volume "$guest:/work" --workdir /work "$1" bash -euc "$2"
}
blocks_build='sdk="$BLOCKSDS"
    cc="$WONDERFUL_TOOLCHAIN/toolchain/gcc-arm-none-eabi/bin/arm-none-eabi-gcc"
    build() {
        "$cc" -D__NDS__ -D__BLOCKSDS__ -DARM9 -mthumb -mcpu=arm946e-s+nofp \
            -O2 -I"$sdk/libs/libnds/include" -specs="$sdk/sys/crts/ds_arm9.specs" -L"$sdk/libs/libnds/lib" \
            "$1" -Wl,--start-group -lnds9 -lc -lm -Wl,--end-group -o "$2.elf"
        "$sdk/tools/ndstool/ndstool" -c "$2.nds" -9 "$2.elf" -7 "$sdk/sys/arm7/main_core/arm7_maxmod.elf"
    }
    build diagnostic.c diagnostic
    if [[ -f examples/graphics_3d/colored_polygon/source/main.c ]]; then
        build examples/graphics_3d/colored_polygon/source/main.c colored_polygon
    fi'
run_image "$blocks_image" "$blocks_build"

read_rom() {
    limactl shell "$vm" cat "$guest/$1" > "$scratch/$2"
    mv "$scratch/$2" "$work/$2"
    shasum -a 256 "$work/$2"
}
read_rom diagnostic.nds diagnostic.nds
if [[ $# -eq 1 ]]; then
    read_rom colored_polygon.nds colored_polygon.nds
    run_image "$devkit_image" 'make -C Graphics/3D/Simple_Tri'
    read_rom "$devkit_example/Simple_Tri.nds" Simple_Tri.nds
fi
