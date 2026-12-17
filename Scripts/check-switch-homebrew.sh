#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

root="$PWD"
work="$root/.build/switch-local-sdk"
revision=669786898205b7beb25ff1731e72982e6d0397d3
image=docker.io/devkitpro/devkita64@sha256:645416b7ca52cbeccec64423d8a536e7f856521eceb964d4e7feeff54c5001f4
archive="$work/nx-hbmenu_v3.6.1.zip"
archive_digest=4790c58fdd75c4bcc644fa8135fa11c380cb3ebaf685e400e336031972410ee7
nro_digest=6cf6d130515723ebe0041c2479420caf9726895087439ff7b2e528c2ed39c100

if [[ $# -gt 1 || ( $# -eq 1 && "$1" != "--examples" ) ]]; then
    printf 'Usage: %s [--examples]\n' "$0" >&2
    exit 1
fi

mkdir -p "$work/fixtures"
if [[ ! -f "$archive" ]]; then
    curl --fail --location --silent --show-error --retry 2 \
        https://github.com/switchbrew/nx-hbmenu/releases/download/v3.6.1/nx-hbmenu_v3.6.1.zip \
        --output "$archive.part"
    mv "$archive.part" "$archive"
fi
printf '%s  %s\n' "$archive_digest" "$archive" | shasum -a 256 -c -
unzip -oq "$archive" hbmenu.nro -d "$work/fixtures"
printf '%s  %s\n' "$nro_digest" "$work/fixtures/hbmenu.nro" | shasum -a 256 -c -

if [[ $# -eq 0 ]]; then
    exit 0
fi

source="$work/examples"
if [[ ! -d "$source/.git" ]]; then
    git init --quiet "$source"
    git -C "$source" fetch --depth 1 https://github.com/switchbrew/switch-examples.git "$revision"
    git -C "$source" checkout --quiet --detach FETCH_HEAD
fi
if [[ "$(git -C "$source" rev-parse HEAD)" != "$revision" ]]; then
    printf 'Unexpected Switchbrew examples revision in %s\n' "$source" >&2
    exit 1
fi

export LIMA_HOME="$root/.build/ls"
if [[ ! -r "$LIMA_HOME/s/lima.yaml" ]]; then
    limactl start --name=s --tty=false --vm-type=vz --mount-type=virtiofs \
        --mount-only="$work:w" --cpus=4 --memory=4 --disk=10 --containerd=system template:debian-12
else
    limactl start --tty=false s
fi

limactl shell s sudo nerdctl pull "$image"
uid="$(limactl shell s id -u)"
gid="$(limactl shell s id -g)"
limactl shell s sudo nerdctl run --rm --network=none --user "$uid:$gid" \
    --volume "$work:/work" --workdir /work "$image" bash -euc '
        make -j4 -C examples/hid/read-controls
        make -j4 -C examples/hid/touch-screen
        make -j4 -C examples/network/ldn
        make -j4 -C examples/graphics/deko3d/deko_examples
        cp examples/hid/read-controls/read-controls.nro fixtures/
        cp examples/hid/touch-screen/touch-screen.nro fixtures/
        cp examples/network/ldn/ldn.nro fixtures/
        cp examples/graphics/deko3d/deko_examples/deko_examples.nro fixtures/
    '
shasum -a 256 "$work/fixtures/"*.nro
