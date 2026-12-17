# 独立 Azahar 的存档迁移复测

右键 3DS 游戏，打开「迁移 3DS 游戏内存档」。已配置的主独立 Azahar 可以直接选为来源或目标。工作台读取该模拟器的标准、XDG 或便携存储设置，支持它实际配置的 SDMC 路径。若关闭了虚拟 SD 卡，会显示对应提示。

两边均可选「自选 Azahar SD 卡目录」，分别选择各自包含 `Nintendo 3DS` 文件夹的 SDMC 目录。同一目录的别名不能成为另一端。复制时按完整 Title ID 定位进度，并为目标已有进度保留可恢复的备份。

```sh
Tests/build-azahar-save-fixture.sh --verify
HANDHELD_CORES="$PWD/dist/Handheld Studio.app/Contents/Resources/Cores/$(uname -m)" \
  swift test --no-parallel --filter 'azaharStandalone|threeDSSaveCopy'
```

测试使用原创卡带 `counter.cci`。内置配置写出计数 1，配置了自定义 SDMC 的独立资料冷启动读回 1 并写出 2。分别设置手动来源和目标，将 2 复制到第三份 SD 卡，再复制回内置配置。恢复之前的备份后，客体重新读回 1。验证用签名包内 Azahar 内核运行客体，并从下屏像素读取计数。签名版界面也完成了向自定义 SDMC 的复制和两个手动指定目录间的复制。从工作台重开独立 Azahar 2127.1.1 后，客体画面显示迁入的计数 2。 [样本源码](azahar-save-guest.c) · [独立 Azahar 迁移窗口](../dist/Verification/Handheld-3DS-Standalone-Save-Routing.png) · [两个手动目录](../dist/Verification/Handheld-3DS-Manual-Save-Routing.png) · [独立版读档画面](../dist/Verification/Handheld-3DS-Standalone-Migrated-Guest.png)
