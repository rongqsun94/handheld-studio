# 3DS Vulkan 内部渲染分辨率复测

Mac 上使用独立 Azahar 的 Vulkan 渲染器。上屏原始大小为 400×240。应用按游戏配置倍率。下面的测试通过 Azahar 的截图功能读取渲染结果，截图倍率使用当前内部渲染设置。 [Azahar 图形选项](https://docs.libretro.com/library/azahar/#graphics)

## 样本

项目的原创立体诊断绘制一个边缘固定的圆，并用绿色方块显示收到的触控坐标。公开样本使用 devkitPro 的贴图立方体。它通过 PICA 200 提交带贴图的几何并按帧旋转。 [原创诊断](azahar-stereo-guest.c) · [devkitPro 原始示例](https://raw.githubusercontent.com/devkitPro/3ds-examples/be2001fee08cf8ec7d3366e095e83f6f75da8942/graphics/gpu/textured_cube/source/main.c)

Azahar 2127.1.1 中，裸 `.3dsx` 启动器不提供 Title ID。将原创诊断和公开示例各自封装成 CXI，可用它们的测试 Title ID 验证按游戏加载的设置。封装保留原程序。 [Azahar 按标题读取配置的代码](https://github.com/azahar-emu/azahar/blob/2127.1.1/src/citra_qt/citra_qt.cpp#L1619-L1633)

公开立方体从上面的固定版本源码构建，使用 devkitPro 的 3DS 工具链在 `graphics/gpu/textured_cube` 目录下运行 `make`。下例沿用本机验证缓存的 `textured_cube.3dsx` 路径。

```sh
Tests/build-azahar-stereo-fixture.sh
Tests/build-azahar-save-fixture.sh
work="$PWD/.build/azahar-vulkan-qa"
mkdir -p "$work"
tool=.build/azahar-save-fixture/cxitool
"$tool" --name HH3D --code CTR-HB-HHQ2 --tid 000400000F571102 \
  .build/azahar-stereo-fixture/stereo.3dsx "$work/stereo.cxi"
"$tool" --name HH3D --code CTR-HB-HHQ1 --tid 000400000F571101 \
  .build/azahar-pica-verification/fixtures/textured_cube.3dsx "$work/cube.cxi"
```

运行立体诊断，在独立 Azahar 中使用默认上下屏布局，并将截图倍率设为自动。分别用内部倍率 1×、2×、3× 启动，进入 `Tools → Capture Screenshot` 保存画面。以下命令检查画布大小和圆边缘的采样。

```sh
python3 Tests/azahar-vulkan-resolution.py 1x.png 2x.png 3x.png
```

## 实测

Azahar 2127.1.1 的 1×、2×、3× 截图分别为 400×480、800×960、1200×1440。2× 和 3× 的圆边缘分别有 76 和 132 个原始像素范围同时含有准确的圆与背景颜色。1×、2× 和 3× 的输入验证都覆盖了下屏坐标 (67,77) 和 (235,165)。3× 启动后的状态栏曾显示 60 FPS。 [1× 原始截图](../dist/Verification/Azahar-Vulkan-1x.png) · [3× 原始截图](../dist/Verification/Azahar-Vulkan-3x.png) · [3× 下屏触点](../dist/Verification/Azahar-Vulkan-3x-Touch.png)

Azahar 2126.2 以 4× 运行公开的贴图立方体，输出 1600×1920 的双屏画面。上屏取样包含 13,967 个不同的 RGB 值。 [4× 贴图实测](../dist/Verification/Azahar-Vulkan-2126.2-4x.png) · [实测日志](../dist/Verification/3DS-Vulkan-Rendering.log)
