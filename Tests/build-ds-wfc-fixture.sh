#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

export LIMA_HOME="$PWD/.build/ls"
vm=s
image=docker.io/skylyrac/blocksds@sha256:4beb24adee65fcf352df5c9740ddab752b675fca36868508f325645e6509adb2
output="$PWD/.build/ds-wfc-fixture"
mkdir -p "$output"

limactl start --tty=false "$vm"
if ! limactl shell "$vm" sudo nerdctl image inspect --mode=native "$image" >/dev/null 2>&1; then
    limactl shell "$vm" sudo nerdctl pull "$image"
fi
scratch="$(limactl shell "$vm" mktemp -d /tmp/handheld-ds-wfc.XXXXXX)"
trap 'limactl shell "$vm" rm -r -- "$scratch"' EXIT
tar --format ustar -cf - -C Tests ds-wfc-guest.c | limactl shell "$vm" tar -xf - -C "$scratch"
uid="$(limactl shell "$vm" id -u)"
gid="$(limactl shell "$vm" id -g)"
limactl shell "$vm" sudo nerdctl run --rm --network=none --user "$uid:$gid" \
    --volume "$scratch:/work" --workdir /work "$image" bash -euc '
    sdk="$BLOCKSDS"
    cc="$WONDERFUL_TOOLCHAIN/toolchain/gcc-arm-none-eabi/bin/arm-none-eabi-gcc"
    build_rom() {
        local name="$1"
        shift
        "$cc" -D__NDS__ -D__BLOCKSDS__ -DARM9 -mthumb -mcpu=arm946e-s+nofp -O2 -Wall -Wextra -Werror \
            -I"$sdk/libs/libnds/include" -I"$sdk/libs/dswifi/include" \
            -specs="$sdk/sys/crts/ds_arm9.specs" -L"$sdk/libs/libnds/lib" -L"$sdk/libs/dswifi/lib" \
            "$@" ds-wfc-guest.c -Wl,--start-group -ldswifi9 -lnds9 -lc -lm -Wl,--end-group -o "$name.elf"
        "$sdk/tools/ndstool/ndstool" -c "$name.nds" -9 "$name.elf" -7 "$sdk/sys/arm7/main_core/arm7_dswifi.elf"
    }
    build_rom wfc
    build_rom wfc-dns -DHHS_DNS_PROBE -Wl,--wrap=udp_sendto'
for fixture in wfc wfc-dns; do
    limactl shell "$vm" cat "$scratch/$fixture.nds" > "$output/$fixture.nds"
    shasum -a 256 "$output/$fixture.nds"
done
