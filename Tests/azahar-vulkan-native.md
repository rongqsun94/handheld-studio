# 内置 3DS Vulkan 复测

Handheld Studio 的内置 3DS Vulkan 模式通过 MoltenVK 把 Azahar 画面交给应用。默认呈现路径由离屏 Vulkan 设备读回双屏像素。测试机为 Apple M2 Max，MoltenVK 版本为 1.4.1，协商的应用接口为 Vulkan 1.1。曾用已知像素实测 libretro 默认 RGBA 与协商 v2 的 BGRA 图像，两路读回均逐字节一致。 [libretro Vulkan 接口](https://github.com/libretro/RetroArch/blob/master/libretro-common/include/libretro_vulkan.h) · [MoltenVK 文档](https://github.com/KhronosGroup/MoltenVK/blob/v1.4.1/Docs/MoltenVK_Runtime_UserGuide.md) · [验证日志](../dist/Verification/3DS-Native-Vulkan-Camera.log)

## 构建与渲染复测

在 Apple 芯片 Mac 上，从项目根目录运行。需要已获取的独立 Azahar，用来提供其随附的 MoltenVK 动态库。

```sh
./Scripts/build-azahar.sh --vulkan
./Scripts/build-app.sh
Tests/build-azahar-stereo-fixture.sh
```

原生桥接测试检查 1×、2×、3×、双眼并排画面和下屏坐标。3× 时，132 个原生像素单元内同时出现了几何前景色和背景色。原创诊断还验证了软件版和 Vulkan 3× 即时存档双向恢复，恢复结果由客体下屏触控标记核对。 [桥接测试源码](azahar-vulkan-bridge.c) · [桥接验证日志](../dist/Verification/3DS-Vulkan-Bridge.log)

```sh
work="$PWD/.build/azahar-vulkan-replay"
mkdir -p "$work/system" "$work/saves"
cores="$PWD/dist/Handheld Studio.app/Contents/Resources/Cores/arm64"
molten="$PWD/dist/Handheld Studio.app/Contents/Frameworks/libMoltenVK.dylib"
Scripts/clang-retro-bridge.sh -O2 -std=c11 -Wall -Wextra -Werror \
  -DHANDHELD_NATIVE_OPENGL -DHANDHELD_NATIVE_VULKAN \
  Sources/RetroBridge/RetroGL.c \
  Sources/RetroBridge/RetroVK.c Tests/azahar-vulkan-bridge.c -framework OpenGL -o "$work/check"
"$work/check" "$cores/azahar_vulkan_libretro.dylib" "$cores/azahar_vulkan_libretro.dylib" \
  "$molten" "$PWD/.build/azahar-stereo-fixture/stereo.3dsx" "$work/system" "$work/saves"
```

同一个 3DS Stereo Demo 可用来验证实验性 Metal 直连。测试让 Metal 等待 Vulkan 导出的共享事件，然后读取 GPU 纹理，与按需生成的 CPU 帧逐字节比较。它还检查触控、三个纹理都被占用时的 CPU 回退、释放后的恢复，以及关闭会话后仍可使用已持有的纹理。 [原生验证源码](azahar-metal-handoff.m)

```sh
Scripts/clang-retro-bridge.sh -O2 -Wall -Wextra -Werror -fobjc-arc \
  -DHANDHELD_NATIVE_OPENGL -DHANDHELD_NATIVE_VULKAN \
  Sources/RetroBridge/RetroGL.c \
  Sources/RetroBridge/RetroVK.c Tests/azahar-metal-handoff.m \
  -framework Foundation -framework OpenGL -framework Metal -o "$work/check-metal"
"$work/check-metal" "$cores/azahar_vulkan_libretro.dylib" "$molten" \
  "$PWD/.build/azahar-stereo-fixture/stereo.3dsx" "$work/system" "$work/saves"
```

两份 devkitPro 公开示例还通过了 Vulkan 3× 的存档复现测试。贴图立方体和法线贴图分别在读档后精确复现了 31 帧的取样画面。编译上述桥接测试时，把测试源码换成 `Tests/azahar-pica-state.c`，运行时依次传入 Vulkan 内核、示例 ROM、系统目录、存档目录、MoltenVK 库和倍率 `3`。 [状态测试源码](azahar-pica-state.c) · [devkitPro 公开示例](https://github.com/devkitPro/3ds-examples/tree/be2001fee08cf8ec7d3366e095e83f6f75da8942/graphics/gpu)

签名版从游戏库选中 Vulkan 3×，并加载了 0.35.0 在软件模式写入的即时存档。原先的触点和恢复后的触点在下屏上相差不到一个百分点。随后签名版接收了新触点。计数诊断还依次从软件写入 1、从 Vulkan 读入 1 并写入 2、从软件冷启动读回 2。 [签名应用和自动化测试](../dist/Verification/3DS-Native-Vulkan-App.log) · [旧存档恢复画面](../dist/Verification/Handheld-3DS-Native-Vulkan-Restored.png)

## 即时存档复测

0.64.0 使用分块解压，恢复前会读完整个压缩流以检查文件是否截断、校验错误或含非法尾部。解码窗口上限为 128 MiB。统一核心的软件和 Vulkan 模式都使用 Azahar 的 CST 格式，游戏和更新标识仍须匹配。 [Azahar 上游实现](https://github.com/azahar-emu/azahar/pull/3007) · [本地补丁](../Scripts/patches/azahar-state-stream.patch)

在 M2 Max 上，对照 0.63.0 和 0.64.0 的打包核心，使用相同的旧档和两份公开贴图样本。首次读档的额外物理内存取调用期间的进程 `phys_footprint` 峰值减去调用前的值。耗时中位数取同一进程的六次读档。每次恢复均比较 31 帧正在播放的动画。 [测量结果、签名指纹与存档验证](../dist/Verification/3DS-Streaming-States.log)

在 0.63.0 的软件模式和 Vulkan 3× 分别打开 `3DS Stereo Demo`，点下屏不同位置，再用 ⇧⌘1 写即时档。关闭游戏，从 0.64.0 分别用两种渲染模式重新打开，用 ⌘1 恢复旧档。等待游戏继续出帧，再点击另一位置，确认恢复的标记被新触点替换。测试中两份旧档的 SHA-256 均保持一致。 [软件档用 Vulkan 恢复](../dist/Verification/3DS-Streaming-Software-State-in-Vulkan.png) · [Vulkan 档用软件恢复](../dist/Verification/3DS-Streaming-Vulkan-State-in-Software.png)

用打包核心的软件模式运行 2048 和扫雷的存档回归检查。2048 还会确认读入截断档失败后，现有棋盘可继续运行。

```sh
./Scripts/check-azahar-states.sh \
  "$PWD/dist/Handheld Studio.app/Contents/Resources/Cores/arm64/azahar_vulkan_libretro.dylib"
```

## 主机日期和时间复测

0.67.0 的内置 Azahar 在默认时钟模式按 Mac 的本地日期和时间更新时间页。暂停期间按真实时间计时，恢复旧即时档时重新对齐。客体的 CPU tick 继续由各核计时，固定时钟和录像所指定的时间由 Azahar 原有分支处理。即时存档沿用既有的 CST 和共享页布局。 [Azahar 暂停时钟报告](https://github.com/azahar-emu/azahar/issues/925) · [3DS 时间页结构](https://3dbrew.org/wiki/Configuration_Memory#Shared_Memory_Page_For_ARM11_Processes) · [本地补丁](../Scripts/patches/azahar-host-clock.patch)

用 devkitPro 在 `3ds-examples` 的 `time/rtc` 目录构建公开样本。冷启动后记录上屏日期和时间，暂停数秒后恢复，再使用快进。也可以在旧版用 ⇧⌘1 写即时档，过几秒从新版用 ⌘1 加载，等待客体再次出帧，核对画面中的时间。双渲染器原生检查还对照了 `osGetTime`、PTM 系统时间和客体 CPU tick。 [原版示例](https://github.com/devkitPro/3ds-examples/blob/be2001fee08cf8ec7d3366e095e83f6f75da8942/time/rtc/source/main.c) · [测试数据](../dist/Verification/3DS-Host-Clock.log)

## 相机复测

Vulkan 3× 的原创相机诊断实测读出了两张二维码。测试覆盖 YUV422 与 RGB565、三个镜头、水平和垂直翻转、停止与恢复、清除图像、重启及新会话。相机数据由本地图片提供。以下复用同一个客体与测试程序，用 3× 播放并对照原始坐标处的中心像素。 [原创相机诊断](azahar-camera.md) · [验证日志](../dist/Verification/3DS-Native-Vulkan-Camera.log)

```sh
Tests/build-azahar-camera-fixture.sh
python3 Tests/build-camera-qr-fixtures.py --output .build/camera-reference
work="$PWD/.build/azahar-vulkan-camera-test"
mkdir -p "$work/system" "$work/saves"
python3 - "$work/camera.c" <<'PY'
from pathlib import Path
import sys

source = Path("Tests/azahar-camera-behavior.c").read_text()
source = source.replace("frame.pixels + y * frame.stride + x * 4",
                        "frame.pixels + (y * 3 + 1) * frame.stride + (x * 3 + 1) * 4", 1)
source = source.replace("frame.width != 400 || frame.height != 480",
                        "frame.width != 1200 || frame.height != 1440")
source = source.replace("rb_create(args[1], args[2], args[3], args[4], error, sizeof(error))",
                        "rb_create_3ds_high_resolution(args[1], args[2], args[3], args[4], "
                        'getenv("HANDHELD_CAMERA_MOLTENVK"), 3, error, sizeof(error))')
Path(sys.argv[1]).write_text(source)
PY
Scripts/clang-retro-bridge.sh -O2 -std=c11 -Wall -Wextra -Werror \
  -DHANDHELD_NATIVE_OPENGL -DHANDHELD_NATIVE_VULKAN \
  Sources/RetroBridge/RetroGL.c \
  Sources/RetroBridge/RetroVK.c "$work/camera.c" -framework OpenGL -o "$work/check"
HANDHELD_CAMERA_MOLTENVK="$PWD/dist/Handheld Studio.app/Contents/Frameworks/libMoltenVK.dylib" \
  "$work/check" "$PWD/dist/Handheld Studio.app/Contents/Resources/Cores/arm64/azahar_vulkan_libretro.dylib" \
  "$PWD/.build/azahar-camera-fixture/camera.3dsx" "$work/system" "$work/saves" \
  "$PWD/.build/camera-reference/Camera-QR-A.ppm" "$PWD/.build/camera-reference/Camera-QR-B.ppm"
```

MoltenVK 会记录 Metal 无法禁用图元重启的警告。警告在上述测试中出现，实测渲染、触控和相机检查均完成。该限制在 MoltenVK 的运行指南中有说明。 [MoltenVK 的动态状态限制](https://github.com/KhronosGroup/MoltenVK/blob/v1.4.1/Docs/MoltenVK_Runtime_UserGuide.md)
