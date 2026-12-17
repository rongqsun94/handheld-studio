# Eden 退出复测

旧版 Eden v0.2.1 关闭窗口后可能留在后台。一次原生采样显示，进程已经离开 Qt 事件循环，主线程正在等待 `OutputDebugString` 的日志线程退出，日志线程仍在等待条件变量。普通输入和双 Joy-Con 都能触发这条退出路径。新版回移 Eden 已合并的 #4291，直接交付客体调试日志。 [Eden 上游修复](https://git.eden-emu.dev/eden-emu/eden/pulls/4291) · [固定版本补丁](../Scripts/patches/eden-debug-output-exit-v0.2.1.patch)

另一次采样显示，关闭全部窗口后进程仍在运行 Qt 事件循环。新版在正常关闭流程完成后核对 Qt 的退出设置和剩余可见窗口，再结束已经失去最后一个窗口的事件循环。退出确认仍可取消。

Apple 芯片 Mac 上，支持修复版的系统从 Eden 的默认启动入口使用随附的修复版。随附的标准修复版最低为 macOS 27.2。自选应用继续以用户配置为准。 [引擎源码与构建说明](eden-native-build.md)

## 游戏库测试

1. 从「文件 → 导入测试游戏」导入 `Switch Dual Joy-Con Diagnostic`，用「双 Joy-Con（同屏双人）」启动。从浮动面板操作两只手柄，确认客体仍在输出两路读数。
2. 在 Eden 使用正常退出命令，核对窗口、Eden 子进程、浮动面板和本次隔离的配置目录依次结束。使用原来的游戏卡片重新启动，再核对两只手柄有数据。
3. 用「沿用模拟器」启动相同样本，核对普通启动也能退出。可另外运行带控制器选择界面的同一源码版本，核对确认两位玩家后正常退出。

```sh
python3 Tests/build-switch-dual-joy-con-fixture.py
python3 Tests/build-switch-dual-joy-con-fixture.py --controller-applet
```

卡带输出位于 `.build/switch-dual-joy-con-fixture`。两份诊断分别验证日常启动和控制器选择界面。 [双手柄测试源码](switch-dual-joy-con-guest.c)

## 签名包结果

在 Apple M2 Max 和 macOS 27.2.1 上，0.61.0 连续两次从同一张游戏卡片和同一组设置启动默认 Eden，客体均读取到两只 Joy-Con。第一次取消退出后，客体继续运行。随后两次确认退出均正常结束进程，收起浮动面板并清理各自的临时配置。原配置和游戏卡片保存的体感模式一致。 [原生操作记录](../dist/Verification/Eden-Exit-Studio.log)
