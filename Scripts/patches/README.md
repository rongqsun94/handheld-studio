# 内置核心的来源与补丁

macOS 的 `Scripts/fetch-cores.sh` 按 [核心输入清单](../core-inputs.json) 准备基础核心。mGBA 和 melonDS 从固定的源码提交构建，Azahar 使用固定发行版本，并校验下载包和解包后二进制的 SHA-256。默认输出目录为 `Cores/$(uname -m)`。在 CI 中可以用 `--output-dir` 隔离输出，并用多个 `--core` 选择需要的核心。

[补丁清单](manifest.json) 记录每份补丁的用途、上游源码提交，以及实际引用它的构建脚本。macOS、iPad 和独立引擎的构建脚本可以共享一份补丁。`upstreamStatus` 的 `backport` 表示已记录的上游实现被移植到当前固定版本，`related` 表示已有相关的上游链接，`unverified` 表示仓库内没有足以判断该补丁上游状态的记录。升级时先检查上游改动是否覆盖本项目的行为，再用对应样本复测。

添加、删除或移动补丁后运行 `python3 Scripts/core-provenance.py verify-patch-inventory`。检查会核对清单、构建脚本及核心配方的引用，也会确认已有相关链接或上游移植记录的条目附有来源。

## 已复核的上游改动

下面的比较以清单中的固定提交为基准，并核对了上游补丁和现有代码。`related` 记录共同的代码或功能。替换前应在拟升级的版本上通过对应的回归测试，并核对旧即时存档与录制回放。

- **Azahar Vulkan。** 固定提交已包含上游在清理光栅缓存前等待命令线程的改动，也已为 MoltenVK 协商 portability subset 扩展。`azahar-libretro-vulkan` 补丁另在画面交给前端前等待渲染完成、校验 Vulkan 接口，并在左右眼并排时使用工作台的共享下屏和触控坐标。 [上游等待命令线程](https://github.com/azahar-emu/azahar/pull/2004) · [上游 MoltenVK 扩展](https://github.com/azahar-emu/azahar/pull/1791) · [渲染复测](../../Tests/azahar-vulkan-native.md)
- **Azahar 替换贴图。** 固定提交已包含上游对异步上传目标的校验，避免对已复用的纹理表面提交旧数据。`azahar-texture-decode` 还在解码前校验 PNG 尺寸和 DDS／KTX 数据边界，处理无效配置和解码失败。 [上游异步上传提交](https://github.com/azahar-emu/azahar/commit/28c6f992375cc7d8d96a12bb288a375a6047826f) · [上游图像解码源码](https://github.com/azahar-emu/azahar/blob/9103e90217ea1ca7252dd03e2cc73d366fe0c91f/src/core/frontend/image_interface.cpp) · [贴图复测](../../Tests/azahar-textures.md)
- **melonDS 卡带安全区。** 上游 PR #1833 提出识别安全区状态，在原生启动和直接启动前选择加密或解密。该 PR 关闭时未合并。`melonds-secure-area-engine` 检查原始、已解密和未转储的数据，并向调用方返回结果。`melonds-secure-area` 用该结果在 libretro 中选择原机 BIOS 并报告启动失败。 [上游 PR #1833](https://github.com/melonDS-emu/melonDS/pull/1833) · [上游当前卡带源码](https://github.com/melonDS-emu/melonDS/blob/068ef39083b4983819ee4ee25c748ff4be59f049/src/NDSCart.cpp#L334) · [启动诊断](../../Tests/ds-encrypted-boot-behavior.py)
- **melonDS Slot-2。** 固定引擎已包含上游 Flash 读写、GBA SRAM 指针和带 RTC 尾部的 128 KiB 存档识别。`melonds-slot2-flash-engine` 仍负责限制银行选择、对齐扇区擦除，并保护全片擦除时的时钟尾部。`melonds-slot2-sram` 在首次刷盘前把卡带读到的 SRAM 写入 libretro 文件缓存。 [上游 Flash 提交](https://github.com/melonDS-emu/melonDS/commit/68d3474458b0f3623d69efb54cdbe101e5adadcd) · [上游 SRAM 接口](https://github.com/melonDS-emu/melonDS/commit/b078ca802f8f38e5602c8ce89d9b340ff0a6aacd) · [上游 RTC 尾部](https://github.com/melonDS-emu/melonDS/commit/f580d20a7b39f4698d0c5f32ac64ede8a5ed3915) · [双卡复测](../../Tests/slot2-behavior.py)
- **mGBA 作弊关闭。** 固定版已有上游 ROM 补丁分层撤销。复核的 `retro_cheat_reset` 仍直接清空作弊列表，`mgba-cheat-reset` 会先停用每组并刷新 ROM 补丁，再移除该组。 [上游 ROM 补丁提交](https://github.com/mgba-emu/mgba/commit/57815667178964641dda561eb5378cedb19d607d) · [上游 libretro 清除入口](https://github.com/mgba-emu/mgba/blob/d1ffd5840ab672d51bdbb772d28f761222cfead9/src/platform/libretro/libretro.c#L1048-L1050) · [作弊复测](../../Tests/cheat-behavior.py)
- **mGBA 卡带时钟。** 固定的 libretro 主线已包含 GBA 桌面存档的 RTC 尾部，以及 GB `RETRO_MEMORY_RTC` 的延后装载。`mgba-gba-rtc-tail` 和 `mgba-gba-rtc-save` 将带校验的 16 字节读写接到工作台的 libretro 接口，并处理 GBA 卡带写入的日期和时间。`mgba-mbc3-rtc` 补充停表期间的闩锁行为，并在完成延后装载后读取最新的 GB 时钟。 [上游 GBA 时钟存档](https://github.com/mgba-emu/mgba/commit/bb711d311fdfd0bcd2e0925176090e3ea2c2b07e) · [上游 libretro 延后装载](https://github.com/mgba-emu/mgba/commit/ba6e34fd9039abb2a015e20449a3d47fa6b6f986) · [GBA 时钟复测](../../Tests/gba-cartridge-clock.md)

三个通用修正保留 `unverified`。复核的 melonDS `GPU::Reset()` 仍未清零两块屏幕的主亮度寄存器。复核的 mGBA 在合并完整 512 天周期的差值时仍会遗漏进位。复核的 Azahar 工作线程代码以停止令牌通知线程，工作台额外在队列锁内维护停止状态和完成计数。 [melonDS 重置源码](https://github.com/melonDS-emu/melonDS/blob/068ef39083b4983819ee4ee25c748ff4be59f049/src/GPU.cpp#L127-L145) · [mGBA 时钟源码](https://github.com/mgba-emu/mgba/blob/d1ffd5840ab672d51bdbb772d28f761222cfead9/src/gb/mbc/mbc.c#L54-L63) · [Azahar 工作线程源码](https://github.com/azahar-emu/azahar/blob/9103e90217ea1ca7252dd03e2cc73d366fe0c91f/src/common/thread_worker.h#L46-L105)

工作台专用的 `*-native-manifest` 和 `*-manifest-markers` 补丁维持核心的 `studio_core_manifest()` 能力约定。Azahar 的 `compression-state-rebind` 为同一款游戏的原始和 Z3DS 形式恢复文件视图。上游 Z3DS 启动和版本检查各有自己的回归范围。这些项目仍保留原有状态。 [上游 Z3DS 支持](https://github.com/azahar-emu/azahar/pull/1208) · [上游即时存档版本检查](https://github.com/azahar-emu/azahar/pull/2394) · [工作台压缩与即时存档复测](../../Tests/3ds-compression.md)

## 构建来源和即时存档

`Scripts/build-app.sh` 验证已缓存核心的文件摘要与构建记录，并为变体记录脚本、补丁和工具链的输入。应用包内的 `CoreProvenance.json` 同时记录原始制品与签名后文件的摘要。发行包只保留实际收录的核心条目。

独立复测 melonDS 时，可以给 `python3 Scripts/core-provenance.py ensure-variants --core melondsds_unified` 加上 `--output-dir`。脚本会把内核、许可和来源记录写入该目录，供测试通过 `HANDHELD_CORES` 加载。

经验证的 Apple 芯片核心制品还带有 `runtimeContract`。其中 `stateFormat` 是版本化的即时存档格式，`capabilities` 列出相应构建声明的功能。mGBA 固定版及金手指版、melonDS 统一内核及旧时钟和 OpenGL 版、Azahar 的软件存档和 Vulkan 版各共享一组已验证的格式。已验证的统一 melonDS 支持原倍率下的历史回放集合。新录制使用确切的核心标识。

mGBA 金手指版、统一版 melonDS 和 Azahar 通过 `studio_core_manifest()` 在运行时报告已编译的功能。Apple 芯片发布包内的 Azahar 同时支持软件和 Vulkan 渲染，其即时存档格式为 `azahar-2127.1.1/v1`。历史专用软件核心也使用这一格式。应用核对运行时声明、构建来源和签名文件摘要后，才把即时存档标记为可跨内核制品读取。历史内核沿用已验证的兼容规则。 [原生清单定义](../../Sources/RetroBridge/include/StudioCoreManifest.h)

iPad 内嵌框架也提供原生能力清单。mGBA 使用 `mgba-0756cfb-ipad/v1`，软件渲染的 melonDS 使用 `melonds-16f127d-ipad/v1`。修改 [iPad 核心格式的构建输入](../ipad-core-state-inputs.sha256) 前，先验证现有即时存档能否读入新核心。应用包在构建时核对原生清单，框架继续携带核心的原始构建摘要。

iPad 用普通 DS 模式启动卡带，因此其 melonDS 配方省去了可写 GBA Slot-2 使用的两项补丁。桌面配方继续提供双卡。保留 iPad 的同一 SDK 存档格式前，用旧版 Quina 快存核对了读档后连续 28 帧的画面和 PCM 音频，也用旧核心读回了新版快存。

iPad 快存同时核对游戏、系统资料和原生状态格式。升级前的快存可通过 [核心输入清单](../core-inputs.json) 中同一目标平台的已审核构建标识迁移。修改该兼容记录后，运行下面的生成命令更新 Swift 清单。

`stateInputsSHA256` 绑定源码提交、构建入口与参数、补丁摘要和依赖版本。工具链版本及签名后的制品摘要独立保存在来源记录中。修改上述输入后，先用相关样本复测即时存档，再把验证通过的新摘要加入对应的源清单，并重新生成 Swift 清单。若序列化布局发生变化，应定义新版本。未登记的输入照常生成来源记录。

```sh
python3 Scripts/core-provenance.py state-inputs-digest Cores/arm64/.provenance/melondsds_unified.json
python3 Scripts/core-provenance.py generate-state-contract-registry
```

修改存档兼容规则后，可用生产构建的 mGBA 金手指、melonDS 和 Azahar 核心复测。测试会给同一个内核制作两种临时签名，验证应用能跨签名读取即时存档，并检查新录制的 mGBA 和 melonDS 回放只接受录制时的核心标识。

```sh
python3 Scripts/fetch-fixtures.py --fixture varooom-3d.gba --fixture quina.nds --fixture 2048-3ds.3dsx
HANDHELD_VERIFY_PORTABLE_STATES=1 swift test --no-parallel --filter portableSnapshotsRestoreAcrossResignedNativeCores
```

可传入包含 `azahar_states_libretro.dylib` 和对应来源记录的旧签名包，验证新版读回由旧软件核心实际写出的即时存档。

```sh
HANDHELD_AZAHAR_PREVIOUS_CORES=/path/to/old-app/Contents/Resources/Cores/arm64 \
swift test --no-parallel --filter unifiedAzaharRestoresThePreviousSignedSoftwareSnapshot
```

修改统一 melonDS 的运行策略后，使用一个旧版 Clock 和 OpenGL 核心目录以及带来源记录的新版目录验证历史回放。测试分别在 1× 至 4× 录制和播放原有格式，并检查最后一帧和回放前进度。

```sh
HANDHELD_DS_REPLAY_LEGACY_CORES=/path/to/legacy/Cores/arm64 \
HANDHELD_DS_REPLAY_VERIFIED_CORES=/path/to/unified/Cores/arm64 \
swift test --no-parallel --filter historicalDSReplayMatchesUnifiedCore
```

更新 DS 原始分辨率内核时，用旧版发行包内的内核生成一个新的 Quina 测试存档，再用新内核读取它。将旧版 0.86.3 核心目录和待验证核心目录分别传入下面的测试。新核心目录可以是带 `.provenance` 的本地构建目录，也可以是带 `CoreProvenance.json` 的应用包中的核心目录。

```sh
python3 Scripts/fetch-fixtures.py --fixture quina.nds
HANDHELD_DS_LEGACY_CORES=/path/to/0.86.3/Cores/arm64 \
HANDHELD_CORES=/path/to/current/Cores/arm64 \
swift test --filter dsClockMigrationLoadsSignedLegacySnapshotInRuntime
```
