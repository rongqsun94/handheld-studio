# 发行组件与来源

这些组件随 Handheld Studio 的 Apple 芯片版提供。各组件保留原许可。修改版内核的补丁及编译参数与对应的 Handheld Studio 发行标签一起发布。

| 组件 | 许可、源码和构建 |
| --- | --- |
| mGBA（GB、GBC 和 GBA） | MPL-2.0。内置的 `mgba_cheats_libretro.dylib` 基于 libretro/mGBA 的 `0756cfb071bf1031b60777cfa02efa360a015c32`。本项目修改了作弊码清理、卡带时钟和存档，并为单人模式加入 e-Reader 卡片扫描。 [对应源码](https://github.com/libretro/mgba/tree/0756cfb071bf1031b60777cfa02efa360a015c32) · [许可](https://github.com/libretro/mgba/blob/0756cfb071bf1031b60777cfa02efa360a015c32/LICENSE) · [构建和补丁清单](../Scripts/build-mgba-cheats.sh) |
| melonDS DS（Nintendo DS） | GPL-3.0-or-later。内置的 `melondsds_unified_libretro.dylib` 基于 melonDS DS v1.4.0（`f394adb`）和 JesseTG/melonDS 的 `16f127d`，提供软件渲染、OpenGL、JIT、可写 Slot-2、卡带红外和下载游玩。项目补丁还覆盖时钟、安全区启动和即时存档恢复。前端源码的 `cmake/FetchDependencies.cmake` 固定了构建依赖。 [前端源码及许可](https://github.com/JesseTG/melonds-ds/tree/f394adbacb5722ee97c1b37c8064da9a25818310) · [核心源码](https://github.com/JesseTG/melonDS/tree/16f127dbb587a73371827ce79689c5d237c4b59b) · [构建和补丁清单](../Scripts/build-melonds.sh) |
| Azahar（Nintendo 3DS） | GPL-3.0-or-later。内置的 `azahar_vulkan_libretro.dylib` 使用 2127.1.1 统一源码包，同时提供软件渲染和 Vulkan。切到软件模式时无需加载 MoltenVK。本项目修改了渲染、存档、时钟、相机和体感、作弊码及压缩文件支持。 [含依赖的源码包](https://github.com/azahar-emu/azahar/releases/download/2127.1.1/azahar-unified-source-2127.1.1.tar.xz) · [许可](Azahar-LICENSE.txt) · [构建和补丁清单](../Scripts/build-azahar.sh) |
| MoltenVK（Vulkan 渲染） | Khronos Group，1.4.1，Apache-2.0。随包的原版库来自 Azahar 2127.1.1 的 macOS 发行包。 [MoltenVK 源码](https://github.com/KhronosGroup/MoltenVK/tree/v1.4.1) · [Azahar 发行包](https://github.com/azahar-emu/azahar/releases/tag/2127.1.1) · [许可及组件声明](MoltenVK-LICENSE.txt) |
| xdelta3（补丁导入） | xdelta3 3.2.2（Apache-2.0）随独立辅助程序提供，与 liblzma 5.8.3（0BSD）和 BLAKE3 1.8.5（Apache-2.0）一起构建。 [源码和许可说明](Xdelta3-Source.txt) · [构建脚本](../Scripts/build-xdelta.sh) |
| Zstandard（压缩文件读取） | Meta Platforms，1.5.7，BSD-3-Clause。项目包含从上游生成的解码器源码。 [版本与源码说明](../Sources/ZstdDecoder/README.md) · [许可](../Sources/ZstdDecoder/LICENSE) |

## 随包试玩样本

- **Quina v1.0（Nintendo DS）** 由 Coimbrice 制作，项目代码采用 MIT。词表基于 Fernando Serboncini 的 `pt-br`（MIT）。音乐《Gem Waltz》由 Haley Halcyon 创作，采用 CC BY 4.0，Quina 将它转换为 16 kHz 单声道。界面音效由 Kenney 制作，采用 CC0 1.0。Mitr 字体来自 Mitr Project Authors 和 Cadson Demak，采用 SIL OFL 1.1。作者将完整声明嵌入原始 `.nds`。 [发行版本](https://github.com/Coimbrice/quina-ds/releases/tag/v1.0) · [MIT 许可](https://raw.githubusercontent.com/Coimbrice/quina-ds/v1.0/LICENSE) · [第三方声明](https://raw.githubusercontent.com/Coimbrice/quina-ds/v1.0/THIRD_PARTY.txt)
- **2048 for 3DS v1.1.1（Nintendo 3DS）** 由 Carlos “0rientd” Henrique 移植，基于 Maurits van der Schee 的 `2048.c`。两个项目均采用 MIT。随包的 `2048-3ds.3dsx` 是作者发行的同一文件。 [发行版本](https://github.com/0rientd/2048-port-3ds/releases/tag/v1.1.1) · [移植版许可](https://raw.githubusercontent.com/0rientd/2048-port-3ds/v1.1.1/LICENSE) · [原项目许可](https://raw.githubusercontent.com/mevdschee/2048.c/master/LICENSE)

样本文件及其 SHA-256 记录在下载脚本中。 [样本下载脚本](../Scripts/fetch-fixtures.py)
