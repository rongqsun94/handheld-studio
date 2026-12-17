# 虚拟 Poké Ball Plus

右键 Switch 游戏，从「使用 Eden 体感游玩」中选择「虚拟 Poké Ball Plus（电视模式）」。也可在「Eden 启动体感」中为这款游戏保存该模式，以后直接点击游戏卡片启动。工作台用临时设置让 Eden 提供一位 Palma 控制器玩家，原有模拟器配置继续可用。

Eden 游戏窗口内，WASD 控制摇杆，X 对应按下摇杆，Z 对应顶部键。浮动面板用鼠标拖动瞄准，点「向前挥动」模拟挥动，点「回正」恢复中立。任天堂说明摇杆键对应 A，顶部键对应 B，并在《Let’s Go》中打开游戏菜单。 [任天堂操作说明](https://en-americas-support.nintendo.com/app/answers/detail/a_id/42587/~/how-to-use-the-pok%C3%A9-ball-plus-accessory-%28pok%C3%A9mon%3A-let-s-go%2C-eevee%21-/-pok%C3%A9mon%3A)

```sh
swift test --no-parallel --filter 'edenPokeBallPlus|edenMotionModeSurvives|edenSupportPlay'
```

Swift 测试核对单玩家 Palma 设置、按键、摇杆、体感入口，以及重开游戏库后保存的选择。随包 Eden 可读写虚拟配件的 256 字节应用区，最多同时接收四个等待完成的请求。有标题编号的数据保存在当前 NAND 的 `palma` 目录下，并按游戏编号隔离。编号为零的自制程序在本次运行中使用内存。 [原创客体测试](switch-palma.md)

两款《Let’s Go》中的实际移动、菜单和投球仍待用正式游戏备份逐款复测。实体配件的蓝牙、灯光、离线计步及配件礼物仍缺少完整模拟。

签名版从正常卡片启动原创诊断程序，实测四个摇杆方向、X、Z、挥动及回中。 [体感面板](../dist/Verification/Handheld-Poke-Ball-Plus-Panel.png) · [客体画面](../dist/Verification/Handheld-Poke-Ball-Plus-Guest.png) · [签名版记录](../dist/Verification/Handheld-Poke-Ball-Plus.log)
