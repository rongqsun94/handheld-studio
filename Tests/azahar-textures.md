# 3DS 材质包复测

在 Apple M2 Max 上，使用 Handheld Studio 内置 Azahar 和 Vulkan 3× 运行 devkitPro 的公开贴图立方体。测试样本是用原始程序封装的 `cube.cxi`，Title ID 为 `000400000F571101`。替换图是为本次复测原创的 256×256 四色图。它与实测转储的 64×64 原始纹理使用同一个 Azahar 文件名 `tex1_64x64_A82296B2312539A4_13_mip0.png`。 [公开示例源码](https://github.com/devkitPro/3ds-examples/tree/be2001fee08cf8ec7d3366e095e83f6f75da8942/graphics/gpu/textured_cube) · [CXI 样本构建](azahar-vulkan-resolution.md#样本) · [Azahar 材质包格式](https://citra.azahar-emu.org/help/feature/custom-textures/) · [原创测试材质包](../dist/Verification/3DS-Texture-Pack-Public-Cube.zip)

## 在应用内复测

1. 按样本构建说明生成 `cube.cxi`，并将它加入 Handheld Studio 游戏库。选择内置启动方式，设定 3DS 分辨率为 3×。
2. 启动一次并查看原始立方体，关闭游戏窗口。解压测试材质包，在游戏库选中样本并打开「材质包…」，选择解压所得的文件夹。
3. 重新启动，立方体应显示四色方格。在游戏库关闭「启用材质包」后再次启动，立方体应恢复原有纹理。

签名版 0.37.0 在原始分辨率下自动启用 Vulkan 1×，随后在 3× 重复验证。导入坏文件时完整保留了已有材质包，关闭启用并重启后恢复原纹理。签名版也读回了 0.35.0 的软件即时存档，并验证了下屏触控。 [应用实测日志](../dist/Verification/3DS-Texture-Pack-App.log) · [导入界面](../dist/Verification/Handheld-3DS-Texture-Pack-Sheet.png) · [替换后画面](../dist/Verification/Handheld-3DS-Texture-Pack-After.png)

## 桥接层实测

每组独立启动并运行 90 帧。以下计数为 1200×1440 双屏帧上半部与四种测试颜色完全匹配的像素数。 [完整日志](../dist/Verification/3DS-Texture-Pack-Bridge.log)

| 启动配置 | 靛色 | 黄色 | 青色 | 洋红 |
| --- | ---: | ---: | ---: | ---: |
| 默认纹理，开启诊断转储 | 0 | 0 | 0 | 0 |
| 启用材质包，仅放入另一个 Title ID | 0 | 0 | 0 | 0 |
| 启用材质包，放入正确 Title ID | 43,641 | 43,647 | 42,819 | 42,803 |
| 在已安装的情况下关闭启用，再次启动 | 0 | 0 | 0 | 0 |

无替换的三组双屏帧逐字节相同。使用 `pack.json` 将散列 `A82296B2312539A4` 显式映射到子文件夹的 PNG，同样得到表中的四色像素数。旧格式移除 `pack.json` 并改用 Azahar 转储的旧散列 `75280E78AD99AFEE`，也得到相同结果。 [替换前](../dist/Verification/3DS-Texture-Pack-Bridge-Before.png) · [替换后](../dist/Verification/3DS-Texture-Pack-Bridge-After.png) · [停用后](../dist/Verification/3DS-Texture-Pack-Bridge-Disabled.png) · [原始纹理转储](../dist/Verification/3DS-Texture-Pack-Bridge-Dump.png)

另外以 DDS DX10 RGBA8 和 KTX 1.0 RGBA8 格式重新编码测试图，两者均显示四色图案。KTX 内使用 ASTC 4×4、6×6 和 8×6 压缩的测试图也显示四色图案。直接向修复后的内核提供假 PNG、错误 CRC、截断的 DDS 和缺少末尾压缩块的 KTX 等九种损坏图像，所得画面均与默认纹理逐字节一致。无效 JSON、选项类型和散列测试同样保留默认画面。 [DDS 文件头](https://learn.microsoft.com/en-us/windows/win32/direct3ddds/dds-header) · [KTX 1.0 规范](https://registry.khronos.org/KTX/specs/1.0/ktxspec.v1.html) · [Arm ASTC 编码器](https://github.com/ARM-software/astc-encoder/blob/main/Source/astcenc_symbolic_physical.cpp) · [验证日志](../dist/Verification/3DS-Texture-Pack-Bridge.log)

0.36.0 签名版 Vulkan 内核和新增材质保护的 Vulkan 内核双向读写即时存档。原始纹理及启用替换图的两种模式下，每个方向均复现了读取后取样的连续 31 帧上屏动画。 [双向读档日志](../dist/Verification/3DS-Texture-Pack-Bridge.log)
