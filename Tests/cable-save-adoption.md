# 掌机联机存档采用

在游戏内分别保存两位玩家的进度并回到游戏库。从原玩家 1 的游戏卡片重新打开联机设置，选择同一位玩家 2。在「联机存档」中可把一位或两位玩家的进度设为单人进度。同一款游戏开双人时，请先明确选择一位玩家。后来可用「恢复采用前的进度」和「切回联机进度」往返，两套进度各自保存。

采用完成后，游戏库在一次提交中更新所选游戏的存档位置。应用将每份普通存档复制到对应游戏的 `Cable Save Profiles` 目录。GBA 联机内核为每位玩家分配 128 KiB，单人内核也支持较小的卡带存储。采用时根据内核和已有存档确认大小，缩小缓冲区前会检查尾部是否全部为擦除值 `0xFF`。 [mGBA 卡带存储实现](https://github.com/mgba-emu/mgba/blob/master/src/gba/savedata.c)

GBA 使用 Flash1M 和 RTC 的卡带会在各自的 `Player 1.sav`、`Player 2.sav` 里记录 16 字节时钟数据。有线和无线模式沿用当前联机档。第一次联机可以使用两份单人档，后续重开读回各自的联机时钟。旧的 128 KiB 联机档可从同一玩家当前的单人档读入有效时钟，继续使用联机档原有的 Flash 进度。手动选定的导入档以文件里的进度和时钟为准。采用、恢复和切回操作都会切换所选进度里的时钟。 [时钟与复测](gba-cartridge-clock.md)

单人和联机的 MBC3 时钟使用各自的内核格式。0.62.0 在首次复制单人进度时一并转换已有时钟，采用联机进度时将时钟与对应的卡带 RAM 存在同一套档位。恢复采用前的进度时会读取那套进度自己的时钟。旧版已采用的档位首次启动可沿用旧共享时钟，接下来分别保存。《水晶》日版的 MBC30 可使用 64 KiB 的卡带 RAM。 [MBC3 与 RTC](https://gbdev.io/pandocs/MBC3.html) · [卡带 RAM 容量](https://gbdev.io/pandocs/The_Cartridge_Header.html#0149--ram-size)

从项目根目录可运行下面的测试。原创诊断卡带分别验证两台 GB／GBC 的串口收发与写回，以及两台 GBA 的卡带存档。Swift 回归另外覆盖成对采用、恢复和切回、锁冲突、提交失败清理，以及同一条目采用玩家 2。 [GB／GBC 诊断](gb-link-behavior.py) · [GBA 诊断](gba-link-behavior.py) · [采用回归测试](HandheldStudioTests/CableLinkSavesTests.swift)

```sh
python3 Tests/gb-link-behavior.py
python3 Tests/gba-link-behavior.py
swift test --filter 'cableSaveAdoption|ClassicBatteryTests|gameBoyClockFollowsLinkAdoptionAndColdBoot'
./Scripts/build-app.sh
```

签名版从原创 GB／GBC 和 GBA 联机样本采用了两位玩家的存档，重开单人后各自读出联机阶段写入的标记。用同一款 GBA 游戏联机时，选择玩家 2 只创建一份单人存档，恢复后可再次切回该份存档。GBA 测试也覆盖原生 32 KiB 存档和由擦除值填充至 128 KiB 的副本。 [签名版实测](../dist/Verification/Cable-Save-Adoption-Studio.log) · [GB／GBC 采用窗口](../dist/Verification/Handheld-Cable-Adoption-GB-GBC.png) · [GBA 单人读回](../dist/Verification/Handheld-Cable-Adoption-GBA-Solo.png) · [同一游戏选择玩家 2](../dist/Verification/Handheld-Cable-Adoption-Shared-P2.png)

另从作者发行版下载 `gbclock_v0.5.gb` 并核对 SHA-256 `560a745feb57ec02ba1c6bfcaa76c203d4abea4d7600ad548c0546c533824e2e`。签名版内置 mGBA 输出 180 帧。 [gbclock 发行版](https://github.com/kresp0/gbclock/releases/tag/v0.4)
