# Switch 虚拟 Poké Ball Plus 诊断

原创客体通过 libnx 调用 Switch 的 HID 接口。测试数据由程序生成，共 256 字节。`Tests/check-switch-palma.py` 可在已配置的 Lima SDK 中用锁定版本的 devkitA64 构建 NRO 和两份 ExeFS NSP，并通过无图形界面的 Eden 执行测试。测试使用独立的临时用户目录、Switch SD 目录和 NAND。 [客体源码](switch-palma-guest.c) · [测试脚本](check-switch-palma.py) · [libnx 接口实现](https://github.com/switchbrew/libnx/blob/master/nx/source/services/hid.c) · [HID 接口与结果队列](https://switchbrew.org/wiki/HID_services#GetPalmaOperationInfo)

```sh
python3 Tests/check-switch-palma.py --build-only
python3 Tests/check-switch-palma.py --reuse-fixtures --eden-cli /path/to/eden-cli
```

| 阶段 | 样本 | 检查内容 |
|---|---|---|
| `roundtrip` | ExeFS NSP `0100000012ABA000` | 写入、读回，同步提交和异步结果均成功，逐字节核对 256 字节。 |
| `cold` | 同一个 ExeFS NSP | 重启 Eden 后直接读取，结果与原数据一致。 |
| `empty` | ExeFS NSP `0100000012ABC000` | 继续使用同一份 NAND。另一标题的 256 字节为全零。 |
| `queue` | NRO `0000000000000000` | 检查四项排队结果按提交顺序完成、两份读取快照保留各自内容、第五项和非法请求返回错误而且没有额外事件，以及局部读写与填零。 |

宿主还会逐字节比较 `nand/palma/0100000012aba000.bin`，并核对持久文件数量。旧内核对照通过 `--baseline nsp --eden-cli /path/to/older/eden-cli` 运行，写入和读取各自返回提交成功，随后两次等待异步事件均超时。 [旧版与新版实测日志](../dist/Verification/Eden-Palma-Guest.log)

以上运行结果来自 Eden。在项目锁定的 Ryubing 1.3.3 源码中，读取指令 `509` 只返回提交成功，写入指令 `510` 只触发完成事件。 [Ryubing 1.3.3 HID 源码](https://github.com/Leuconoe/Ryubing/blob/e2143d43bcb6762340d8a01f20e7b5fdf104f02f/src/Ryujinx.HLE/HOS/Services/Hid/IHidServer.cs#L1759-L1787)

图形界面复测使用输出的 NRO。在隔离配置的 Eden `sdmc` 目录放置 `hhs-palma-phase.txt`，内容是一行 `control`。为该样本启用「虚拟 Poké Ball Plus（电视模式）」并启动。诊断读取 Palma 控制器类型 `0x40`、摇杆轴、按键和六轴数据。Studio 的 W／A／S／D 控制摇杆，X 发送 A，Z 发送顶部按键。用 Switch 体感面板操作 DSU 时可以观察加速度和角速度变化。 [任天堂的配件操作说明](https://en-americas-support.nintendo.com/app/answers/detail/a_id/42587/~/how-to-use-the-pok%C3%A9-ball-plus-accessory-%28pok%C3%A9mon%3A-let%E2%80%99s-go%2C-eevee%21-/-pok%C3%A9mon%3A)
