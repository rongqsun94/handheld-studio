# DS 立体图形分辨率复测

测试卡带在 DS 的 3D 引擎中绘制一个带斜边的三角形。上屏的青色矩形由独立的 2D 图层绘制，下屏使用 2D 位图，并在收到触控后画出黄色十字。测试比较两种渲染方式的实测像素，并在切换内核后比对读档结果。 [原创测试卡带](ds-opengl-guest.c) · [melonDS DS 画面选项源码](https://github.com/JesseTG/melonds-ds/blob/f394adbacb5722ee97c1b37c8064da9a25818310/src/libretro/config/definitions/video.hpp#L54-L76)

原创卡带源代码采用 CC0 1.0。随卡带分发的许可说明也保留了 BlocksDS 和工具链的许可条款与源码地址。 [卡带许可说明](ds-opengl-licenses.txt)

每个原始像素对应放大画面中的一组像素。测试统计三角形斜边处同时含三角形颜色和背景色的原始像素组。2×、3× 和 4× 的实测分别有 354、470 和 530 组。上屏 2D 图层的对齐位置和下屏触控位置均与原生画面一致。下屏的颜色比较允许内核将 5 位颜色转换为 8 位时产生的数值差异。

两份原样公开示例也在 3× 下绘制了正常的上屏几何。BlocksDS 的 `colored_polygon` 源码以 CC0-1.0 公开。 [BlocksDS 原始示例](https://raw.githubusercontent.com/blocksds/sdk/4cb20e427ba475a9d3feb83ba6b86f536c9447e8/examples/graphics_3d/colored_polygon/source/main.c) · [devkitPro Simple_Tri 原始示例](https://raw.githubusercontent.com/devkitPro/nds-examples/f1ba715a451c6407f8b0f805999d0153062ff552/Graphics/3D/Simple_Tri/source/main.cpp)

签名内核也通过了 BlocksDS 的直接 RGBA 纹理和调色板压缩纹理测试。3× 输出的中心区域分别包含 3,942 和 1,090 种 RGB 颜色。与软件 1× 画面逐点对照时，两份样本的所有稳定纹理采样点都一致，允许每个通道最多 4 个色阶的转换差异。 [直接纹理源代码](https://raw.githubusercontent.com/blocksds/sdk/4cb20e427ba475a9d3feb83ba6b86f536c9447e8/examples/graphics_3d/basic_texture/source/main.c) · [压缩纹理源代码](https://raw.githubusercontent.com/blocksds/sdk/4cb20e427ba475a9d3feb83ba6b86f536c9447e8/examples/graphics_3d/compressed_texture/source/main.c)

0.33.0 签名版本通过了卡带像素、即时存档、Slot-2 和 3× 输入回放验证。 [签名版本实测日志](../dist/Verification/DS-OpenGL-Behavior.log)

## 本机复测

构建脚本使用固定镜像生成原创示例，并按需获取两个公开示例的固定版本。以下命令基于已构建的内核，测试输出放入单独的临时目录。

```sh
Tests/build-ds-opengl-fixtures.sh --public-examples
work="$PWD/.build/ds-opengl-fixtures"
results="$(mktemp -d "$work/verify.XXXXXX")"
cores="$PWD/Cores/$(uname -m)"
xcrun clang -std=c11 -O2 -Wall -Wextra -Werror -DHANDHELD_NATIVE_OPENGL \
  -ISources/RetroBridge/include Sources/RetroBridge/RetroBridge.c \
  Sources/RetroBridge/RetroGL.c Tests/ds-opengl-behavior.c -framework OpenGL -o "$results/check"
"$results/check" "$cores/melondsds_libretro.dylib" "$cores/melondsds_opengl_libretro.dylib" \
  "$work/diagnostic.nds" "$results" "$work/colored_polygon.nds" "$work/Simple_Tri.nds"
HANDHELD_CORES="$cores" python3 Tests/slot2-behavior.py --opengl "$cores/melondsds_opengl_libretro.dylib"
HANDHELD_CORES="$cores" swift test --filter inputReplayRecreatesHighResolutionDSAfterReopening
```

也可将 `cores` 设为签名 App 中的 `Contents/Resources/Cores/arm64`。测试验证三种倍率下的即时存档恢复、原生软件内核和 3× OpenGL 内核相互读档，以及 OpenGL 在首帧之前读档。Slot-2 测试从 DS 读取 GBA 卡带编号，并验证一个电池存档字节的改动会写回，其余数据保持原样。3× 输入回放运行公开的 Quina 示例，用完整画面哈希验证回放最后一帧，并检查退出回放后能恢复原来的画面。 [分辨率测试代码](ds-opengl-behavior.c) · [卡槽测试代码](slot2-behavior.py) · [输入回放测试代码](HandheldStudioTests/InputReplayRuntimeTests.swift) · [Quina v1.0](https://github.com/Coimbrice/quina-ds/releases/tag/v1.0)
