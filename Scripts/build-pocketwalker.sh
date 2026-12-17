#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

root="$PWD"
arch="$(uname -m)"
work="$root/.build/walker-platform"
source_dir="$work/pocketwalker"
revision=86026a0d52e36915cd3a2626b6c8041251f93a20
source_url=https://github.com/h4lfheart/pocketwalker.git
patch="$root/Scripts/patches/pocketwalker-host.patch"
mkdir -p "$work" "Cores/$arch"

if [[ ! -d "$source_dir/.git" ]]; then
    git init --quiet "$source_dir"
fi
if ! git -C "$source_dir" rev-parse --verify HEAD >/dev/null 2>&1; then
    git -C "$source_dir" fetch --depth 1 "$source_url" "$revision"
    git -C "$source_dir" checkout --quiet --detach FETCH_HEAD
fi
if [[ "$(git -C "$source_dir" rev-parse HEAD)" != "$revision" ]]; then
    printf 'Unexpected PocketWalker revision in %s\n' "$source_dir" >&2
    exit 1
fi
if ! git -C "$source_dir" apply --reverse --check "$patch" >/dev/null 2>&1; then
    git -C "$source_dir" apply "$patch"
fi

sources=()
while IFS= read -r -d '' source; do
    sources+=("$source")
done < <(find "$source_dir/core" -name '*.cpp' -type f -print0)
stage="$(mktemp -d "$work/build.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
flags=(-arch "$arch" -mmacosx-version-min=14.0 -std=c++23 -O2 -DNDEBUG -isystem "$source_dir")
xcrun clang++ "${flags[@]}" -Wall -Wextra -Werror -c Sources/PocketWalkerHost/main.cpp -o "$stage/host.o"
xcrun clang++ "${flags[@]}" "${sources[@]}" "$stage/host.o" -o "$stage/pocketwalker-host"
xcrun lipo -verify_arch "$arch" "$stage/pocketwalker-host"
install -m 644 "$source_dir/LICENSE" "Cores/$arch/PocketWalker-LICENSE.txt"
mv "$stage/pocketwalker-host" "Cores/$arch/pocketwalker-host"
"Cores/$arch/pocketwalker-host" --version
printf '%s\n' "$root/Cores/$arch/pocketwalker-host"
