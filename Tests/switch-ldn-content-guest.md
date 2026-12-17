# Switch 联机更新与 DLC 样本

同一份原创卡带的本体是 1.0.0，更新后的程序是 1.0.1。两个版本都会读取 Orchard DLC 中的试验文件，并通过 LDN 互发角色、实际运行版本及 DLC 读取结果。程序需要核对对端发来的完整 UDP 数据。 [原创客体源码](switch-ldn-content-guest.c) · [Switch 本地无线基础测试](new-switch-homebrew.md)

```sh
python3 Tests/switch-ldn-content-probe.py
python3 Tests/check-switch-ldn-content.py .build/switch-local-sdk/switch-ldn-content.b1e1v993
```

首次复现时，将第二条命令的路径换成第一条命令输出的 `Fixture directory`。打包工具沿用已有的 Lima、固定版本 devkitPro 和 hacPack。构建生成本样本专用的 `fixture.keys`。终端测试使用带 macOS 网络修复的 Eden CLI 和随应用的 Eden Local，在临时 NAND 中安装更新及 DLC，并创建只监听 127.0.0.1 的私有房间。可加 `--case base`、`--case updated` 或 `--case dlc-disabled` 单独复测。 [构建脚本](switch-ldn-content-probe.py) · [双机验证脚本](check-switch-ldn-content.py) · [Eden 构建说明](eden-native-build.md)

| 文件 | SHA-256 |
|---|---|
| `Handheld Switch Wireless Content Probe.xci` | `e84c1016b32b907874cd049c1b16bf3b4b443448900f13e299742b67e0caba31` |
| `Handheld Switch Wireless Content Probe Update 1.0.1.nsp` | `d7aad192e8797f412e27bcb1e9813ed4a76ee5e0b3751e0ea26beb7bcca8fda3` |
| `Handheld Orchard DLC.nsp` | `d2d131df6a671bdd851b290b909cc912974f39b3e17d9ed6aaf8324a47f3c749` |

工作台里的本体 Title ID 为 `0100000012AB8000`。在隔离测试资料中登记更新包和 Orchard DLC，并将 `fixture.keys` 作为两位玩家各自的 `keys/prod.keys`。先把两个 Eden 窗口加入同一私有房间，再在主机按 Switch A，在客机按 Switch B。当前 Eden Local 默认键盘按键对应 C 和 X。两端会持续发送数据，收到相符的数据后会显示 `Wireless content PASS`。 [Eden 房间操作](new-switch-homebrew.md#打包版的图形与本地无线实测)

| 窗口 | 1.0.1 与 Orchard DLC 启用时的接收回执 |
|---|---|
| 主机 | `Host verified client 1.0.1 Orchard read` |
| 客机 | `Client verified host 1.0.1 Orchard read` |

打包版 Handheld Studio 0.20.0 从同一张游戏卡片启动了两个 Eden Local 窗口。两个窗口执行了 1.0.1，实际读取了 Orchard 的 RomFS 数据，再通过工作台启动的私有房间双向核对程序版本和 DLC 结果。退出窗口后，两个玩家的房间昵称保留在各自的联机配置中。 [启动界面](../dist/Verification/Handheld-Switch-Link-Content-Setup.png) · [主机回执](../dist/Verification/Switch-Link-Content-Host.png) · [客机回执](../dist/Verification/Switch-Link-Content-Guest.png) · [打包版运行日志摘录](../dist/Verification/Switch-Link-Content.log)

在游戏库切回本体并关闭 DLC 后，使用原来的联机目录重开。两个窗口都实际执行了 1.0.0，程序报告 DLC 已关闭。两位玩家的普通存档测试文件通过逐字节核对。命令行双机测试另外验证了本体、1.0.1 加 DLC，以及 1.0.1 关闭 DLC 三种状态的双向收发。 [打包版回退日志](../dist/Verification/Switch-Link-Content.log)

本机用 Eden CLI 在三种状态下验证了双向收发。两端分别运行 1.0.0 并报告 Orchard 关闭，运行 1.0.1 并读取 Orchard 文件，以及保留已安装的 DLC 并关闭其启用状态。最后一组的两端仍运行 1.0.1，收发数据均报告 Orchard 关闭。
