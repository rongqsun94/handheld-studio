# Ryubing 同机本地无线实测

官方 Ryubing 1.3.3 的两个独立实例通过同一台 Mac 的 `127.0.0.1:30456` 中继联机。原创 Switch 诊断的主机建立网络，客机扫描到一个网络并成功接入。两端通过模拟的 Switch 套接字读取并校验了对方发来的完整 UDP 数据。关闭两端后，中继退出，并能立即在同一端口重新启动。 [原生运行记录](../dist/Verification/Ryubing-LDN-Loopback.log) · [Ryubing LDN 指南](https://docs.ryujinx.app/guides/ldn-guide/) · [上游中继](https://github.com/Ryubing/LdnServer)

## 复现

在项目目录构建原创程序和最小系统版本记录。容器工具链会沿用项目的 Lima 实例。第二条命令输出原创 `profile-gui` 的路径，它包含本次测试生成的版本记录和测试专用的密钥。 [客体源码](switch-ldn-guest.c) · [版本记录构建](check-ryubing-romfs.py)

```sh
python3 Tests/check-ryubing-ldn.py --build-only
python3 Tests/check-ryubing-romfs.py --build-only --gui-profile
```

将命令中的测试目录替换为上面的 `profile-gui`。验证脚本会启动本地构建的中继，以及两个使用独立临时配置的 Ryubing 窗口。窗口内显示各自角色和收到的数据。两端出现 `PASS` 后脚本会关闭它们。 [运行脚本](check-ryubing-ldn.py)

```sh
python3 Tests/check-ryubing-ldn.py \
  --fixtures .build/ryubing-ldn-guest/console-fixtures \
  --system-profile .build/switch-local-sdk/ryubing-romfs.XXXXXX/profile-gui
```

`--relay` 可指定单独构建的中继程序。桌面构建向中继发送 LDN 流量。官方 1.3.3 的 `--no-gui` 会将无线模式设为 Disabled，复测使用桌面入口。零售游戏内的交换、对战和更新版本的组合仍待对应备份实测。 [固定版本的启动代码](https://git.ryujinx.app/projects/Ryubing/src/tag/1.3.3/src/Ryujinx/Headless/HeadlessRyujinx.Init.cs)
