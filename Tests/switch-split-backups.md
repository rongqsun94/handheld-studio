# Switch 分卷导入复测

从项目根目录生成原创 Switch 测试卡带和安装包。脚本打印 `Verification files` 路径，里面包含标准 XCI、含起始区的 XCI、NSP 及仅供样本使用的系统资料。然后构建签名应用。 [卡带样本与隔离配置](switch-card-images.md)

```sh
python3 Tests/check-switch-xci.py --build-only --prefixed
./Scripts/build-app.sh
swift test --filter 'splitSwitch|switchSplitBackup'
```

在样本目录把同一份 XCI 分成多个文件，再通过应用的 ⌘O 选择 `原作分卷.xci` 文件夹。也可选择里面的 `01`。下列命令生成与 nxdumptool 新版相同的编号布局。 [分卷行为](https://github.com/DarkMatterCore/nxdumptool/issues/142)

```sh
mkdir -p '原作分卷.xci'
split -a 2 -d -b 256k 'Handheld XCI Probe.xci' '原作分卷.xci/'
```

合并后的卡带应与原卡带通过 `shasum -a 256` 得到相同的摘要。按隔离配置启动可在客体画面读到 `Original RomFS message`。可分别用同样的字节顺序测试 `原作.xc0`、`原作.ns0`、`原作.xci.00` 和 `原作.nsp.00` 的并列文件。选择中间的一卷后，应用会从第 0 卷开始查找。删除中间一卷时应提示缺少的编号。删掉包内仍有数据范围的最后一卷时应提示容器不完整。 [旧版命名](https://github.com/oMaN-Rod/nxDumpFuse#supported-filename-formats)

签名版实测从游戏库用 Eden 启动分卷 XCI，用 Ryubing 启动分卷 NSP。移走原分卷并重开应用后，Eden 从本机副本再次读出游戏内容。另将原创卡带所在的第一卷扩展至 `0xFFFF0000` 字节，再附上一份带数据的尾卷，合并结果为 4,299,096,062 字节，SHA-256 与按顺序读取两卷相同。 [Eden 画面](../dist/Verification/Handheld-Split-XCI-Eden.png) · [Ryubing 画面](../dist/Verification/Handheld-Split-NSP-Ryubing.png) · [重开后实测](../dist/Verification/Handheld-Split-XCI-Reopened.png) · [截断提示](../dist/Verification/Handheld-Split-XCI-Incomplete.png) · [测试记录](../dist/Verification/Switch-Split-Backup-Studio.log)
