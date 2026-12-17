# 经典掌机卡带补丁

右键游戏库内的 GB、GBC、GBA 或 DS 游戏，点「应用卡带补丁」，选择 `.ips`、`.ips32`、`.ups`、`.bps`、`.xdelta`、`.xdelta3` 或 `.vcdiff` 文件。`.ips` 文件也可使用 IPS32 格式。可以把作者公布的底本十六进制 CRC32、MD5、SHA-1 或 SHA-256 粘贴到「底本校验值」。应用核对底本后，将修改后的 ROM 写入 `Patched Games`，并为补丁版建立独立的游戏条目、游戏内存档和即时存档。右键「查看补丁信息」可核对底本、补丁和输出文件的 SHA-256。 [mGBA 补丁支持](https://mgba.io/2014/12/09/announcing-mgba/) · [补丁格式和校验能力](https://rom-weaver.com/docs/patch-formats)

UPS 和 BPS 会检查补丁、原文件与输出文件的 CRC32。xdelta 使用补丁本身提供的校验信息。IPS 格式没有来源校验，选择补丁时需要确认原游戏的地区及发行版本。游戏库会检查生成的卡带文件头。对同一游戏重复导入产生相同结果的补丁会复用已有条目和存档。 [xdelta 源码](https://github.com/jmacd/xdelta)

```sh
python3 Scripts/fetch-fixtures.py
./Scripts/build-app.sh
python3 Tests/build-cartridge-patch-fixtures.py
swift test --filter 'cartridgePatch|CartridgePatch|IPS32'
```

测试生成器只使用公开样本及原创修改。IPS 改变 DMG Acid2 的像素配色，BPS 修改 Conway’s Conquerors 的菜单标题，UPS 修改 Varooom! 3D 的菜单文字，xdelta 将 Quina 的开始提示改成英文。生成器同时留下可逐字节核对的预期输出。测试输入来自 `.build/fixtures`，补丁生成至 `.build/cartridge-patches-fixtures`。 [公开样本来源](../FIXTURES.md) · [样本补丁生成器](build-cartridge-patch-fixtures.py)

签名版 0.47.0 从原生文件选择器导入了上述四份补丁，并检查四份输出与预期文件逐字节一致。重开后四份补丁版都进入游戏画面，原 Game Boy 条目的即时存档字节保持一致。 [完整记录](../dist/Verification/Cartridge-Patches-Studio.log) · [GB 配色实测](../dist/Verification/Handheld-GB-IPS.png) · [DS 原提示](../dist/Verification/Handheld-DS-Original-Prompt.png) · [DS 英文提示](../dist/Verification/Handheld-DS-Xdelta.png)

签名版 0.53.0 拒绝了一个同样为 32 KiB 的 GBC 错误底本。失败前后的游戏库和文件树完全一致。Conway’s Conquerors 的原版和补丁版在重开后读回了不同的 8 KiB 存档，分别保留西班牙语和英语设置。 [实测记录](../dist/Verification/Cartridge-Patch-Integrity-Studio.log) · [错误底本提示](../dist/Verification/Handheld-Patch-Integrity-Wrong-GBC.png) · [持久化补丁信息](../dist/Verification/Handheld-Patch-Integrity-Receipt.png)

Quina 的 IPS32 测试在 16 MiB 之外写入标记，并实际渲染了英文提示。另一次导入使用 xdelta 和提供的原版 CRC32，输出逐字节符合预期。独立下载的 rom-weaver 合成 GB 样本也通过了 IPS 输出的 SHA-256 比对。 [DS 翻译画面](../dist/Verification/Handheld-Patch-Integrity-Translated-DS.png) · [xdelta 校验](../dist/Verification/Handheld-Patch-Integrity-Xdelta-CRC32.png) · [独立 IPS 样本](https://github.com/rom-weaver/rom-weaver/tree/d6ab86c07cd745630b532bafc9c0f29d1831a8f8/tests/fixtures/apply-matrix/gb)
