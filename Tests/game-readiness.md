# Switch 和 3DS 游戏文件检查

在项目根目录运行下面的命令。Switch 构建脚本会生成标准 XCI、保留起始区的 XCI 和 NSP，并打印样本文件夹。将命令中的路径换成脚本打印的 `Verification files`。3DS 样本取自作者发行版，卡带封装脚本会核对发行版文件的 SHA-256。 [Switch 样本构建](switch-card-images.md) · [3DS 样本来源](../FIXTURES.md)

```sh
./Scripts/build-app.sh
python3 Scripts/fetch-fixtures.py
python3 Tests/create-3ds-cartridge-fixture.py .build/fixtures/minesweeper.cia .build/fixtures
python3 Tests/check-switch-xci.py --build-only --prefixed
python3 Tests/game-readiness-behavior.py --switch-fixtures '/生成的样本目录'
```

测试调用签名应用中的 `HandheldAudit`。三种 Switch 本体包均能匹配临时目录中的原创作品。独立 NCA 和 ExeFS NSP 有自己的程序状态。缺少或用错测试密钥时，报告保留文件结构结果并将本体 ID 留空。开源扫雷卡带与开源 2048 均渲染出画面。扫雷的 CIA 被识别为待安装，另外两个临时副本用于验证加密标记和文件截断提示。 [NCA 头部格式](https://switchbrew.org/wiki/NCA_Format) · [NCCH 格式](https://www.3dbrew.org/wiki/NCCH) · [Azahar 支持的备份](https://github.com/azahar-emu/azahar/wiki/Dumping-Games)

图形界面可以用同一份样本复测。按 [原创卡带的隔离配置](switch-card-images.md) 打开应用后，右键导入的 Switch 游戏查看文件检查、更新、DLC、模组和存档迁移窗口。导入扫雷卡带和 CIA 后，可以分别查看其可执行和待安装状态。 [签名版实测记录](../dist/Verification/Game-Readiness-Studio.log)
