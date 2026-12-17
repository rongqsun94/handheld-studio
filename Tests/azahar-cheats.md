# 3DS Gateway 作弊码复测

原创 3DS 卡带在上屏显示 Reward、Badge 和 Scene。下屏三块颜色分别编码这三个值，由测试程序直接读取底层帧。Reward 和 Badge 对应测试程序的两个内存地址，按 B 可以让客体把它们恢复到 20 和 36。Scene 由 X 在 52 与 222 间切换，可独立验证读档。每次构建从 devkitPro 生成的 ELF 符号表取得代码地址。 [原创客体源码](azahar-cheats-guest.c) · [诊断卡带与 Azahar 文本](../dist/Verification/3DS-Gateway-Demo.zip)

## 在游戏库里试用

1. 解压测试包，将 `diagnostic.cxi` 导入游戏库并启动。打开「更多 → 作弊码」，选择「导入 Azahar 文本」，打开包内的 `000400000F57C101.txt`。
2. 启用 `Reward Cyan`，保存后确认 Reward 从 20 变为 184。停用它，再启用 `Reward Amber` 和多行的 `Badge when reward is Amber`，确认 Reward 为 240、Badge 为 200。
3. 停用条目会停止后续写入。按游戏里的 B，让诊断客体恢复初始 Reward 与 Badge。退出再打开可检查游戏库是否记住了条目及开关。

签名版 0.38.0 用系统文件选择器导入带启用标记的文本后，Reward 仍为 20。手动启用后，软件与 Vulkan 3× 的 Reward 都变为 184，退出再启动后依然生效。停用并按 B 清除客体数值后，Reward 稳定恢复到 20。 [签名应用实测](../dist/Verification/3DS-Gateway-App.log) · [导入界面](../dist/Verification/Handheld-3DS-Cheat-Editor.png) · [Vulkan 中的游戏内效果](../dist/Verification/Handheld-3DS-Cheat-Vulkan.png)

## 桥接复测

以下命令需在 Apple 芯片 Mac 的项目根目录运行。脚本使用项目中锁定的 devkitPro 工具链和 3dstools，经 Lima 生成 CC0 诊断卡带和对应代码。Azahar 定期执行启用的 Gateway 代码。 [Azahar 作弊码引擎](https://github.com/azahar-emu/azahar/blob/2127.1.1/src/core/cheats/cheats.cpp) · [Gateway 指令实现](https://github.com/azahar-emu/azahar/blob/2127.1.1/src/core/cheats/gateway_cheat.cpp)

```sh
Tests/build-azahar-cheats-fixture.sh
work="$PWD/.build/azahar-cheats-qa"
app="$PWD/dist/Handheld Studio.app/Contents"
cores="$app/Resources/Cores/arm64"
molten="$app/Frameworks/libMoltenVK.dylib"
profile="$(mktemp -d "$work/replay.XXXXXX")"
mkdir -p "$profile/software/system" "$profile/software/saves" \
         "$profile/vulkan/system" "$profile/vulkan/saves"
xcrun clang -O2 -std=c11 -Wall -Wextra -Werror \
  -DHANDHELD_NATIVE_OPENGL -DHANDHELD_NATIVE_VULKAN -I Sources/RetroBridge/include \
  Sources/RetroBridge/RetroBridge.c Sources/RetroBridge/RetroGL.c \
  Sources/RetroBridge/RetroVK.c Tests/azahar-cheats-behavior.c -framework OpenGL -o "$work/check"
"$work/check" "$cores/azahar_states_libretro.dylib" "$work/diagnostic.cxi" \
  "$profile/software/system" "$profile/software/saves" "$work/diagnostic.addresses" 1 "$molten" cheats
"$work/check" "$cores/azahar_vulkan_libretro.dylib" "$work/diagnostic.cxi" \
  "$profile/vulkan/system" "$profile/vulkan/saves" "$work/diagnostic.addresses" 3 "$molten" cheats
```

给 `cheats` 模式追加对应的 0.37.0 已签名内核路径，可进一步验证旧内核和新内核双向读取对方的即时存档。用 `baseline` 模式和旧内核可复测原始画面与控制输入。

软件输出 400×480，Vulkan 3× 输出 1200×1440。两路都验证了单行写入、多行条件、更新同一条目、单独停用及全部清除。完整 E 类代码实际写入了随行数据，截断数据通过引擎验证被拒绝。加载快照时使用当前启用列表，快照也能恢复客体当时的内存值。重置后已启用条目继续工作，冷启动新核心会话时保持初始状态。与 0.37.0 的同渲染器内核双向恢复了各自保存的客体 Scene。 [桥接实测日志](../dist/Verification/3DS-Gateway-Bridge.log) · [桥接测试源码](azahar-cheats-behavior.c)
