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
unified="$cores/melondsds_unified_libretro.dylib"
Scripts/clang-retro-bridge.sh -std=c11 -O2 -Wall -Wextra -Werror -DHANDHELD_NATIVE_OPENGL \
  Sources/RetroBridge/RetroGL.c \
  Tests/ds-opengl-behavior.c -framework OpenGL -o "$results/check"
"$results/check" "$unified" "$unified" \
  "$work/diagnostic.nds" "$results" "$work/colored_polygon.nds" "$work/Simple_Tri.nds"
HANDHELD_CORES="$cores" python3 Tests/slot2-behavior.py --opengl "$unified"
HANDHELD_CORES="$cores" swift test --filter inputReplayRecreatesHighResolutionDSAfterReopening
```

也可将 `cores` 设为签名 App 中的 `Contents/Resources/Cores/arm64`，并向 Slot-2 命令传入 `--stock "$PWD/Cores/arm64/melondsds_libretro.dylib"`。测试验证三种倍率下的即时存档恢复、1× 软件和 3× OpenGL 互读存档，以及 OpenGL 在首帧之前读档。Slot-2 在 1× 软件与 3× OpenGL 下核对卡带编号、SRAM 和 Flash 写回。3× 回放用完整画面哈希验证 Quina 的最后一帧，并检查退出后能恢复原画面。 [分辨率测试代码](ds-opengl-behavior.c) · [卡槽测试代码](slot2-behavior.py) · [输入回放测试代码](HandheldStudioTests/InputReplayRuntimeTests.swift) · [Quina v1.0](https://github.com/Coimbrice/quina-ds/releases/tag/v1.0)

可以用已有的新旧内核验证即时存档双向兼容。脚本在各自的新会话中恢复同一份 Quina 存档，然后比较两路各 42 帧的原始 RGBA 和立体声 PCM。1× 使用 Clock，2× 至 4× 使用 OpenGL。每种倍率都检查默认设置和偏好解释器设置。传入统一内核时，可以让对应版本的两个参数使用同一个 dylib。

```sh
python3 Scripts/fetch-fixtures.py --fixture quina.nds
previous=/path/to/previous/Cores/arm64
candidate=/path/to/candidate/Cores/arm64
python3 Tests/ds-historical-states.py \
  --old-clock "$previous/melondsds_clock_libretro.dylib" \
  --old-opengl "$previous/melondsds_opengl_libretro.dylib" \
  --new-clock "$candidate/melondsds_clock_libretro.dylib" \
  --new-opengl "$candidate/melondsds_opengl_libretro.dylib" \
  --report .build/ds-historical-states.json
```

如果两个目录都含对应的 `.provenance`，还可用 App 复测旧快存和原始输入回放。用例确认实际选择了各自的 Clock 或 OpenGL 产物，并核对回放前后的完整画面和存档。

```sh
HANDHELD_DS_PREVIOUS_SPECIALIZED_CORES="$previous" HANDHELD_DS_NEW_SPECIALIZED_CORES="$candidate" \
  swift test --no-parallel --filter rebuiltSpecializedDSReplaysKeepThePreviousRendererCohorts
```

## Mac 播放窗口

Mac 上单人运行 DS 2×、3× 和 4× 时，OpenGL 将游戏画面复制到可由 Metal 采样的 IOSurface。OpenGL 完成写入后才交付画面，等待 GPU 或槽位时播放窗口保留上一帧。截图和即时存档按需获取 CPU 图像，录制期间使用 CPU 图像。用 `HANDHELD_METAL_DISPLAY=0` 可以复测 CoreGraphics 路径。 [Apple Metal 的 IOSurface 纹理接口](https://developer.apple.com/documentation/metal/mtldevice/maketexture%28descriptor%3Aiosurface%3Aplane%3A%29)

```sh
env -u HANDHELD_METAL_DISPLAY HANDHELD_VERIFY_OPENGL_METAL=1 HANDHELD_PERF_REPORT=1 \
    swift test --no-parallel --filter MacOpenGLMetalRuntimeTests
```

桌面回归使用真实的播放窗口，核对两个屏幕的像素、暂停截图和回退后的同一帧，并检查普通播放期间的 OpenGL 读回与 CPU 图像拷贝计数。 [窗口测试](HandheldStudioTests/MacOpenGLMetalRuntimeTests.swift)
