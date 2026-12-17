# Switch 体感诊断

[原创测试程序](switch-motion-guest.c)通过 libnx 将支持的手柄限制为掌机、左 Joy-Con 和右 Joy-Con，再从 Switch 的 HID 服务读回支持的模式和当前控制器的六轴数据。诊断实时显示加速度、角速度、摇杆和测得的角速度峰值。左 Joy-Con 按 `−` 退出，其余两种模式按 `+`。日志行以 `HHS-MOTION` 开头，传感器读数按 1000 倍记录。

在 Handheld Studio 项目根目录生成测试程序。脚本使用本机的 devkitA64 和 libnx，或项目已有的 Lima 工具链，输出 `.build/switch-motion-fixture/motion.nro`。

```sh
python3 Tests/build-switch-motion-fixture.py
```

以下命令把与应用共用的体感服务和 Eden 配置功能编入验证程序。验证程序用独立配置启动打包的 Eden，向游戏发送左右瞄准、俯仰、复位和挥动，逐段检查模拟的 Switch 内实际收到的数值，并检查摇杆和按键保持中立。三种模式串行验证。运行时请保持模拟器窗口空闲。

```sh
fixture_dir=.build/switch-motion-fixture
motion_modules="$fixture_dir/swift"
mkdir -p "$motion_modules"
swiftc -emit-module -emit-library -module-name ROMCatalog \
  -Xlinker -install_name -Xlinker @rpath/libROMCatalog.dylib \
  -o "$motion_modules/libROMCatalog.dylib" Sources/ROMCatalog/*.swift
swiftc -emit-module -emit-library -enable-testing -module-name ModernPlatforms \
  -I "$motion_modules" -L "$motion_modules" -lROMCatalog \
  -Xlinker -install_name -Xlinker @rpath/libModernPlatforms.dylib \
  -o "$motion_modules/libModernPlatforms.dylib" Sources/ModernPlatforms/*.swift
swiftc -parse-as-library -I "$motion_modules" -L "$motion_modules" -lModernPlatforms -lROMCatalog \
  -Xlinker -rpath -Xlinker @executable_path/swift \
  -o "$fixture_dir/check-switch-motion" Tests/check-switch-motion.swift
"$fixture_dir/check-switch-motion" dist/Engines/eden.app left
"$fixture_dir/check-switch-motion" dist/Engines/eden.app right
"$fixture_dir/check-switch-motion" dist/Engines/eden.app handheld
```

测试自行生成无效的占位密钥以跳过 Eden 首次运行的零售密钥弹窗。原创 NRO 无需密钥或固件。每次运行会打印独立的 Eden 日志路径。

另一个原创样本会从游戏内请求 Switch 的单人控制器选择界面，并核对游戏拿到的手柄编号。以下命令验证右 Joy-Con。把末尾的 `right` 换成 `left` 或 `handheld` 可以验证另外两种模式。

```sh
python3 Tests/build-switch-motion-fixture.py --controller-applet
QT_SCALE_FACTOR=1 HHS_MOTION_EXPECT_APPLET=1 \
  HHS_MOTION_FIXTURE="$PWD/$fixture_dir/motion-applet.nro" \
  "$fixture_dir/check-switch-motion" dist/Engines/eden.app right
```

复测签名版时，从「文件 → 导入测试游戏」添加 `Switch Motion Diagnostic`，也可以直接导入 `motion.nro`。右键卡片从「Eden 启动体感」保存模式，再正常点击卡片。单次启动可从「使用 Eden 体感游玩」选择。将 Eden 保持在前台，从浮动面板拖动瞄准、点「回正」和「向前挥动」。诊断窗口应显示传感器变化。左 Joy-Con 可用方向键检查普通输入，右 Joy-Con 和掌机可用 Eden 的游戏 A 键。退出 Eden 后会清理浮动面板和本次临时配置。 [右 Joy-Con](../dist/Verification/Eden-Motion-JoyCon.png) · [掌机模式](../dist/Verification/Eden-Motion-Handheld.png) · [0.41.0 左 Joy-Con](../dist/Verification/Handheld-Eden-Left-Joy-Con-Guest.png)

桌面自动化在两种模式下都记录到游戏收到 A 键。右 Joy-Con 模式重复测试时，macOS 全局合成按键偶尔漏收，包括点击面板前的基准按键。 [游戏内读数](../dist/Verification/Switch-Motion-HID.log)

## 实测记录

0.41.0 的诊断通过 ARM64 Eden CLI 完成三种手柄的受限 HID 模式、瞄准、俯仰、回正和挥动测试。签名版从右键菜单只给一款游戏保存左 Joy-Con，重开应用后用普通卡片启动。游戏实际读到左侧传感器和方向键，浮动面板在保持游戏窗口键盘焦点的同时传入瞄准和挥动。 [签名版浮动面板](../dist/Verification/Handheld-Eden-Left-Joy-Con-Panel.png) · [运行记录](../dist/Verification/Eden-Input-Studio.log)

官方 Eden 的 Qt 构建在三种模式中均通过了单人控制器选择和随后的六轴读数测试。一次未指定 Qt 缩放的试跑曾在控制器选择完成后遇到 Vulkan 设备丢失，固定测试窗口缩放后重跑成功。 [选择界面实测](../dist/Verification/Switch-Motion-Applet-Qt.log)

Apple Silicon Mac 上，随包的 Eden Vulkan 启动并识别右 Joy-Con。两次横向瞄准在模拟的 Switch 内产生相反方向的陀螺仪 Z 读数，挥动产生加速度和陀螺仪 X 信号，随后回到静止。掌机模式先用同一台 Mac 上的 Eden CLI 验证，读到了独立的掌机传感器。两组测试中通常的摇杆坐标与按钮位均保持中立。 [六轴 HID 日志节选](../dist/Verification/Switch-Motion-HID.log)
