#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

root="$PWD"
work="$root/.build/azahar-cheats-qa"
image=docker.io/devkitpro/devkitarm@sha256:d532dbc32d4ed7412ecf2df2a9710070d0f11a01cc7334e28d102871746533cf
tool="$root/.build/azahar-save-fixture/cxitool"
title_id=000400000F57C101
mkdir -p "$work"
if [[ ! -x "$tool" ]]; then
    Tests/build-azahar-save-fixture.sh
fi

export LIMA_HOME="$root/.build/ls"
vm=s
if [[ ! -r "$LIMA_HOME/s/lima.yaml" ]]; then vm=azahar-save; fi
if [[ -r "$LIMA_HOME/$vm/lima.yaml" ]]; then
    limactl start --tty=false "$vm"
else
    limactl start --name="$vm" --tty=false --vm-type=vz --mount-none \
        --cpus=4 --memory=4 --disk=10 --containerd=system template:debian-12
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
guest="$(limactl shell "$vm" mktemp -d /tmp/handheld-azahar-cheats.XXXXXX)"
limactl shell "$vm" tee "$guest/diagnostic.c" < Tests/azahar-cheats-guest.c >/dev/null
uid="$(limactl shell "$vm" id -u)"
gid="$(limactl shell "$vm" id -g)"
limactl shell "$vm" sudo nerdctl run --rm --network=none --user "$uid:$gid" \
    --volume "$guest:/work" --workdir /work "$image" bash -euc '
        "$DEVKITARM/bin/arm-none-eabi-gcc" -O2 -Wall -Wextra -Werror -marm -march=armv6k \
            -mword-relocations -mtune=mpcore -mfloat-abi=hard -mtp=soft -ffunction-sections \
            -fdata-sections -I"$DEVKITPRO/libctru/include" -specs=3dsx.specs \
            -L"$DEVKITPRO/libctru/lib" -Wl,--gc-sections diagnostic.c -lctru -o diagnostic.elf
        "$DEVKITPRO/tools/bin/3dsxtool" diagnostic.elf diagnostic.3dsx
        "$DEVKITARM/bin/arm-none-eabi-nm" --defined-only diagnostic.elf > diagnostic.symbols
    '
limactl shell "$vm" cat "$guest/diagnostic.3dsx" > "$scratch/diagnostic.3dsx"
limactl shell "$vm" cat "$guest/diagnostic.symbols" > "$scratch/diagnostic.symbols"
"$tool" --name HHCheat --code CTR-HB-HHCG --tid "$title_id" \
    "$scratch/diagnostic.3dsx" "$scratch/diagnostic.cxi"

python3 - "$scratch" "$title_id" <<'PY'
from pathlib import Path
import struct
import sys
import zipfile

working = Path(sys.argv[1])
content = (working / "diagnostic.cxi").read_bytes()
assert content[0x100:0x104] == b"NCCH" and content[0x18F] & 4
assert struct.unpack_from("<Q", content, 0x118)[0] == int(sys.argv[2], 16)
symbols = {}
for line in (working / "diagnostic.symbols").read_text().splitlines():
    address, _, name = line.split()
    if name in {"diagnostic_reward", "diagnostic_badge"}:
        parsed = int(address, 16)
        assert 0x00100000 <= parsed < 0x10000000 and parsed % 4 == 0
        symbols[name] = parsed
assert symbols.keys() == {"diagnostic_reward", "diagnostic_badge"}
reward = symbols["diagnostic_reward"]
badge = symbols["diagnostic_badge"]
(working / "diagnostic.addresses").write_text(f"{reward:08X} {badge:08X}\n")
codes = (
    f"Reward Cyan\n{reward:08X} 000000B8\n\n"
    f"Reward Amber\n{reward:08X} 000000F0\n\n"
    f"Badge when reward is Amber\n{reward | 0x50000000:08X} 000000F0\n"
    f"{badge:08X} 000000C8\nD0000000 00000000\n"
)
(working / "diagnostic.codes").write_text(codes)
sections = [section.split("\n", maxsplit=1) for section in codes.strip().split("\n\n")]
cheat_list = "\n\n".join(f"[{name}]\n{body}" for name, body in sections) + "\n"
description = """Handheld Studio 的 3DS Gateway 自制诊断

在游戏库导入 diagnostic.cxi。进入游戏后打开「更多 → 作弊码」，
用「导入 Azahar 文本」选择 000400000F57C101.txt。

初始读数是 Reward 20、Badge 36、Scene 52。启用 Reward Cyan 后，
Reward 变为 184。改为启用 Reward Amber 后，Reward 变为 240。
与 Badge when reward is Amber 一起启用时，Badge 变为 200。
关闭条目后，按游戏里的 B 恢复初始 Reward 和 Badge。X 切换 Scene。
这些代码地址只针对本诊断卡带，源代码随包提供，采用 CC0-1.0。
使用 devkitPro 的 3DS 工具链构建，来源 https://github.com/devkitPro
"""
with zipfile.ZipFile(working / "diagnostic.zip", "w", compression=zipfile.ZIP_DEFLATED) as archive:
    for name, payload in (
        ("diagnostic.cxi", content),
        (f"{sys.argv[2]}.txt", cheat_list.encode()),
        ("README.txt", description.encode()),
        ("azahar-cheats-guest.c", Path("Tests/azahar-cheats-guest.c").read_bytes()),
    ):
        member = zipfile.ZipInfo(name)
        member.external_attr = 0o644 << 16
        archive.writestr(member, payload, compress_type=zipfile.ZIP_DEFLATED)
PY

for extension in cxi addresses codes zip; do
    mv "$scratch/diagnostic.$extension" "$work/diagnostic.$extension"
done
shasum -a 256 "$work/diagnostic.cxi"
cat "$work/diagnostic.codes"
