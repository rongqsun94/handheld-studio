# GBA 到 DS 的连续迁移

宝可梦从第 3 代移到第 4 代时，先在支持的游戏里使用双卡和伙伴公园，再在 Handheld Studio 采用两张卡带的存档。继续第 4→5 代时，从第 5 代的游戏卡片打开「DS 下载游玩」，把刚采用了新存档的第 4 代游戏选作接收端。使用游戏内的传送流程，结束并退出两扇窗口后，采用两份会话存档。打开下一段时，应用会以两款 DS 游戏当前选用的单人存档为起点。 [两段迁移的官方说明](https://www.pokemon.co.jp/ex/b2w2/system/system09.html) · [双卡操作](slot2-paired-adoption.md) · [下载游玩与主机资料](ds-download-play.md)

在第 5 代游戏的「DS 下载游玩」窗口选择对应的接收端和迁移记录。两段记录衔接时，「恢复整段迁移前的进度」和「切回整段迁移后进度」可以一起切换 GBA、来源 DS 和目标 DS 的单人存档。也可以只切换两款 DS 游戏，再从第 4 代游戏的双卡设置处理第一段迁移。两种切换都以三款游戏或两款 DS 游戏当前选用的进度为准。

同一对 DS 游戏反复迁移时，界面的「迁移记录」列出各次采用。选择较早的记录后可以恢复或重选那一对进度。发布前会确认目标存档可以读取，再一次更新游戏库。回归覆盖连续两次迁移后按记录回退、三个端点一起切换，以及存档被占用、文件缺失或三个进度只匹配其中一段时的行为。 [Swift 回归](HandheldStudioTests/DSMigrationChainingTests.swift)

签名版用原创双卡程序写入第一段存档，再用原创 DS 接收端启动诊断验证第二段。接收端会在读到第一段标记 `0x5E` 后写入 `0x91`。以原单人存档启动时，第二个标记保持擦除值。采用第二段后，来源 DS 单人启动读到了两个标记。实测还核对了三款游戏恢复原进度再切回，以及先撤销第二段、再撤销第一段的界面和存档文件。 [签名版实测](../dist/Verification/DS-Migration-Chain-Studio.log) · [整段切换选项](../dist/Verification/Handheld-DS-Chain-Full-Ready.png) · [恢复到迁移前](../dist/Verification/Handheld-DS-Chain-Full-Previous.png)

多条记录的界面复测在独立测试库中加入了一次模拟采用。缺少日期的旧版记录显示为「第 1 次迁移」。选择这条记录可逐段回退到更早的存档，并按相反顺序逐段切回。两款 DS 的文件均按所选记录核对。 [记录选择器](../dist/Verification/Handheld-DS-Chain-History-Records.png)

```sh
swift test --filter 'selectsExactDownloadPlayHistory|adoptsSlot2AndDownloadPlay|refusesCombinedSwitch'
```
