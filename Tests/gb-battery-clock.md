# GB／GBC MBC3 存档与时钟

在单人 mGBA 中打开带 MBC3 时钟的卡带后，可以从「更多」导入普通 `.sav`，或者导入在 SRAM 后附加 44 或 48 字节时钟的 `.sav`。普通 `.sav` 会沿用当前卡带时钟。「导出游戏内存档」输出纯 SRAM。「导出游戏内存档和时钟」输出一份附加 48 字节时钟的 `.sav`。导入前的两份文件分别备份为 `Before import.sav` 和 `Before import.rtc`。如果导入尚未完成就中断，下一次读取被影响的单人进度时会先恢复原来的 SRAM 和时钟。

44 字节格式的末尾是 32 位时间戳，导入时将时间戳对应到运行中的寄存器。48 字节格式没有来源标记，按桌面 mGBA 的写法理解，将 64 位时间戳对应到上次锁存的寄存器。BGB 的 48 字节格式把时间戳对应到保存时运行中的寄存器。当这两组寄存器不同，导入带正常时间戳的 BGB 48 字节文件可能从较早的锁存值继续计时。带 BGB 无主机时间标记的文件则从运行寄存器的值继续计时。工作台导出时将两组寄存器都对齐到当前的寄存器值和同一时间戳，两种读取方式都能接续时钟。 [BGB 格式](https://bgb.bircd.org/rtcsave.html) · [mGBA 实现](https://github.com/mgba-emu/mgba/blob/0756cfb071bf1031b60777cfa02efa360a015c32/src/gb/mbc.c#L626-L668)

```sh
swift test --no-parallel --filter 'GameBoyBatteryInterchangeTests|mGBAImportsExportsAndReopensGameBoyBatteryWithClock|gameBoyClockFollowsLinkAdoptionAndColdBoot'
```

测试中的 44 字节旧档在运行寄存器写着 17 点，锁存寄存器写着 5 点。客体导入后读到 17 点。48 字节桌面 mGBA 样本在锁存寄存器写着 6 点，时间戳早于测试时刻两小时，客体读到 8 点。另以无主机时间标记、不同寄存器值、损坏的时钟以及中断写入的文件验证边界。 [运行时测试](HandheldStudioTests/GameBoyBatteryInterchangeTests.swift)
