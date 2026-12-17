# 3DS 联机更新样本

样本是原创的 3DS 无线测试程序。本体的 Title ID 为 `000400000F57A300`，更新 CIA 的 Title ID 为 `0004000E0F57A300`。上屏显示实际运行程序的版本，下屏对应三个独立的颜色值。1.0.2 更新的第 0 项是 1.0.2 程序，第 1 项是 1.0.1 程序。 [样本源码](azahar-link-update-guest.c)

```sh
python3 Tests/build-azahar-link-update-fixture.py --verify-versions
```

样本输出到 `.build/azahar-link-update-fixture`。内置 Azahar 实际运行了本体、1.0.1、1.0.2、本体，并用每次启动的下屏像素核对版本。 [构建脚本](build-azahar-link-update-fixture.py) · [工具链与 CIA 构建说明](azahar-update-guest.md)

| 文件 | SHA-256 |
|---|---|
| `Handheld 3DS Wireless Update Probe.cci` | `6cc279818f770ecc8632fcf51cd8271d456fe15256370ba43f2f890b8815c600` |
| `Handheld 3DS Wireless Update Probe 1.0.1.cia` | `31acec720d50014d745db64cf080d1d411be1db9e7d80057325e7e53019a6855` |
| `Handheld 3DS Wireless Update Probe 1.0.2.cia` | `2c649648ce5ae4b9999923f9215ebe1397571105c89118c626ea0eea48811a6d` |

导入 CCI 后，可在游戏卡片的更新管理中安装任一 CIA，再从同一张卡片开 3DS 本地无线联机会话。两个 Azahar 窗口进入同一间私有房间后，在一个窗口按客体 A 创建网络，在另一个窗口按客体 B 扫描和加入。Azahar 的默认键盘映射分别是 A 和 S。两个程序会自动收发，每项消息核对 16 字节的版本与角色数据。以下是 1.0.2 的预期接收记录。 [私有房间连接方法](azahar-local-wireless.md)

| 窗口 | 屏幕上的接收记录 | 数据值 |
|---|---|---|
| 主机 | `Host received 1.0.2 from client` | `2002` |
| 客机 | `Client received 1.0.2 from host` | `1002` |

客机还会核对主机 beacon 中的程序版本，遇到另一版本会在屏幕显示版本差异。

Handheld Studio 0.19.0 从同一张游戏卡片打开两个 Azahar 窗口，默认勾选「沿用单人游戏的更新」。两个窗口实际运行了 1.0.2，主机核对来自节点 2 的 16 字节数据，客机核对来自节点 1 的 16 字节数据。三处更新目录中的文件哈希一致。 [启动设置](../dist/Verification/Handheld-3DS-Link-Update-Setup.png) · [主机接收](../dist/Verification/3DS-Wireless-Update-Host.png) · [客机接收](../dist/Verification/3DS-Wireless-Update-Guest.png)

在单人记录中切回本体后，复用了同一对联机目录。两个窗口均执行了 1.0.0，原有三份更新仍可从备份重新启用。单人目录和两位玩家目录里的普通存档测试文件通过了逐字节核对。 [玩家 1 回到本体](../dist/Verification/3DS-Wireless-Base-Player1.png) · [玩家 2 回到本体](../dist/Verification/3DS-Wireless-Base-Player2.png)

### CIA 和 ZCIA 本体

样本脚本也会用同一份原创 `0.cxi` 生成 `Handheld 3DS Wireless Update Probe Base.cia`。用 Azahar 将它压缩为 ZCIA，再将两种文件分别导入 Handheld Studio。在两个条目的「管理 3DS 游戏更新」中选同一份 1.0.2 更新。右键 CIA 条目打开「3DS 本地无线联机」，选 ZCIA 条目作为第二位玩家。首次启动会安装两份本体。两扇 Azahar 窗口从对应本体读取程序，各自的 SD 卡保存更新和游戏进度。

关闭双窗后移走源软件包并重开 Handheld Studio。两张游戏卡片可继续使用已经验证的本体程序。如果已安装程序的校验不通过，启动会停止，原有进度可以继续保留。

## 无窗口复测

把 [Azahar 测试入口](azahar-link-update-runner.cpp) 加到用于 [UDS 长度回归](azahar-uds-fix.md) 的修补版 Azahar 构建中。测试只需软件渲染和本地房间功能。以下是测试入口的 CMake 目标。

```cmake
add_executable(azahar_link_update_runner EXCLUDE_FROM_ALL azahar_link_update_runner.cpp)
target_include_directories(azahar_link_update_runner PRIVATE .)
target_link_libraries(azahar_link_update_runner PRIVATE citra_common citra_core video_core audio_core)
```

将 `azahar-link-update-runner.cpp` 复制到 Azahar 的 `src` 目录并把目标加到同目录的 `CMakeLists.txt`。编译目标后运行下方检查脚本。

```sh
python3 Tests/check-azahar-link-update-room.py \
  --runner /path/to/azahar_link_update_runner --revision 2
```

检查脚本建立隔离本地房间和两份临时系统资料，独立安装指定更新，再从相同 CCI 启动两台客体。客体自动选定网络角色，在收到包后将程序版本、数据值和发送节点写入调试日志。实际运行的 1.0.0、1.0.1 和 1.0.2 均完成双向接收，每个方向都核对了 16 字节。用 `--revision 0` 或 `--revision 1` 可复验本体和第一份更新。 [原生双机检查脚本](check-azahar-link-update-room.py)

## 联机存档迁移复测

用 `Tests/build-azahar-save-fixture.sh` 构建原创 `counter.cci`。将它复制为两个不同的文件名并导入游戏库。分别单人打开两个条目，按客体 A（工作台默认为 X）写入不同的计数。游戏内容和 Title ID 相同，工作台的两个条目各有自己的存档。 [计数样本源码](azahar-save-guest.c)

从第一个条目开 3DS 本地无线，选择第二个作为玩家 2。关掉两扇窗口，在第一个条目的「迁移 3DS 游戏内存档」里把「内置 Azahar」复制到玩家 1。第二个条目同样可将它自己的内置进度复制到玩家 2。重新启动同一组合，核对两位玩家各自加载的计数。

在其中一位玩家的窗口按客体 A，再退出双窗并将该玩家的进度复制回单人。重新打开对应游戏读回新计数，随后选择迁移窗口里的备份并恢复到单人档位，确认原来的计数也能读取。另一个玩家的存档可用 SHA-256 核对。 [迁移验证记录](../dist/Verification/3DS-Wireless-Save-Transfer.log)

从桌面目录启动工作台时，随包的 Azahar 也使用单人模式已有的 macOS 缓存启动路径。两个进程仍各用该联机组合下自己的 XDG 配置、游戏存档和缓存目录。
