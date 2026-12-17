# ZIP 游戏导入复测

先运行 `python3 Scripts/fetch-fixtures.py` 下载并校验公开样本，再运行 `swift test --filter '(zipImport|ZIPImports|ZIPImport)'`。打包后可用 macOS 的文件选择器或拖放操作复测。 [六个平台的原始样本](../FIXTURES.md)

| 平台 | ZIP 中的测试文件 |
| --- | --- |
| GB | DMG Acid2，原文件 `dmg-acid2.gb` |
| GBC | Conway’s Conquerors，原文件 `conways-conquerors.gbc`，复测时重命名为 `康威征服者.gbc` |
| GBA | Varooom! 3D，原文件 `varooom-3d.gba` |
| DS | Quina，原文件 `quina.nds` |
| 3DS | 2048 for 3DS，原文件 `2048-3ds.3dsx` |
| Switch | 2048 for Switch，原文件 `2048-switch.nro` |

把文件放进不同平台的子目录并压缩成一个 ZIP。导入后应得到六个游戏。对数据目录 `Imported Games` 中的副本和对应原样本运行 `shasum -a 256`，两边的校验值应一致。分别启动六款游戏，确认各自的画面。Nintendo Switch 样本使用 Eden。

打开 GBC 样本，按 Return 进入菜单，用上方向键和 X 将语言从英语切到西班牙语。返回游戏库，退出应用并移走原 ZIP。重新打开应用，导入一个只装有相同 GBC 文件的改名 ZIP。游戏库应仍有六项，GBC 条目原有存档应保留。再次启动，确认游戏内菜单仍使用西班牙语。

自动化测试覆盖普通 ZIP、ZIP64、存储和 Deflate 条目、中文与旧式 CP437 文件名、并发重复导入及导入取消。测试也检查路径穿越、符号链接、CRC 损坏和带密码的游戏条目。 [Swift 测试](HandheldStudioTests/ROMArchiveImportTests.swift)

## 3DS 安装包

分别把作者发行的 `minesweeper.cia` 及 Azahar 生成的 `minesweeper.zcia` 放进各自 ZIP 的子目录。导入 ZIP 后点击游戏卡片安装并启动。用即时存档记录有画面的场景，退出应用，移走源 ZIP，再重开游戏卡片和即时存档。ZIP 中的游戏更新可单独解压，再从游戏卡片的更新管理安装。 [CIA 样本与 ZCIA 生成步骤](3ds-compression.md#cia-本体安装) · [CIA 重开画面](../dist/Verification/Handheld-3DS-CIA-ZIP-Reopen.png) · [ZCIA 重开画面](../dist/Verification/Handheld-3DS-ZCIA-ZIP-Reopen.png) · [本机运行测试](HandheldStudioTests/ThreeDSApplicationRuntimeTests.swift)
