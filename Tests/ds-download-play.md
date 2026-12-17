# DS 下载游玩与跨世代迁移复测

《黑／白》在主线通关后，可通过 DS 下载游玩接收《钻石》《珍珠》《白金》《心金》《魂银》里的宝可梦。第 5 世代游戏负责发起，第二台 DS 保持第 4 世代卡带插入，并在主菜单点「DS 下载游玩」。正式流程需要可启动的原机 DS BIOS、固件、两个版本的游戏文件及符合条件的进度。 [任天堂日版游戏说明](https://www.nintendo.co.jp/ds/irbj/index.html) · [《黑》操作手册](https://csassets.nintendo.com/noaext/image/private/t_KA_PDF/DS_Pokemon_Black#page=13) · [melonDS 固件说明](https://github.com/melonDS-emu/melonDS#how-to-use)

## 在 Handheld Studio 中开始

1. 在「DS 系统资料」导入原版 DS 或 DS Lite 的两个 BIOS 文件和可启动固件，再导入两份游戏和已有进度。
2. 从目标游戏卡片打开「DS 下载游玩」，选择来源卡带并打开两个窗口。主机在游戏内发起，接收端在 DS 菜单点「DS 下载游玩」。
3. 两边在游戏内完成操作并保存，再关掉双窗。回到同一组的「DS 下载游玩」，点「采用两份会话存档」。游戏库会一次切换两款游戏的单人进度，原存档保留。
4. 对从 0.42.0 起采用的记录，回到同一组可选「恢复采用前的进度」或「切回迁移后进度」。两款游戏会一起切换，后续单人进度写入当时选用的那套档案。

单人进度在会话开始后发生变更时，可以从「会话管理」选择从当前单人进度新建会话。先前的会话文件会归档。《黑／白》到《黑 2／白 2》的回忆连接同样使用下载游玩，来源卡带的存档可以保持原样。 [《黑 2》操作手册](https://csassets.nintendo.com/noaext/image/private/t_KA_PDF/DS_pokemon_black_2#page=5) · [签名应用的成对存档界面](../dist/Verification/Handheld-DS-Download-Play-Adopted.png)

## 本机诊断

在项目根目录运行。第一个命令用开发构建的内核。第二个命令读取本地签名应用中的内核。

```sh
python3 Tests/ds-download-play-behavior.py
python3 Tests/ds-download-play-behavior.py \
  "dist/Handheld Studio.app/Contents/Resources/Cores/$(uname -m)/melondsds_infrared_libretro.dylib"
```

诊断用全新目录生成原创 ARM9、ARM7 程序和合成固件设置。仅在本地测试中使用的 CRC32 填充让原版 melonDS 识别其 BIOS 路径。原生复位的 ARM9 显示绿色，并读出插入的 Slot‑1 卡带编号 `0x000100C2`，读取已有 Flash 字节 `0x47` 并将后一字节写成 `0x5E`。ARM7 通过固件 SPI 读取两个设置块，确认卡带自动启动位都已清除。主机直接进入卡带，显示蓝色并保留 Flash 字节。测试也确认缺少固件时接收端明确报错。 [ARM9 诊断源码](ds-download-play-reset-guest.c) · [ARM7 诊断源码](ds-download-play-settings-guest.c) · [样本生成器](build-ds-download-play-fixture.py)

打包版从游戏库打开两窗并核对各自的启动路径和本地无线端点。关闭窗口后，接收端的工作存档保留 `0x5E`，单人原存档保持原值。成对采用后，从游戏库普通启动接收端卡带，诊断读取到新值并把画面显示为紫色。 [接收端复位画面](../dist/Verification/Handheld-DS-Download-Play-Receiver.png) · [重新单人启动的画面](../dist/Verification/Handheld-DS-Download-Play-Solo.png)

签名的 0.42.0 实测在同一组游戏中恢复采用前的进度，普通启动后读到原 Flash 字节 `0xFF` 并显示蓝色。完全退出并重开应用后，切回迁移后进度，普通启动读到 `0x5E` 并显示紫色。退出后核对了两份原档和两份迁移档。 [恢复界面](../dist/Verification/Handheld-DS-Download-Play-Previous.png) · [原进度读档](../dist/Verification/Handheld-DS-Download-Play-Solo-Previous.png) · [迁移后读档](../dist/Verification/Handheld-DS-Download-Play-Solo-Migrated-Again.png) · [签名版实测](../dist/Verification/DS-Download-Play-Paired-Recovery.log)

上述诊断覆盖复位路径、卡带、Flash 和固件设置。DS 本地无线的双向传输另有公开样本测试。正式游戏的下载、迁移小游戏和两边进度仍需在对应游戏中实测。 [签名版诊断及无线日志](../dist/Verification/DS-Download-Play-Diagnostic.log) · [本地无线复现](ds-local-wireless.md)
