# GBA 卡带实时时钟

单人 mGBA 核心会将同时使用 128 KiB Flash 和 RTC 的卡带存档写成 131,088 字节，其中最后 16 字节记录卡带时钟。工作台的自动保存、退出保存和「更多 → 导出游戏内存档」都使用这个格式。把导出的文件改成与卡带文件相同的名称并保留 `.sav` 扩展名，即可交给桌面版 mGBA 的普通存档入口。 [桌面版存档源码](https://github.com/mgba-emu/mgba/blob/0756cfb071bf1031b60777cfa02efa360a015c32/src/gba/savedata.c#L606-L693)

通过卡带 GPIO 写入有效的日期、时间和 12／24 小时控制字段后，时钟随现实时间推进。重开游戏会从保存时刻继续计时。文件里的小时字段统一使用 24 小时格式，卡带在 12 小时模式下仍可读到下午标记。导入时会备份当前进度及其时钟。使用纯 Flash 存档替换时，卡带时钟从 Mac 当前时间起算。既有无法解析的 16 字节尾部仍会随原档导出。 [S-3511A 时钟数据表](https://www.rockby.com.au/DSheets/10110.pdf#page=7) · [DS 双卡进度](slot2-paired-adoption.md)

## 复测

```bash
HANDHELD_CORES="$PWD/dist/Handheld Studio.app/Contents/Resources/Cores/$(uname -m)" \
  swift test --no-parallel --filter GBACartridgeClockTests
python3 Tests/gba-flash-behavior.py --check-local-rtc
```

测试现场生成三个原创卡带程序，分别运行《红宝石》《蓝宝石》《绿宝石》的日版卡带硬件配置。程序先给两个 Flash 区各写一个字节，再通过 GPIO 设置日期和时间。工作台从正常游戏库启动，关闭后在新会话重新读回。额外测试覆盖软重启、单独改时间、12 小时下午标记、仅改变时钟控制时的自动保存、手动导出、导入与备份，以及旧的纯 Flash 文件。 [原创客体](gba-rtc-guest.s) · [运行时回归](HandheldStudioTests/GBACartridgeClockTests.swift)

iPad 和 Mac 共用桌面 GBA 存档的解析。iPad 游戏目录中的独立时钟文件优先。仅有经过核心识别的桌面时钟尾部时，首次保存会先写好独立时钟文件，再替换卡带存档。复测会阻断第一次时钟写入，核对原档仍能恢复时钟，并用实际核心检查重试、两种时钟并存和无法识别的尾部数据。

签名版从文件选择器导入上述三个原创程序，关闭工作台进程后重开。三个程序都读到了已推进的日期和时间，Flash 内容与首次保存逐字节一致。用未经修改的桌面 mGBA 0.10.5 核心也从实际保存文件读取了同一时钟。公开赛车程序 Varooom 3D 随后通过启动和画面回归，保存尺寸为其原有的 32 KiB。 [签名版实测记录](../dist/Verification/GBA-Cartridge-Clock.log) · [Varooom 3D 作者发行版](https://github.com/GValiente/butano/releases/tag/7.3.0)

### 联机时钟

同一套测试会生成两份不同日期和控制字段的卡带。两端先读入自己的单人时钟，再通过 GBA 有线联机互传数据。客体在确认对端数据后各自更新时钟。测试随后从无线模式重开，在普通游戏库里采用两份联机档，逐一冷启动读取时钟，并验证恢复旧档、切回和原 Flash 校验。此项覆盖只有 Flash 的旧联机档升级。 [联机实测记录](../dist/Verification/GBA-Link-Cartridge-Clock.log) · [联机存档操作](cable-save-adoption.md) · [有线内核说明](https://docs.libretro.com/library/mgba_splitscreen/)
