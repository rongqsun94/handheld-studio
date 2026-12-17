# Switch 卡带和安装包测试

运行下面的命令，用固定工具链构建原创游戏内容。脚本生成标准 XCI、带 0x1000 字节卡带起始区的 XCI 和由三个 NCA 组成的 NSP。每种输入包含原创 Program、Control 和 Application CNMT，程序启动后从 RomFS 读取并显示 `Original RomFS message`。 [构建脚本](check-switch-xci.py) · [程序源码](switch-romfs-guest.c) · [XCI 格式](https://www.switchbrew.org/wiki/XCI)

```sh
python3 Tests/check-switch-xci.py --prefixed
```

在这台 Apple 芯片 Mac 上，Eden 0.2.1 的 CLI 对三份文件均验证了客体实际读出 RomFS 文字，Ryubing 1.3.3 的原生 CLI 对三份文件均记录了对应加载器及 `Application Loaded`。读取的游戏名、版本和 Title ID 是 `Handheld XCI Probe`、`1.0.0` 和 `0100000012AB2000`。文件使用隔离配置和原创测试数据生成。 [Eden 卡带加载器](https://github.com/eden-emulator/mirror/blob/58c1e20ee58efa3900ba616207d460886214480b/src/core/file_sys/card_image.cpp) · [Ryubing 加载器](https://git.ryujinx.app/projects/Ryubing/src/tag/1.3.3/src/Ryujinx.HLE/Loaders/Processes/ProcessLoader.cs)

| 样本 | SHA-256 |
|---|---|
| `Handheld XCI Probe.xci` | `83bd71b3f90b0c55f2de5410eebb6c6ef2143f835bad8a35e4e4f32b102c5efd` |
| `Handheld Prefixed XCI Probe.xci` | `06d20f0e56e7188fa9e21c805861efcf466de8dea5cdcb3d740e92eb235e0856` |
| `Handheld NCA Package Probe.nsp` | `86a0e2e976b21c1b96fe0d312696d112928b70385f88c8433655aa8f022eca5b` |

在打包版工作区里右键游戏卡片打开「检查 Switch 游戏文件」。原创 XCI 显示 secure 分区内的三个 NCA。将副本尾部截掉 4096 字节，检查窗口报告长度不足。批量检查也能区分相同两种结果。 [完整卡带](../dist/Verification/Handheld-XCI-Inspection.png) · [截断卡带](../dist/Verification/Handheld-XCI-Truncated.png) · [审计回归](rom-audit-behavior.py)

在打包游戏库中切换启动内核，两个内核都运行了标准 XCI 和含三个 NCA 的 NSP。四次均显示客体从 RomFS 读取的原文。 [Eden XCI](../dist/Verification/Eden-XCI-Boot.png) · [Ryubing XCI](../dist/Verification/Ryubing-XCI-Boot.png) · [Eden NSP](../dist/Verification/Eden-NSP-NCA-Boot.png) · [Ryubing NSP](../dist/Verification/Ryubing-NSP-NCA-Boot.png)

加 `--build-only` 可生成图形测试文件。把 `fixture_dir` 设为脚本打印的 `Verification files` 路径，下面的命令使用专门为该样本生成的系统资料和游戏库。Eden 初次启动若弹出密钥提示，选 No 后让它继续读取原创卡带。运行测试时在 Ryubing 的版本提示可选择先继续使用 1.3.3。

```sh
mkdir -p "$fixture_dir/gui-eden-data/eden/keys"
cp "$fixture_dir/fixture.keys" "$fixture_dir/gui-eden-data/eden/keys/prod.keys"
open -Fn --env "HANDHELD_DATA=$fixture_dir/Studio" \
  --env "XDG_DATA_HOME=$fixture_dir/gui-eden-data" \
  --env "XDG_CONFIG_HOME=$fixture_dir/gui-eden-config" \
  --env "XDG_CACHE_HOME=$fixture_dir/gui-eden-cache" \
  --env "HANDHELD_STUDIO_RYUBING_PROFILE=$fixture_dir/profile-gui" \
  -a "$PWD/dist/Handheld Studio.app"
```

## 压缩备份

先运行 `python3 Tests/check-switch-xci.py --build-only`，把 `fixture_dir` 设为输出的 `Verification files` 路径。下面的命令用固定版本的上游工具生成整段压缩、分块压缩、含 AES-CTR 段的 NSZ 和分块 XCZ。应用导入时由内置解码器还原文件。 [测试脚本](check-switch-compressed.py) · [上游工具](https://github.com/nicoboss/nsz/tree/78a12fe652a1f5ea4a7d8d1ca1d3dab80df1b377)

```sh
python3 -m venv .build/switch-nsz-qa/python
.build/switch-nsz-qa/python/bin/python -m pip install \
  zstandard==0.25.0 pycryptodome==3.23.0 enlighten==1.14.1 \
  blessed==1.21.0 prefixed==0.9.0 wcwidth==0.2.13
git clone --depth 1 --branch 5.0.0 https://github.com/nicoboss/nsz.git .build/switch-nsz-qa/nsz-5.0.0
.build/switch-nsz-qa/python/bin/python Tests/check-switch-compressed.py "$fixture_dir"
swift test --no-parallel --filter 'CompressedSwitch|switchNCZ|switchCompressedArchive'
```

Swift 测试使用生成的样本复测游戏库直接导入和 ZIP 导入，核对重复导入、源文件内容、空间限制和截断备份。整段及分块 NSZ 都还原成原始 NSP，XCZ 会重新生成卡带分区表并保留各成员的内容。移走两份原压缩备份后，从签名版游戏卡片重开，两次均显示样本读出的 RomFS 文字。 [NSZ 重开](../dist/Verification/Handheld-Switch-NSZ-Reopen.png) · [XCZ 重开](../dist/Verification/Handheld-Switch-XCZ-Reopen.png) · [本机验证](../dist/Verification/Switch-Compressed-Backups.log)
