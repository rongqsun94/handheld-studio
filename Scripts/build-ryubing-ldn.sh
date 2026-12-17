#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
work="$root/.build/ryubing-ldn-server"
package="${1:-$work/package}"
revision=ba32bcf0878184b3f30b3db4e2d3888a08aa17dc
sdk_version=8.0.428
sdk_hash=c2930ce6363417165142e5610992df1430b1cf93f4b5ac31027da611a6bc089a73e7062eed0200be3e4a32db893a92c86fc27816a53521e5b041aafba0aa1215
netcoreserver_revision=cb58a43ba0bbce6182d9a5259388c75763d63db7
netcoreserver_license_hash=c3b066857b02a103e45b683cc97a95cd49e5cca6bedd8fbc5de489d3e7caa632

if [[ "$(uname -sm)" != "Darwin arm64" ]]; then
    printf 'This helper requires macOS on Apple silicon.\n' >&2
    exit 1
fi

mkdir -p "$work"
stage="$(mktemp -d "$work/build.XXXXXX")"
trap 'rm -rf "$stage"' EXIT

download() {
    curl --fail --silent --show-error --location --retry 2 "$1" -o "$2"
}

export DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_GENERATE_ASPNET_CERTIFICATE=false DOTNET_NOLOGO=1
export DOTNET_CLI_HOME="$work/dotnet-home" NUGET_PACKAGES="$work/nuget-packages"
export MACOSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-14.0}"

sdk="$work/sdk"
if [[ ! -x "$sdk/dotnet" ]] || [[ "$("$sdk/dotnet" --version)" != "$sdk_version" ]]; then
    if [[ ! -f "$work/sdk.tar.gz" ]]; then
        download "https://builds.dotnet.microsoft.com/dotnet/Sdk/$sdk_version/dotnet-sdk-$sdk_version-osx-arm64.tar.gz" "$stage/sdk.tar.gz"
        printf '%s  %s\n' "$sdk_hash" "$stage/sdk.tar.gz" | shasum -a 512 -c -
        mv "$stage/sdk.tar.gz" "$work/sdk.tar.gz"
    fi
    printf '%s  %s\n' "$sdk_hash" "$work/sdk.tar.gz" | shasum -a 512 -c -
    mkdir -p "$sdk"
    tar -xzf "$work/sdk.tar.gz" -C "$sdk"
fi

cache="$work/src"
mkdir -p "$cache" "$stage/source"
if [[ ! -d "$cache/.git" ]]; then
    git -C "$cache" init -q
fi
if ! git -C "$cache" cat-file -e "$revision^{commit}"; then
    git -C "$cache" fetch -q --depth=1 https://github.com/Ryubing/LdnServer.git "$revision"
fi
git -C "$cache" archive "$revision" | tar -xf - -C "$stage/source"
git -C "$stage/source" init -q
git -C "$stage/source" apply "$root/Scripts/patches/ryubing-ldn-loopback.patch"

license="$work/NetCoreServer-LICENSE.txt"
if [[ ! -f "$license" ]]; then
    download "https://raw.githubusercontent.com/chronoxor/NetCoreServer/$netcoreserver_revision/LICENSE" "$stage/NetCoreServer-LICENSE.txt"
    printf '%s  %s\n' "$netcoreserver_license_hash" "$stage/NetCoreServer-LICENSE.txt" | shasum -a 256 -c -
    mv "$stage/NetCoreServer-LICENSE.txt" "$license"
fi
printf '%s  %s\n' "$netcoreserver_license_hash" "$license" | shasum -a 256 -c -

"$sdk/dotnet" publish "$stage/source/LanPlayServer.csproj" -c Release -r osx-arm64 --self-contained -o "$stage/publish"
helper="$stage/publish/LanPlayServer"
lipo -verify_arch arm64 "$helper"
minos="$(xcrun vtool -show-build "$helper" | awk '$1 == "minos" { print $2; exit }')"
if [[ "$minos" != "$MACOSX_DEPLOYMENT_TARGET" ]]; then
    printf 'Expected macOS target %s, got %s.\n' "$MACOSX_DEPLOYMENT_TARGET" "$minos" >&2
    exit 1
fi
codesign --force --sign - "$helper"
codesign --verify --strict "$helper"

mkdir -p "$package"
install -m 0644 "$stage/source/LICENSE.txt" "$package/LICENSE.txt"
install -m 0644 "$sdk/LICENSE.txt" "$package/DOTNET-LICENSE.txt"
install -m 0644 "$sdk/ThirdPartyNotices.txt" "$package/DOTNET-THIRD-PARTY-NOTICES.txt"
install -m 0644 "$license" "$package/NETCORESERVER-LICENSE.txt"
install -m 0755 "$helper" "$package/ryubing-ldn"
printf '%s/ryubing-ldn\n' "$package"
