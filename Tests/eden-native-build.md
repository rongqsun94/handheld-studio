# Eden 0.2.1 macOS build and LDN verification

Source: Eden 0.2.1 at 58c1e20ee58efa3900ba616207d460886214480b.
Use a source tree with pinned version metadata, either the original
Git checkout or an archive with CMake Git metadata added.

The Darwin IPv4 patch applies to both frontends. The SDL patch initializes the room client for terminal tests. The Qt patch preserves each player's working directory when Studio launches Eden with an isolated profile.

```sh
studio_root="$PWD"
build_root="$studio_root/.build/eden-macos-network"
source_root="$build_root/source"

git -C "$source_root" apply \
  "$studio_root/Scripts/patches/eden-macos-network-v0.2.1.patch" \
  "$studio_root/Scripts/patches/eden-macos-network-cli-v0.2.1.patch" \
  "$studio_root/Scripts/patches/eden-macos-isolated-profile-v0.2.1.patch"

cmake -S "$source_root" -B "$build_root/qt" \
  -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_ARCHITECTURES= \
  -DPKG_CONFIG_EXECUTABLE="$(cat "$build_root/pkgconf-path")" \
  -DGLSLANGVALIDATOR="$(cat "$build_root/glslang-path")" \
  -DYUZU_USE_BUNDLED_QT=ON -DENABLE_QT=ON -DYUZU_CMD=ON -DENABLE_QT_TRANSLATION=OFF \
  -DENABLE_WEB_SERVICE=OFF -DENABLE_UPDATE_CHECKER=OFF -DYUZU_TESTS=OFF \
  -DENABLE_LIBUSB=OFF -DENABLE_CUBEB=OFF -DUSE_DISCORD_PRESENCE=OFF
cmake --build "$build_root/qt" --target yuzu-cmd --parallel 4
```

On SDK 27.2 the bundled Qt FindWrapOpenGL module injects an AGL
framework link even though the framework is absent. Remove that single
unused argument for this SDK after configuring.

```sh
python3 - "$build_root/qt/src/yuzu/CMakeFiles/yuzu.dir/link.txt" <<'PY'
from pathlib import Path
import sys
recipe = Path(sys.argv[1])
link = recipe.read_text()
assert link.count(" -framework AGL") == 1
recipe.write_text(link.replace(" -framework AGL", ""))
PY
cmake --build "$build_root/qt" --target yuzu --parallel 10
```

The tested SDK and linker are from the locally installed Xcode.
No deployment target was requested and the resulting minimum is 27.2.
CMake autodetected arm64; explicitly setting arm64 also triggered a
pinned CMake detection bug. CMake downloaded Qt 6.7.3, SDL2 2.32.10,
FFmpeg 8.0.1 and MoltenVK 1.4.1 from the pinned dependency sources.
The local compiler helpers were extracted from Homebrew bottles
(pkgconf 3.0.11, glslang 16.7.0, spirv-tools 1.4.363.0) into the build
directory and their loader paths were repaired without installing them.

The build outputs are `qt/bin/eden.app` and `qt/bin/eden-cli`.
The signed Qt build goes next to Studio as `dist/Engines/Eden Local.app`. Its plist sets
`CFBundleExecutable=eden`, `CFBundleIdentifier=app.handheldstudio.eden-ldn`,
both version keys to 0.2.1 and `LSMinimumSystemVersion=27.2` for this build. Code signing is applied first to
`Contents/Frameworks/libMoltenVK.dylib`, then to the app.

## Graphics compatibility build

Run `Scripts/build-eden-macro-fix.sh` from the Studio project after configuring
the Qt build above. The script applies the macro rebase and touch-slot patches, rebuilds Eden and
prints the path of a signed staging bundle. The deployment target in the staged
bundle comes from the compiled arm64 executable. The same script accepts an
alternate configured Qt build directory as its first argument.

The patch copies the rebased instruction suffix before inserting into the
dense macro table and uses the resolved code for compiling, hashing and
dumping. It adapts the rebasing change from upstream to the 0.2.1 API.
[Stable backport](../Scripts/patches/eden-macro-rebase-v0.2.1.patch) · [Upstream commit](https://github.com/eden-emulator/mirror/commit/54046ac60ef5d8876b550be2546b89d48751de7e)

The 0.41.0 touch patch preserves enabled contacts during a direct touch update. The test compiles both variants of the production driver and checks held, dragged, and released contacts, including two simultaneous touches. The identical public Switchbrew guest still registers a regular mouse drag on macOS. [Upstream touch patch](https://git.eden-emu.dev/eden-emu/eden/pulls/4954) · [Driver test](eden-touch-drag.py) · [Native test log](../dist/Verification/Eden-Input-Native.log)

The packaged graphics build was verified on macOS 27.2.1 and targets macOS
27.2. A separate `-DCMAKE_OSX_DEPLOYMENT_TARGET=14.0` build produced an arm64
executable with a 14.0 load command. Its linker reported OpenSSL objects built
for 15.0 and Homebrew Brotli and LZ4 objects built for 26.0. Testing that lower
target requires rebuilding those dependencies for 14.0 and running on macOS 14.

## Local wireless terminal verification

For terminal verification, set SDL_VIDEODRIVER=dummy and
SDL_AUDIODRIVER=dummy. Each process needs its own XDG_DATA_HOME,
XDG_CONFIG_HOME and XDG_CACHE_HOME and its own SDL config. In the
config, [Renderer] with backend\default=false and backend=2 selects
the Null renderer. Point both CLI clients at a room bound to
127.0.0.1 with a unique password and use `--game`, `--config` and
`--multiplayer Nickname:Password@127.0.0.1:PORT`.
The separate guest binaries come from Tests/switch-ldn-guest.c,
compiled once with PROOF_HOST=1 and once with PROOF_HOST=0 using
the devkitPro Switch example Makefile.

The [headless log](../dist/Verification/Switch-LDN-Headless.log) records guest discovery, connection and receipt of both payloads. The [desktop experiment](new-switch-homebrew.md#打包版的图形与本地无线实测) covers Vulkan rendering and the original interactive Switchbrew sample.

## macOS exit fixes

From the same configured Qt build, run `Scripts/build-eden-exit-fix.sh standard` to build the signed `Eden Exit Fix.app` in the staging directory. Use `graphics` or `local` for the other companion builds. All three variants apply the guest debug output, macOS exit, GPU macro, direct touch drag, MoltenVK swapchain synchronization, unmapped GPU counter, pipeline cache recovery, and virtual Palma application-section fixes. The graphics and local variants also apply the networking and isolated profile patches. Build each variant in sequence when they share a source tree. [Upstream exit change](https://git.eden-emu.dev/eden-emu/eden/pulls/4291) · [Upstream swapchain change](https://git.eden-emu.dev/eden-emu/eden/pulls/4660) · [Native exit workflow](eden-exit.md) · [Virtual Palma tests](switch-poke-ball-plus.md)

## Pipeline cache recovery

Use the public Switchbrew Deko3D triangle at revision `669786898205b7beb25ff1731e72982e6d0397d3`. The cache test uses the triangle's original shader and program bytes inside a local XCI fixture with synthetic test keys and a nonzero program ID `0100000012AB9000`. Build its ExeFS with `elf2nso` and `npdmtool`, copy its DKSH files into RomFS, then use the development-container helpers in `Tests/check-switch-xci.py`. Eden skips disk-cache loading for program ID zero, which is the default for most standalone NRO samples. [Public triangle source](https://github.com/switchbrew/switch-examples/tree/669786898205b7beb25ff1731e72982e6d0397d3/graphics/deko3d/deko_basic) · [Local XCI helper](check-switch-xci.py)

Run the fixture in an isolated XDG profile using the repaired Eden, Vulkan and disk shader caching. Close Eden after the triangle renders. Preserve the resulting `eden/shader/0100000012ab9000/vulkan.bin` as the valid test input. A normal second run should report a positive `Total Pipeline Count` and preserve the cache bytes. For a corrupt-input test, copy the first 12 bytes of that file to a separate test profile and append four zero bytes. The original 0.65.0 companion crashes before guest rendering with that input. The repaired companion logs the discarded record, renders the triangle and writes a cache that can be reused on another launch. A per-file lease protects parallel reads, appends and recovery. The cache format version remains 17. [Parser patch](../Scripts/patches/eden-pipeline-cache-recovery-v0.2.1.patch) · [macOS verification](../dist/Verification/Eden-Pipeline-Cache-Recovery.log)
