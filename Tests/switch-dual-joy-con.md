# Switch 同屏双 Joy-Con

在游戏库右键 Switch 游戏，选择「使用 Eden 体感游玩」中的「双 Joy-Con（同屏双人）」。也可在「Eden 启动体感」记住这项选择，以后从卡片正常启动。Eden 在电视模式下识别两只独立 Joy-Con，浮动面板分别控制瞄准、挥动和回正。「一起挥动」为两只 Joy-Con 同时启动一次挥动。 [Eden 发行版](https://git.eden-emu.dev/eden-emu/eden/releases) · [本机体感协议](https://v1993.github.io/cemuhook-protocol/)

键盘输入由 Eden 窗口接收。表中按键是虚拟 Joy-Con 的原始按键名称。

| 操作 | 玩家 1 · 左 Joy-Con | 玩家 2 · 右 Joy-Con |
| --- | --- | --- |
| 摇杆 | W / A / S / D | 方向键 |
| 左／上／右／下 或 A／B／X／Y | C / F / B / V | L / K / I / J |
| L／ZL 或 R／ZR | Q / E | O / P |
| SL／SR | 1 / 2 | 9 / 0 |
| − 或 ＋ | R | U |
| 按下摇杆 | G | H |

《Let’s Go》两版的同屏协作使用同一份游戏进度。采用 Joy-Con 时，第二位玩家挥动右 Joy-Con 加入或退出。游戏还允许在控制器设置里选择左右侧，并接受两位玩家配合投球。正式版的入队与投球仍待对应游戏备份验收。 [任天堂操作说明](https://en-americas-support.nintendo.com/app/answers/detail/a_id/42579/p/989/c/950) · [宝可梦官方玩法说明](https://pokemonletsgo.pokemon.com/en-us/how-to-play/)

## 复测

```sh
python3 Tests/build-switch-dual-joy-con-fixture.py
python3 Tests/build-switch-dual-joy-con-fixture.py --controller-applet
```

测试卡带分别在 `.build/switch-dual-joy-con-fixture` 中生成 `dual-joy-con.nro` 和 `dual-joy-con-applet.nro`。也可以从「导入测试游戏」添加随包的 `Switch Dual Joy-Con Diagnostic`。诊断在同一客体运行中读取两位玩家的类型、按键、摇杆、加速度和角速度。可让两边朝相反方向瞄准，只将其中一只回正，再一起挥动，核对两栏的活动状态。 [诊断源码](switch-dual-joy-con-guest.c) · [构建脚本](build-switch-dual-joy-con-fixture.py)

签名版从游戏库验证了记住模式和单次启动。选手柄界面返回两位玩家时，客体在同一帧收到分属两只 Joy-Con 的按键和反向倾斜。「一起挥动」的两个角速度峰值也出现在同一帧。退出测试中 Eden 关窗后未及时结束，测试进程退出后，签名版清理了面板及本次临时配置。 [签名版验证](../dist/Verification/Switch-Dual-Joy-Con-Studio.log) · [双人面板](../dist/Verification/Handheld-Switch-Dual-Joy-Con-Panel.png)

还从原作者发行页下载了开源游戏 Jump’n’Bump Switch 1.02，启动随附 Eden，在隔离配置中为两只 Joy-Con 分配测试按键。第一只控制粉色兔子横向移动，第二只控制灰色兔子起跳。两次动作均以画面的像素变化独立核对。 [作者发行版](https://github.com/rsn8887/jumpnbump/releases/tag/1.02) · [测试日志](../dist/Verification/Eden-Switch-Coop-Public.log)
