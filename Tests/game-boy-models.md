# Game Boy 主机模式复测

从游戏库选中 GB 或 GBC 游戏，在底部或右键菜单打开「Game Boy 主机模式」。支持 Super Game Boy 强化显示的卡带可以选择带边框或无边框。仅支持 Game Boy Color 的卡带可选择自动或 Game Boy Color。模式按游戏保存，下次单人启动生效。 [卡带头说明](https://github.com/gbdev/pandocs/blob/master/src/The_Cartridge_Header.md) · [mGBA 主机模式](https://docs.libretro.com/library/mgba/)

不同模式共用游戏内存档及卡带时钟。即时存档按主机模式分别保存，切回自动模式可以读取此前的即时存档。输入回放也要求录制时的模式。联机线和打印机由各自的内核启动。 [操作说明](../README.md#操作)

```sh
python3 Scripts/fetch-fixtures.py
./Scripts/build-app.sh
python3 Tests/game-boy-model-behavior.py
swift test --filter gameBoyModels
```

Libbet 在自动模式输出 160×144。Super Game Boy 带边框模式输出 256×224，可显示游戏内置的边框。隐藏边框后保留调色板，输出为 160×144。另用 Conway’s Conquerors 切换菜单语言，冷启动后在另一主机模式从同一份 8 KiB 卡带存档读回。rtc3test 用于核对 MBC3 时钟数据和计时。 [公开样本来源](../FIXTURES.md)

签名版 0.45.0 重开应用后从游戏库按已保存的模式启动。切回自动模式读到了切换前的即时存档。运行时测试核对了 Super Game Boy 读档后相同按键产生的画面，并验证了同一回放需要同一主机模式。 [签名版画面](../dist/Verification/Handheld-Super-Game-Boy.png) · [本机实测记录](../dist/Verification/Game-Boy-Models-Studio.log)
