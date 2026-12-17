# 3DS 立体显示复测

3DS 的上屏由游戏分别提供左眼和右眼画面。测试程序读取模拟主机的 3D 滑杆，让上屏三个物体产生不同程度的视差，并在画面角落用灰度记录收到的滑杆数值。下屏绘制触点，可检查每种显示模式的坐标。 [任天堂 3DS 手册](https://csassets.nintendo.com/noaext/image/private/t_KA_PDF/CTR_ops_eng?_a=DATAg1AAZAA0#page=13) · [Azahar 核心选项](https://docs.libretro.com/library/azahar/#core-options) · [原创诊断源码](azahar-stereo-guest.c)

| 模式 | 内核输出 | 验收内容 |
| --- | --- | --- |
| 2D | 400 × 480 | 上屏使用左眼，下屏 320 × 240。检查画面、触点及重新打开后的默认画面。 |
| 左右并排 | 800 × 480 | 上屏保留两幅完整的 400 × 240 图像，下屏仍只有一幅原尺寸图像。用 0%、20% 和 80% 深度检查左右眼顺序和位移，并点击画面中心两侧的下屏坐标。 |
| 红青 | 400 × 480 | 左眼提供红色通道，右眼提供绿色和蓝色通道。逐像素对照同一深度的左右并排输出，同时比对下屏像素和实际触点。 |

测试会在 2D 保存即时存档，在红青模式载入，再回到 2D 比对画面。在 `check-stereo` 的截图目录参数后追加上一版签名内核的路径，可检查新旧版本的 2D 画面，并在红青模式读回旧内核生成的即时存档。新版跨模式的比对覆盖完整画面。新旧版比对只允许上下屏右上角各一个像素有差异，对应本次修正的旋转缓冲区边界采样。 [签名版原创诊断日志](../dist/Verification/3DS-Stereo-Diagnostic.log)

## 本机复现

在 Handheld Studio 项目目录执行。`--public-example` 也会下载或复用固定提交的 devkitPro 源码，编译其原样立体示例。验证程序使用独立系统和存档目录，输出 PPM 文件。 [devkitPro 立体示例](https://github.com/devkitPro/3ds-examples/tree/be2001fee08cf8ec7d3366e095e83f6f75da8942/graphics/gpu/stereoscopic_2d)

```sh
./Tests/build-azahar-stereo-fixture.sh --public-example
work="$PWD/.build/azahar-stereo-fixture"
core="$PWD/dist/Handheld Studio.app/Contents/Resources/Cores/$(uname -m)/azahar_states_libretro.dylib"
profile="$(mktemp -d "$work/proof.XXXXXX")"
mkdir -p "$profile/system" "$profile/saves" "$profile/frames"
xcrun clang -std=c11 -Wall -Wextra -Werror -O2 -ISources/RetroBridge/include \
  Sources/RetroBridge/RetroBridge.c Tests/azahar-stereo-behavior.c -o "$work/check-stereo"
"$work/check-stereo" "$core" "$work/stereo.3dsx" "$profile/system" "$profile/saves" "$profile/frames"
xcrun clang -std=c11 -Wall -Wextra -Werror -O2 -ISources/RetroBridge/include \
  Sources/RetroBridge/RetroBridge.c Tests/azahar-stereo-public.c -o "$work/check-stereo-example"
"$work/check-stereo-example" "$core" "$work/stereoscopic_2d.3dsx" "$profile/system" "$profile/saves"
```

原样示例通过十字键上方向逐步增大画面视差。本机运行时，左右眼图案的中心从 207.8／207.8 像素移动到 235.8／179.8 像素。红青画面检出 2,154 个青色像素及 2,145 个红色像素。切回 2D 后，图案再次居中。 [签名版测试日志](../dist/Verification/3DS-Stereo-Public.log)

## 宝可梦作品的立体场景

| 发行版本 | 官方列出的立体场景 |
| --- | --- |
| X／Y、欧米伽红宝石／阿尔法蓝宝石 | 部分对战、剧情与演示场景。 [X／Y 软件详情](https://www.nintendo.co.jp/3ds/ekjj/detail/index.html) · [欧米伽红宝石／阿尔法蓝宝石软件详情](https://www.nintendo.co.jp/3ds/ecrj/detail/sp/index.html) |
| 太阳／月亮、究极之日／究极之月 | Poké Finder 拍摄功能。 [太阳说明书](https://csassets.nintendo.com/noaext/image/private/t_KA_PDF/manual-3DS-pokemon-sun-en?_a=DATAg1AAZAA0#page=13) · [月亮说明书](https://www.nintendo.co.jp/data/software/manual/242593.pdf#page=12) · [究极之日说明书](https://www.nintendo.co.jp/data/software/manual/295826.pdf#page=14) · [究极之月说明书](https://www.nintendo.co.jp/data/software/manual/295827.pdf#page=14) |

正版游戏内的这些场景仍待逐款运行验证。
