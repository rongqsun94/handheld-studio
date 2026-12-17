# 3DS 体感输入

在内置 Azahar 播放器点「3DS 体感」。向左、右、上或下拖动瞄准区，松开即停止转动。「倒置主机」是可保持的姿态，在关掉面板后仍可用按键继续游玩。「回正」恢复正常持机方向。软件与 Vulkan 内置模式使用相同的控制。

《宝可梦 太阳／月亮》的 Poké Finder 可以通过移动主机瞄准，《究极之日／究极之月》也保留了该功能。《X／Y》中的好啦鱿进化需要在符合条件时保持主机倒置。 [《太阳》官方手册](https://csassets.nintendo.com/noaext/image/private/t_KA_PDF/manual-3DS-pokemon-sun-en?_a=DATAg1AAZAA0#page=13) · [《究极之日》官方手册](https://www.nintendo.co.jp/data/software/manual/295826.pdf#page=14) · [《X／Y》官方问答](https://www.pokemon.com/it/approfondimenti/un-malamar-aviglioso-quiz-su-malamar)

## 复测

```sh
./Tests/build-azahar-motion-fixture.sh
./Scripts/build-app.sh
```

在「文件 → 导入测试游戏」打开 `3DS Motion Diagnostic`。上屏显示 HID 六轴读数，下屏指示点随倾斜移动。客体把读数变化写入其 `Azahar/sdmc/handheld-3ds-motion.csv`。居中时加速度 Z 为约 −512、陀螺仪静止。保持倒置后 Z 为约 +512，关闭面板后仍维持该姿态，并能继续接收普通按键。右拖、左拖、上拖分别检查方向与角速度，松开后检查复位。 [原创客体](azahar-motion-guest.c) · [Azahar 核心源码补丁](../Scripts/patches/azahar-libretro-motion.patch)

独立样本从 Swiftloke 的 ROB 1.0 发行页下载。该 `.3dsx` 的 SHA-256 为 `3f4f215368331c4e83a0b55ed859accf7bff7bef678de454bfbbd98ca351b48b`。ROB 将变化写入自己的 SD 卡 CSV。 [作者发布页](https://github.com/Swiftloke/ROB/releases/tag/1.0) · [独立测试与旧即时存档复测](../dist/Verification/3DS-Motion-Guest-Compatibility.log)

签名版 0.57.0 的软件与 Vulkan 内置模式都从游戏库运行了原创诊断。测试确认左右和上方拖动的输入符号、松开后精确回到零角速度，以及关掉面板后保持倒置时可以继续使用方向键。两种模式也分别用画面对照确认了倾斜与回正。 [签名版实测](../dist/Verification/3DS-Motion-Studio.log) · [软件体感画面](../dist/Verification/Handheld-3DS-Motion-Software-Right.png) · [Vulkan 倒置画面](../dist/Verification/Handheld-3DS-Motion-Vulkan-Inverted.png)
