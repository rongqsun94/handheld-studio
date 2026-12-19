# DS 时钟同步复测

右键 DS 游戏卡片，在「DS 时钟（下次启动）」中选择「跟随 Mac 本地时间」或「随模拟运行」。默认跟随 Mac 当前时区的日期和时间。暂停、快进或读取即时存档后，时钟会在内核下一次运行时同步。「随模拟运行」时，时钟随模拟帧推进，即时存档可以恢复当时的时间。录制和回放输入期间，时钟从捕获的状态随模拟推进，完成后恢复游戏卡片所选的模式。独立 DSi 程序使用自己的时钟设置。

## 生成诊断卡带

在项目根目录执行：

```sh
python3 Tests/ds-rtc-behavior.py --build-only --output .build/fixtures
```

输出 `.build/fixtures/ds-host-clock.nds`。诊断程序的 ARM7 通过 DS 的 RTC 串行接口读取七个 BCD 日期时间字节和状态字节。ARM9 把同样的八个字节画到上屏。测试会核对原始内存和实际画面。这个诊断使用原创程序。 [源码](ds-rtc-guest.c) · [Nintendo DS RTC 寄存器说明](https://problemkaputt.de/gbatek.htm#dsrealtimeclockrtc)

## 核对签名内核

```sh
python3 Scripts/fetch-fixtures.py
python3 Tests/ds-rtc-behavior.py --time-zone Asia/Shanghai
```

测试覆盖软件、Slot-2、OpenGL 3× 和红外联机内核，以及实际插入 GBA 卡带和临时电池存档时的 Slot-2 路径。带可写 GBA 存档的组合无法建立即时存档，仍会检查时钟、关闭重开和快进。指定 `--core software` 或 `--core opengl` 可以单独运行。用 `--cores DIRECTORY` 指向另一个签名内核目录，或用 `--skip-writable` 只检查 DS 卡带。测试只在自己的进程设置时区，保留 Mac 的系统设置。 [公开 GBA 样本来源](../FIXTURES.md)

观察关闭同步时的暂停和快进，再打开同步并重复这两段。测试还用同一份即时存档验证两种时钟选择，核对重置和完全退出重开后的模式。正式版《钻石／珍珠／白金／心金／魂银》和《黑／白／黑 2／白 2》的日期事件需要用对应卡带备份验收。 [诊断脚本](ds-rtc-behavior.py)

BlocksDS v2.0.2 的公开 `rtc_set_get` 示例使用 `time()` 显示缓存的时间，由 ARM7 软件定时器累加秒数。签名版启用 Mac 同步后运行该示例，屏显在暂停期间保持原值，并在快进时随模拟推进。原创诊断直接读取 DS RTC 寄存器，验证了 Mac 同步。 [BlocksDS ARM7 源码](https://raw.githubusercontent.com/blocksds/sdk/f2d8045fe1ca5ef21d5ccff9c611304a6e9f0203/examples/time/rtc_set_get/arm7/source/main.c) · [BlocksDS ARM9 源码](https://raw.githubusercontent.com/blocksds/sdk/f2d8045fe1ca5ef21d5ccff9c611304a6e9f0203/examples/time/rtc_set_get/arm9/source/main.c)

## 复测应用的输入回放

```sh
HANDHELD_CORES="$PWD/dist/Handheld Studio.app/Contents/Resources/Cores/arm64" \
  swift test --no-parallel --filter dsHostClockTracksLiveTimeAndIsolatesInputReplay
```

此测试读取诊断卡带上屏的时钟字节。它核对即时档恢复、录制期间时钟的推进方式、回放末帧和退出回放后重新同步。 [应用测试](HandheldStudioTests/DSHostClockRuntimeTests.swift)

`Tests/ds-rtc-behavior.py --core software --core opengl --verify-brightness-reset` 用同一张诊断卡带检查两个屏幕的主亮度寄存器。按 A 改变两块屏幕的亮度后，测试验证重置恢复正常亮度，读取即时存档仍能恢复档内设置。 [Nintendo DS 寄存器说明](https://problemkaputt.de/gbatek.htm)
