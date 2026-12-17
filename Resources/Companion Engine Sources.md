# Companion engines

The local Apple silicon build carries the companion apps available when it is built. Each retains its own bundle identity and bundled third-party notices.

| Bundle | Release and corresponding source |
| --- | --- |
| `eden.app` | [Eden v0.2.1 release and source archive](https://git.eden-emu.dev/eden-emu/eden/releases/tag/v0.2.1) |
| `Eden Exit Fix.app` | [Eden v0.2.1 source](https://git.eden-emu.dev/eden-emu/eden/releases/tag/v0.2.1), `Scripts/build-eden-exit-fix.sh standard`, and the debug output, Qt exit, macro rebase, touch-drag, MoltenVK swapchain, GPU counter and pipeline cache recovery patches |
| `Eden Graphics.app` | [Eden v0.2.1 source](https://git.eden-emu.dev/eden-emu/eden/releases/tag/v0.2.1), `Scripts/build-eden-exit-fix.sh graphics`, and the debug output, Qt exit, macro rebase, touch-drag, MoltenVK swapchain, GPU counter and pipeline cache recovery patches |
| `Eden Local.app` | [Eden v0.2.1 source](https://git.eden-emu.dev/eden-emu/eden/releases/tag/v0.2.1), `Scripts/build-eden-exit-fix.sh local`, and the debug output, macro rebase, touch-drag, GPU counter, pipeline cache recovery and `Scripts/patches/eden-macos-*` patches |
| `Ryujinx.app` | [Ryubing 1.3.3](https://git.ryujinx.app/projects/Ryubing/releases/tag/1.3.3) · [Source at the release revision](https://git.ryujinx.app/projects/Ryubing/src/commit/e2143d43bcb6762340d8a01f20e7b5fdf104f02f) |
| `Azahar.app` | [Azahar 2127.1.1 release and source archive](https://github.com/azahar-emu/azahar/releases/tag/2127.1.1) |
| `Azahar 2126.2.app` | [Azahar 2126.2 release and source archive](https://github.com/azahar-emu/azahar/releases/tag/2126.2) |
| `Azahar UDS.app` | [Azahar 2127.1.1 source](https://github.com/azahar-emu/azahar/releases/tag/2127.1.1) and this workspace's `Scripts/build-azahar-uds.sh` and `Scripts/patches/azahar-uds-appdata.patch` |
| `melonDS.app` | [melonDS 1.1 release and source](https://github.com/melonDS-emu/melonDS/releases/tag/1.1) |
| `melonDS DSi.app` | [melonDS source at `068ef390`](https://github.com/melonDS-emu/melonDS/tree/068ef39083b4983819ee4ee25c748ff4be59f049), `Scripts/build-melonds-dsi.sh`, and `Scripts/patches/melonds-dsi-companion.patch` |

The separately bundled test games have their source links and licensing notes under `Test Games`.

The built-in Azahar software and Vulkan cores use the [2127.1.1 source archive](https://github.com/azahar-emu/azahar/releases/tag/2127.1.1) with the patches in `Scripts/build-azahar.sh`. The save state reader adapts the [upstream streaming decompression change](https://github.com/azahar-emu/azahar/pull/3007) in `Scripts/patches/azahar-state-stream.patch`. The embedded system clock follows host civil time with `Scripts/patches/azahar-host-clock.patch`.

`Scripts/patches/azahar-compression-state-rebind.patch` restores open 3DS game files through the compression layer of the currently loaded image.

The patched mGBA libretro core uses revision `0756cfb`. The build applies the cheat reset, GB MBC3 clock and GBA Flash1M clock import patches through `Scripts/build-mgba-cheats.sh`. [Pinned source](https://github.com/libretro/mgba/tree/0756cfb071bf1031b60777cfa02efa360a015c32)
