# DS 与 GBA 双卡迁移存档

在 DS 游戏卡片上点 GBA 卡槽，从游戏库选一款已有普通存档的 GBA 游戏，再点「插入」。应用从当前单人进度为两张卡带各建一份工作存档。开始 DS 游戏，在游戏内完成迁移并保存，然后退出。回到 DS 卡片菜单，打开「管理双卡迁移存档」，点「采用双卡迁移存档」。采用会一起选择两份新进度并弹出虚拟 GBA 卡带。之后可分别启动两款游戏。 [伙伴公园官方说明](https://www.pokemon.co.jp/ex/b2w2/system/system09.html) · [《钻石》官方手册](https://csassets.nintendo.com/noaext/image/private/t_KA_PDF_MIN/DS_Pokemon_Diamond?_a=DATAg1AAZAA0#page=18)

在同一菜单可以选择「恢复迁移前的进度」或「切回迁移后进度」。两套单人进度可以分别继续游玩。采用工作存档需要两张卡带都写入新数据。若开始双卡后又更新了任一款游戏的单人存档，重新插入可从新的单人进度建立工作副本。手动选择外部文件时，仍可从游戏卡片菜单导出 GBA 副本。

桌面版 mGBA 的 Flash1M 存档可以包含 16 字节卡带时钟。单人 GBA 可导入并恢复有效时钟，从 0.79.0 起也会记录运行中更新的时钟。双卡内核接收 128 KiB 卡带存档区，导出或采用时会把原始时钟数据附回。未写入有效时钟的桌面版文件仍可导入卡带进度。 [mGBA 存档源码](https://github.com/mgba-emu/mgba/blob/0756cfb071bf1031b60777cfa02efa360a015c32/src/gba/savedata.c#L606-L693)

签名版测试用原创 DS 程序实际写入 DS Flash 和 GBA SRAM。采用后应用重启，两款样本分别从普通存档读回预期标记，恢复迁移前进度后也从两份旧存档读回了相应数据。另用公开的 Varooom! 3D 卡带文件及生成的 Flash 存档，让 DS 客体在两个 64 KiB 存储区分别写入一个字节。软件渲染和 3× OpenGL 都在退出后核对了完整的 128 KiB 副本，并冷启动读回写入值。 [采用界面](../dist/Verification/Handheld-Slot2-Paired-Adopted.png) · [DS 单人读回](../dist/Verification/Handheld-Slot2-Paired-DS-Solo.png) · [GBA 单人读回](../dist/Verification/Handheld-Slot2-Paired-GBA-Solo.png) · [签名版实测](../dist/Verification/Slot2-Paired-Adoption-Studio.log) · [公开样本来源](../FIXTURES.md)

从 0.81.0 起，虚拟卡槽把 Flash 扇区擦除范围限制在所选的 4 KiB 扇区。Flash 编程先读取原字节，再按芯片规则清除相应位。写入命令发出后，恰好与命令值相同的字节也可以写入。一起采用双卡进度时，修改后的 128 KiB 数据和原来的时钟尾部随 GBA 存档带回单人。原单人进度可通过「恢复迁移前的进度」读回。 [原机协议与芯片](https://mgba-emu.github.io/gbatek/#gba-cart-backup-flash-rom) · [伙伴公园总线记录](https://ethanplant.ca/writing/pal-park/) · [签名版测试与采用](../dist/Verification/DS-Slot2-Flash-Sectors.log)

```sh
cores="$PWD/dist/Handheld Studio.app/Contents/Resources/Cores/$(uname -m)"
HANDHELD_CORES="$cores" python3 Tests/slot2-behavior.py \
  --stock "$PWD/Cores/$(uname -m)/melondsds_libretro.dylib" --opengl "$cores/melondsds_unified_libretro.dylib"
```

在项目根目录运行以下命令。Flash 诊断需要 Xcode 命令行工具。Swift 测试会覆盖原子采用、成对恢复、单边变化、新的单人进度、占用锁以及提交失败清理。

```sh
python3 Scripts/fetch-fixtures.py
./Scripts/build-app.sh
swift test --filter 'slot2PairedAdoption'
cores="$PWD/dist/Handheld Studio.app/Contents/Resources/Cores/$(uname -m)"
HANDHELD_CORES="$cores" python3 Tests/slot2-behavior.py \
  --stock "$PWD/Cores/$(uname -m)/melondsds_libretro.dylib" --opengl "$cores/melondsds_unified_libretro.dylib"
```
