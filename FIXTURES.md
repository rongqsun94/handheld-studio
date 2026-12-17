# 测试资源

在项目目录运行 `python3 Scripts/fetch-fixtures.py`。脚本从作者发布页下载到 `.build/fixtures`，逐项校验 SHA-256。已经校验通过的文件会直接复用。构建脚本把可用的六个平台演示样本加入本地应用包。

| 平台 | 本地文件 | 可验证的行为 | 来源 |
|---|---|---|---|
| GB、GBC、Super Game Boy | `libbet.gb` | 进入解谜关卡，按方向键移动。切换 Super Game Boy 可验证卡带配色和原生边框 | [Libbet and the Magic Floor v0.08](https://github.com/pinobatch/libbet/releases/tag/v0.08)，zlib 许可 |
| GB、GBC | `dmg-acid2.gb`、`cgb-acid2.gbc` | 160×144 显示，窗口、图层优先级和精灵合成。附作者提供的参考图 | [DMG Acid2 v1.0](https://github.com/mattcurrie/dmg-acid2/releases/tag/v1.0) · [CGB Acid2 v1.1](https://github.com/mattcurrie/cgb-acid2/releases/tag/v1.1)，MIT |
| GB | `rtc3test.gb` | MBC3 时钟读写、锁存和计时 | [rtc3test v004](https://github.com/aaaaaa123456789/rtc3test/releases/tag/v004)，Unlicense |
| GBC | `conways-conquerors.gbc` | 彩色显示和游戏内存档。这是作者发行的彩色版本，本地使用 `.gbc` 扩展名，文件内容一致 | [Conway's Conquerors v25](https://github.com/terriblecrow/Pocket-Conquerors/releases/tag/v25)，MIT |
| GBA | `varooom-3d.gba` | 赛车、输入、音频和 SRAM。脚本取发行压缩包里的标准速度版本 | [Varooom 3D](https://gvaliente.itch.io/varooom-3d) · [7.3.0 发行包](https://github.com/GValiente/butano/releases/tag/7.3.0)，代码 zlib，素材许可见作者说明 |
| DS | `quina.nds` | 双屏、触控键盘、音乐。点击下屏按键可输入字母 | [Quina v1.0](https://github.com/Coimbrice/quina-ds/releases/tag/v1.0) · [许可证与素材说明](https://github.com/Coimbrice/quina-ds#license) |
| 3DS | `2048-3ds.3dsx` | 进入 2048 棋盘，操作方向键 | [2048 for 3DS v1.1.1](https://github.com/0rientd/2048-port-3ds/releases/tag/v1.1.1)，MIT |
| 3DS | `minesweeper.cia` | 随包可从「导入测试游戏」安装并运行作者发布的原版 CIA。压缩后也可通过 ZCIA 导入。 | [Minesweeper 发行版 11](https://github.com/Cam-2002/Minesweeper-3DS/releases/tag/11)，GPL 3.0 |
| Switch | `2048-switch.nro` | 进入 2048 界面，操作方向键 | [2048 for Switch 1.1.0](https://github.com/BernardoGiordano/2048/releases/tag/1.1.0)，MIT |

这些资源适合验证各平台的运行管线和输入。具体宝可梦版本的兼容性，需要对自备的游戏文件逐款检查进入游戏、存档、重启读档及适用的双屏或联机功能。

`bash Tests/build-ds-wfc-fixture.sh` 构建原创 DS 网络诊断。签名版常规 DS 内核通过这份样本验证了接入点关联、DHCP 和本机回环 UDP 请求。 [复测方法](Tests/ds-wfc.md) · [运行记录](dist/Verification/DS-WFC-Loopback.log)

`python3 Tests/fixture-behavior.py` 使用当前项目的桥接层执行三项功能测试。Quina 的触控键盘输入会更新上下两块屏幕，Conway's Conquerors 的语言设置在导出 SRAM 并重新打开后仍然有效，rtc3test 验证新卡带的时钟初始化、导入数据与时钟运行状态。

`swift test --filter RuntimeTests.inputReplayRecreatesHomebrewAfterReopening` 使用 GB、GBC、GBA 和 DS 的公开样本验证输入回放。测试重新打开游戏并读取回放文件，比较录制与回放的末帧像素，检查 Quina 的触控是否改变两块屏幕，以及播放后原进度和 Conway's Conquerors 的语言存档是否恢复。DS 测试还会写入临时回放目录，并校验原系统资料与存档目录里的文件内容。

`Tests/build-azahar-camera-fixture.sh --verify` 编译原创 3DS 相机诊断程序，生成两张原创二维码，并用签名包中的内核验证 3DS 相机取帧、二维码解码、更换与清除图片。测试通过 3DS 的 CAM 服务获取像素，二维码由 3DS 程序中的 quirc 解码。生成器校验下载的 Nayuki 开源软件包，可复用本地缓存。 [3DS 测试源码](Tests/azahar-camera-guest.c) · [二维码生成器](Tests/build-camera-qr-fixtures.py) · [QR A 实测](dist/Verification/Handheld-3DS-Camera-QR-A.png) · [QR B 实测](dist/Verification/Handheld-3DS-Camera-QR-B.png)

`Tests/build-dsi-camera-public-fixtures.py` 下载并校验 Epicpkmn11 发布的 DSi 相机程序 v1.0.0（GPLv3），并生成内外镜头用的两张合成图。`Tests/build-dsi-save-fixture.py` 另外生成原创双模式卡带和 512 KiB 测试存档，可核对 DSi 执行和普通 DS 再次读取。 [作者原版](https://github.com/Epicpkmn11/dsi-camera/releases/tag/v1.0.0) · [复测步骤](Tests/dsi-mode.md)

`Tests/build-azahar-motion-fixture.sh` 构建随包的原创 `3DS Motion Diagnostic`。程序显示加速度计和陀螺仪的六轴读数，并用游戏内 SD 写入记录。独立复测还使用作者发布的 ROB 1.0。 [样本与复测](Tests/azahar-motion.md) · [ROB 发行版](https://github.com/Swiftloke/ROB/releases/tag/1.0)

`Tests/build-switch-dual-joy-con-fixture.py` 构建原创的 `Switch Dual Joy-Con Diagnostic`。程序在同一台模拟 Switch 中读取两个手柄的类型、按键、摇杆和六轴，可用于测试独立挥动与同时挥动。 [样本源码](Tests/switch-dual-joy-con-guest.c) · [按键与复测](Tests/switch-dual-joy-con.md)

`Tests/build-azahar-stereo-fixture.sh --public-example` 构建原创 3DS 双眼与触控诊断程序，并复建 devkitPro 的公开立体示例。打包时会收录已编译的原创诊断。可在「文件」菜单选择「导入测试游戏」，然后打开 `3DS Stereo Demo`。 [测试源码](Tests/azahar-stereo-guest.c) · [复测步骤和公开示例来源](Tests/azahar-stereo.md)

devkitPro 的公开 `time/rtc` 示例在上屏显示 3DS 读取的日期和时间。0.67.0 用未经修改的源码构建样本，复测内置时钟在软件和 Vulkan 模式的恢复。 [固定源码](https://github.com/devkitPro/3ds-examples/blob/be2001fee08cf8ec7d3366e095e83f6f75da8942/time/rtc/source/main.c) · [复测步骤](Tests/azahar-vulkan-native.md#主机日期和时间复测)

`python3 Tests/build-switch-motion-fixture.py` 生成原创 Switch 六轴诊断程序。程序限制可用手柄为掌机、左 Joy-Con 和右 Joy-Con，并读取各模式的加速度、角速度、摇杆和按键。打包时收录已编译的 `Switch Motion Diagnostic`。 [测试源码](Tests/switch-motion-guest.c) · [复测步骤](Tests/switch-motion.md) · [客体 HID 日志](dist/Verification/Eden-Input-Studio.log)

`Tests/build-ds-opengl-fixtures.sh --public-examples` 生成原创 DS 3D 诊断卡带，并构建固定版本的 BlocksDS 和 devkitPro 公开示例。打包时可收录原创诊断 `DS 3D Resolution Demo`，用于对照 3D 斜边、2D 图层与下屏触控。 [复测步骤和样本来源](Tests/ds-opengl.md)

GB／GBC 和 GBA 的联机测试使用项目内原创诊断程序。两端各自发送一个不同的数值，并将收到的值写入各自的卡带存档。GB／GBC 诊断程序还检查两份 MBC3 时钟的冷启动恢复。 [GB／GBC 测试](Tests/gb-link-behavior.py) · [GBA 测试](Tests/gba-link-behavior.py)

`python3 Tests/mbc30-behavior.py --evidence dist/Verification` 从 ZoomTen 的 v1.1 发行版下载 `MBC3_Test.gbc`，核对 SHA-256 后用签名包中的 mGBA 和 SameBoy 运行。诊断核对 4 MiB ROM 的 256 个存储区、64 KiB SRAM 的八个存储区和冷启动读档。SameBoy 双人会话还验证了两个玩家的 64 KiB 存档各自保留独立的数据。MBC30 是日版《水晶》使用的卡带控制器，正式游戏流程与卡带时钟单独验收。 [作者源码与 WTFPL 许可](https://github.com/ZoomTen/mbc30test/tree/7c9d6829dbf8bc65c3bcebb9a590d0de8513e4c9) · [诊断下载](https://github.com/ZoomTen/mbc30test/releases/tag/v1.1) · [实测日志](dist/Verification/Game-Boy-MBC30-Public.log) · [单人 ROM 验证](dist/Verification/Handheld-MBC30-ROM.png) · [单人 SRAM 验证](dist/Verification/Handheld-MBC30-SRAM.png) · [双人 SRAM 验证](dist/Verification/Handheld-MBC30-SameBoy-Link.png)

`python3 Tests/gba-wireless-behavior.py` 用锁定的工具链生成原创 GBA 无线主机和客机卡带。诊断在两块画面中报告连接及各自收到的值，测试同时读取两个卡带存档核对数据。 [原创卡带源码](Tests/gba-rfu-guest.cpp) · [公开无线驱动](https://github.com/afska/gba-link-connection)

`python3 Tests/gba-ereader-behavior.py` 生成原创点码和两份 GBA 诊断程序，核对硬件扫描得到的真实字节、点码队列顺序、联机传输及两端闪存。加 `--emit .build/ereader-fixtures` 可生成可导入游戏库的测试卡带及 RAW 文件。测试使用经典 raw2bmp 渲染代码生成 639×44 的单色点码图，扫描了 BMP 和 RAW。 [诊断源码](Tests/gba-ereader-guest.c) · [经典 BMP 生成代码](https://github.com/breadbored/nedclib/tree/749391c049756dc776b313c87da24b7f47b78eea) · [BMP 实测](dist/Verification/Handheld-GBA-eReader-BMP.png) · [RAW 实测](dist/Verification/Handheld-GBA-eReader-RAW.png)

`python3 Tests/gbc-infrared-behavior.py` 用 RGBDS 构建原创红外卡带，并经应用的 C 桥接验证分离的红外和串口行为。两台 GBC 各自把收到的红外脉冲计入卡带存档。加 `--emit-dir` 可生成两份可导入游戏库的测试卡带。 [诊断卡带源码](Tests/gbc-infrared-guest.asm)

`python3 Tests/ds-infrared-behavior.py` 使用 Xcode 工具构建两份原创 DS 红外诊断卡带，核对两端收到的数据、写入闪存的记录及重开后的读档。加 `--output .build/ds-infrared-roms` 可生成两份可导入游戏库的 `.nds`。诊断使用《黑／白》的卡带编号让内核选择相应硬件，截图标题来自游戏库的编号匹配。 [DS 原创诊断卡带](Tests/ds-infrared-guest.c) · [玩家 1 实测](dist/Verification/Handheld-DS-Infrared-Player1.png) · [玩家 2 实测](dist/Verification/Handheld-DS-Infrared-Player2.png) · [NTR-031 实物抓包](https://forums.nesdev.org/viewtopic.php?p=265546#p265546)

`python3 Tests/ds-walker-behavior.py` 生成原创 DS 诊断卡带、H8 固件和 EEPROM，驱动 DS 卡带的红外指令与 H8 串口。测试核对收到的字节、两端的画面、两份存档的准确变动和冷启动恢复。手动测试时，可用该脚本的 `--emit-rom` 生成 DS 文件，再用 H8 固件脚本的 `--output` 生成配件文件。签名版通过文件选择器导入两份资料，显示了 DS 与计步器的测试结果，并在重开后从各自的工作存档恢复。 [DS 诊断](Tests/ds-walker-guest.c) · [H8 诊断](Tests/ds-walker-h8-fixture.py) · [签名版双端画面](dist/Verification/Handheld-Pokewalker-Panel.png) · [签名版重开画面](dist/Verification/Handheld-Pokewalker-Panel-Restored.png)

`python3 Tests/gb-printer-behavior.py` 用 RGBDS 构建原创 GB 和 GBC 打印卡带，并核对串口打出的 160×80 点阵、四级灰度和不对称的上下留白。加 `--emit-dir` 可生成可导入游戏库的两份测试卡带，在游戏里按 A 打印。打印机的一个走纸单位对应 16 行。 [原创卡带源码](Tests/gb-printer-guest.asm) · [任天堂打印机规格](https://files.nekoblog.org/uploads/pdf/39999184-GameBoy-Programming-Manual.pdf#page=245)
