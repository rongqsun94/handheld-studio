# Ryubing 同机无线联机

在 Switch 游戏卡片上选「Ryubing 本地无线联机」，选择玩家 2 后点「启动两个窗口」。两个窗口会自动配置为同一个本机房间。进游戏后分别选择本地通信。两位玩家的系统资料、账号和游戏存档分开保存。首次建立联机资料时，会从对应的单人 Ryubing 环境复制可用的系统密钥和固件。 [Ryubing 游戏内联机操作](https://docs.ryujinx.app/guides/ldn-guide/)

对有可识别本体的 XCI 或 NSP，可勾选「沿用 Ryubing 的更新和 DLC」。本房间从各游戏的单人 Ryubing 资料读取该 Title ID 的更新与 DLC 选择，房间面板会显示沿用的内容。两个游戏窗口都退出后，工作台恢复玩家目录原有的更新和 DLC 配置。取消勾选会直接使用联机玩家自己的设置。异常退出后，同一对游戏下次开房时会先恢复之前的选择。 [Ryubing 更新和 DLC 配置](https://docs.ryujinx.app/guides/setup-guide/)

「关闭房间」会结束联机。两位玩家可继续在各自的窗口里保存，正常退出后该组资料可用于下次联机。每次运行的诊断信息记录在两个玩家目录各自的 `Studio-session.log`。

随包的本机房间组件基于 Ryubing 的 MIT 协议中继。它只在 `127.0.0.1:30456` 监听，游戏库会为每次会话生成私有口令。官方 Ryubing 1.3.3 的客户端从配置接受主机地址，使用固定的 TCP 端口。打包版使用支持 LDN 的图形前端。 [中继源码](https://github.com/Ryubing/LdnServer/tree/ba32bcf0878184b3f30b3db4e2d3888a08aa17dc) · [构建脚本](../Scripts/build-ryubing-ldn.sh)

## 复测方法

在项目根目录构建房间组件并检查监听及退出行为。构建目标为 Apple 芯片的 macOS 14.0，运行复测使用本机 M2 Max 和 macOS 27.2.1。

```sh
Scripts/build-ryubing-ldn.sh
python3 Tests/ryubing-ldn-helper.py
python3 Tests/check-ryubing-ldn.py --build-only
```

游戏端测试使用两份原创 NRO。主机创建房间，加入端扫描、连接，两个程序再通过在模拟 Switch 内打开的 UDP 套接字互发数据。收到的字节和来源会与预期值对比。测试使用原创版本识别用的系统资料和合成密钥。 [独立复测步骤](ryubing-ldn-guest.md) · [两端运行日志](../dist/Verification/Ryubing-LDN-Loopback.log)

Ryubing 1.3.3 的网络初始化要求 macOS 存在活动的网络接口。工作台在 Mac 本机承载房间和两位玩家的数据交换。

签名版 0.43.0 从游戏库启动两个原生 Ryubing 1.3.3 窗口。加入端扫描出一个房间并成功加入，两个客体分别读到了对方的数据。关闭工作台房间后，监听端口释放，两个游戏窗口仍在。 [房间画面](../dist/Verification/Handheld-Ryubing-Local-Room.png) · [主机收包](../dist/Verification/Handheld-Ryubing-Local-Player-1.png) · [加入端收包](../dist/Verification/Handheld-Ryubing-Local-Player-2.png) · [签名版运行记录](../dist/Verification/Ryubing-LDN-Studio.log)

## 更新与 DLC 双窗复测

沿用同一份原创 Switch 无线卡带。诊断的本体版本是 1.0.0，更新后的程序是 1.0.1。`Handheld Orchard DLC.nsp` 含诊断要读取的 RomFS 文件。用 `python3 Tests/switch-ldn-content-probe.py` 生成卡带与附加内容，用 `python3 Tests/check-ryubing-romfs.py --build-only --gui-profile` 生成测试系统资料。隔离的 Ryubing 资料使用样本目录中的 `fixture.keys`，并从测试系统资料取版本记录。 [样本源码、文件与 SHA-256](switch-ldn-content-guest.md) · [测试系统资料](ryubing-ldn-guest.md#复现)

从游戏库导入诊断 XCI，在 Ryubing 单人资料启用 1.0.1 更新与 Orchard。在联机面板勾选「沿用 Ryubing 的更新和 DLC」，再打开两个窗口。在主端按 Switch A，在加入端按 Switch B。默认的测试键位为 Z 和 X。两个游戏分别显示自己的程序版本、DLC 读取结果和收到的回执。配对的两个玩家目录分别记录版本和回执。 [原创客体源码](switch-ldn-content-guest.c)

签名版 0.54.0 的两个窗口均执行了 1.0.1、读取了 Orchard，并互相核对了对端的 UDP 数据。第二组关闭沿用后，两端都运行原配对的 1.0.0 并报告 Orchard 关闭。第三组将单人配置切回本体并关闭已登记的 Orchard，重新沿用时两个客体也报告 1.0.0 和 Orchard 关闭。每组都核对了单人配置和两份原有联机配置的文件摘要。 [签名版实测](../dist/Verification/Ryubing-Wireless-Content-Studio.log) · [房间内容选择](../dist/Verification/Handheld-Ryubing-Content-Room.png) · [主机收包](../dist/Verification/Handheld-Ryubing-Content-Player-1.png) · [加入端收包](../dist/Verification/Handheld-Ryubing-Content-Player-2.png)

退出测试先关闭房间并观察两位玩家仍在运行，再结束测试实例。测试中的 Ryubing 1.3.3 图形前端没有响应退出操作，测试脚本终止了隔离的实例。只结束一端时，另一端继续使用临时选择。两端结束后，原来的配置逐字节恢复，三份独立存档目录里的测试标记均保留。 [退出记录](../dist/Verification/Ryubing-Wireless-Content-Studio.log)
