#!/bin/bash
set -euo pipefail

mode="${1:---prepare}"
if [[ $# -gt 1 || ( "$mode" != --prepare && "$mode" != --launch ) ]]; then
    printf '%s\n' 'Usage: check-ds-local-wireless.sh [--prepare | --launch]' >&2
    exit 2
fi

project_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
mkdir -p "$project_dir/.build"
run_dir="$(mktemp -d "$project_dir/.build/ds-local-check.XXXXXX")"
engine_archive="$run_dir/melonDS-1.1.zip"
sample_archive="$run_dir/mptest.zip"
engine="$run_dir/melonDS.app"
sample="$run_dir/mptest.nds"

curl -fLSs 'https://github.com/melonDS-emu/melonDS/releases/download/1.1/melonDS-1.1-macOS-universal.zip' -o "$engine_archive"
curl -fLSs 'https://github.com/user-attachments/files/18952556/mptest.zip' -o "$sample_archive"
printf '%s  %s\n' \
    79843a5e5cab93188bd11942bff5440b9505ee91c6f526f7e90c22e3cff6718d "$engine_archive" \
    59710d4a9a272183da876a0cdb8cf9f61335b35894e3e2896d6b100a2e262855 "$sample_archive" \
    | shasum -a 256 -c -

ditto -xk "$engine_archive" "$run_dir"
unzip -p "$sample_archive" mptest/mptest.nds > "$sample"
printf '%s  %s\n' 4a660303a389cd6df711685ad772a9395f2fe61dd2ecbcc3998183836f0899be "$sample" | shasum -a 256 -c -
codesign --verify --deep --strict "$engine"

mkdir -p "$run_dir/portable"
cat > "$run_dir/portable/melonDS.toml" <<'EOF'
PauseLostFocus = false
LimitFPS = true
AudioSync = false

[Emu]
ExternalBIOSEnable = false

[MP]
RecvTimeout = 50

[Instance0]
[Instance0.Keyboard]
A = 65
B = 66
X = 88
Y = 89
L = 76
R = 82
Down = 16777237
Up = 16777235
Start = 16777220
Select = 32
EOF

printf 'Prepared isolated test at %s\n' "$run_dir"
if [[ "$mode" == --launch ]]; then
    printf 'Emulator log at %s\n' "$run_dir/melonDS.log"
    exec "$engine/Contents/MacOS/melonDS" "$sample" > "$run_dir/melonDS.log" 2>&1
fi
printf 'Launch with: %q %q\n' "$engine/Contents/MacOS/melonDS" "$sample"
