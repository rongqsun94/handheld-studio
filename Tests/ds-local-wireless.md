# Nintendo DS 同机联机测试

测试使用官方 melonDS 1.1 和 BlocksDS DSWiFi 作者提供的 CC0 测试程序。脚本校验两个下载及提取的 ROM，并为测试创建独立的便携式配置。 [melonDS 1.1](https://github.com/melonDS-emu/melonDS/releases/tag/1.1) · [测试程序与源码](https://github.com/melonDS-emu/melonDS/issues/2282)

```sh
Scripts/check-ds-local-wireless.sh --launch
```

1. 在第一窗口按 `X`，等待屏幕显示 `Host ready!`。
2. 选 **System → Multiplayer → Launch new instance**。在第二窗口选择 **File → Open recent** 中的 `mptest.nds`。
3. 在第二窗口按 `Y` 扫描。选中 `NintendoDS` 后按 `A`，等待 `Connected to host!`。
4. 在第二窗口按 `X`。第一窗口应显示 `Client 1 (17): This is a message`。
5. 切回第一窗口分别按向下键、向上键。第二窗口应显示 `Host (12): Host message` 和 `Host (20): Another host message`。

Apple Silicon Mac 上已验证两个实例分配独立 MAC 地址并完成上述双向数据交换。测试覆盖样本的常规 DS 无线数据帧，商业游戏中的交换、对战与兼容性仍待逐款验证。脚本输出的 `melonDS.log` 记录两个客体的初始化与连接信息，收到的文字在各客体屏幕上显示。

使用 `--prepare` 可校验并准备样本，供无桌面环境先完成下载验证。

## Handheld Studio 双进程回归

卡带红外双窗使用统一的 melonDS DS 内核，在两个进程的独立通道上同时提供 DS 本地无线。测试使用同一份 CC0 样本验证两窗能互相收发消息，并让主机先退出，确认客机继续推进帧且两个通信端点均被清理。测试识别两个客体的画面文字，无需打开桌面窗口。

melonDS 的 libretro 入口共享核心状态，两位玩家各用一个进程隔离核心与存档。原生启动回归会在会话运行时拒绝同一进程中的第二次启动，检查第一局仍能出帧，再关闭第一局并验证可以重新启动。

```sh
Scripts/build-melonds.sh --unified
Scripts/check-ds-local-wireless.sh --prepare
python3 Tests/ds-wifi-bridge-behavior.py .build/ds-local-check.XXXXXX/mptest.nds
```

将 `XXXXXX` 换成准备脚本输出的目录后缀。也可将已打包的内核路径作为测试脚本第二个参数。

在 Apple 芯片 Mac 的签名应用包里，使用同一份样本验证了扫描、关联、双方各自收到消息，以及关闭主应用后两个玩家窗口一起退出。 [打包版主机画面](../dist/Verification/Handheld-DS-Infrared-WiFi-Host.png) · [打包版客机画面](../dist/Verification/Handheld-DS-Infrared-WiFi-Client.png)

在登录了 macOS 桌面的环境运行 `python3 Tests/ds-link-shutdown-behavior.py`，可用签名 App 和原创红外卡带检查两个玩家各自写入存档，并在房间结束后退出进程。命令接受另一个已解包的签名 App 路径。

## 联机进度与单人存档

右键 DS 游戏打开「DS 卡带红外联机」，按原顺序选玩家 2。默认继续这组游戏的当前联机进度。要带入更新的单人进度，在「联机进度」中选「从当前单人进度新建」。两扇窗口都启动成功后才切换到新联机进度。重新打开面板可以选择恢复之前的联机进度，恢复时会从旧档生成一份工作副本。

在游戏内保存并退出两个联机窗口后，重新打开同一配对的面板，选择要采用的玩家。不同游戏可一次采用两位玩家。同一游戏双开时，明确选择其中一位。采用记录可以恢复原来的单人档位，也能切回采用后的档位。旧版联机档首次采用前，先继续该房间并退出一次，让应用确认卡带和存档大小。已连接 GBA 双卡迁移的游戏，可先处理双卡进度，再切换单人档位。

```sh
swift test --no-parallel --filter 'dsLink'
```

测试覆盖旧联机房间的继续、新房间双玩家启动前的回滚、历史进度恢复、不足或冲突的存档、同一游戏双开，以及将两份联机进度原子地采用到单人档位。 [联机存档界面](../dist/Verification/Handheld-DS-Link-Save-Options.png) · [实测报告](../dist/Verification/DS-Link-Save-Rounds.log)
