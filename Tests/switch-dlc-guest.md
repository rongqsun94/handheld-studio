# Switch DLC 测试

`Handheld DLC Probe` 使用原创程序、数据文件和测试专用密钥。XCI 本体的 Title ID 是 `0100000012AB6000`，两个 AddOnContent NSP 的 Title ID 分别为 `0100000012AB7001` 和 `0100000012AB7002`。两个 DLC 的 RomFS 分别包含 Orchard 和 Workshop 的数据。合包 NSP 包含相同两组内容，更新 NSP 则将本体程序升级到 1.0.1。 [样本构建脚本](switch-dlc-probe.py) · [游戏源码](switch-dlc-guest.c) · [CNMT 格式](https://switchbrew.org/wiki/CNMT)

```sh
python3 Tests/switch-dlc-probe.py
```

脚本使用项目已有的 Lima Switch 构建环境、Eden CLI 和打包版 Ryubing。在新建的临时目录中运行，生成的路径显示在 `Verification files`。加上 `--build-only` 可只构建样本和图形测试用的隔离配置。 [Eden CLI 构建说明](eden-native-build.md) · [卡带测试](switch-card-images.md)

| 样本 | SHA-256 |
|---|---|
| `Handheld DLC Probe.xci` | `ad5049becfbcb877a4d61b5605a8d3fb91bc259b7cac16151c4a75a49b7545c7` |
| `Handheld Orchard DLC.nsp` | `908f6bee704da1607fd15aacbe672546f6c106021233c909d0cd631967487e8f` |
| `Handheld Workshop DLC.nsp` | `96839f6aee16fd7faca512f2484c3d8075764f954272f48ad1bd5cb758e31b30` |
| `Handheld Combined DLC Bundle.nsp` | `c18bf5d347bf1c10fdbbbe11d4e321485279376ac53b19f389b760b3f987f4a6` |
| `Handheld DLC Probe Update 1.0.1.nsp` | `c05d51211fc15f1a0aadb2515195a222fb21bd3d1271544feb02145f6b1fd9b6` |

Eden 0.2.1 运行原始 XCI，测试无 DLC、仅 Orchard、同时启用两项和仅 Workshop。来宾程序核对了服务返回的 DLC 数量，打开了各自的 RomFS，并逐字节比较其中的测试数据。保留两份已安装 DLC 并关闭本体的原生 DLC 开关后，游戏只看到本体。安装更新 1.0.1 后，重新编译的程序也读到了两份 DLC。Eden 命令行出于便于复测使用临时 NAND；Studio 的临时外部内容目录可用下方图形流程验证。 [Eden 的 DLC 服务](https://github.com/eden-emulator/mirror/blob/58c1e20ee58efa3900ba616207d460886214480b/src/core/hle/service/aoc/addon_content_manager.cpp)

Ryubing 1.3.3 的自动化检查核对原生加载器在同一个临时配置里依次登记的 Title ID，包括清除选择、同时加载更新 1.0.1，以及在同一个合包中只启用 Workshop。游戏画面会显示编译版本及 DLC 读取结果。 [Ryubing 的加载实现](https://git.ryujinx.app/projects/Ryubing/src/tag/1.3.3/src/Ryujinx.HLE/Loaders/Processes/Extensions/PartitionFileSystemExtensions.cs)

将 `fixture_dir` 设为构建脚本打印的路径，再启动一个隔离的 Studio。把样本 XCI 导入游戏库，在右键菜单选择「管理 Switch DLC」。系统资料齐全时，界面会尝试识别本体编号。用「添加 DLC 包」选择单项或合包 NSP，用游戏更新菜单选择 1.0.1。预期画面会按启用情况显示 `DLC count 2 | Orchard read | Workshop read` 或对应的单项状态。

打包版已从游戏库在 Eden 上选用合包和 1.0.1，游戏实际读到了两份 DLC 的数据。切换至「关闭全部 DLC」后，1.0.1 程序仍然运行，两个扩展都显示关闭。原有 Eden 配置通过逐字节比较。 [添加合包](../dist/Verification/Handheld-Switch-DLC.png) · [1.0.1 同时读取两项](../dist/Verification/Eden-Switch-DLC-Enabled.png) · [关闭全部 DLC](../dist/Verification/Eden-Switch-DLC-Disabled.png)

0.84.0 支持指定更新时沿用 Eden 外部目录中的独立 DLC。可在隔离的 Eden 资料里登记一个同时存放较新更新和 Orchard NSP 的目录，从工作台为同一游戏选择 1.0.1。游戏应继续显示 1.0.1，并读到 Orchard。另选 Workshop 后，两个 DLC 都应可读。关闭全部 DLC 后，这个版本的游戏应显示 DLC 数为 0。源目录和日常配置可以在退出后用哈希核对。 [实测记录](../dist/Verification/Eden-External-DLC.log)

0.85.0 也沿用含有更新和 DLC 的外部 NSP 或 XCI 中的同游戏 DLC。可把较新更新和 Orchard 合入一个包，留在 Eden 外部目录，然后从工作台指定 1.0.1。验收时检查游戏程序输出的版本和 Orchard 中的实际数据。两份更新标为同一版本时，还需核对程序输出中的区分标记。使用票据的 DLC 样本需要匹配的票据或所选模拟器原有的密钥资料。 [合包与同版本对照](../dist/Verification/Eden-Mixed-DLC.log) · [NCA 格式](https://switchbrew.org/wiki/NCA)

打包版在 Ryubing 中登记了同一个合包。关闭 Orchard 后，从游戏库启动 1.0.1，游戏报告一项 DLC，并验证了 Workshop 的 RomFS 数据。再次启用 Orchard 并重开 1.0.1，游戏读到了两份数据。 [逐项启用](../dist/Verification/Handheld-Ryubing-DLC.png) · [只读取 Workshop](../dist/Verification/Ryubing-Switch-DLC-Workshop.png) · [读取两项](../dist/Verification/Ryubing-Switch-DLC-Both.png)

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

## 压缩更新和 DLC

工作台的「添加更新包」和「添加 DLC 包」均可选择 NSZ 或 XCZ。导入使用当前模拟器的资料核对 Title ID，再把还原的包保存在 `Imported Switch Add-Ons`。选择内容并点击「应用」后，可以移走原压缩包，重开应用再从游戏卡片验证。

本机复测用上游 NSZ 5.0.0 压缩原创 1.0.1 更新和两个 DLC。Swift 测试构建真实 NCZ 包，覆盖更新归属、附加内容路径、重复导入和取消。 [上游工具](https://github.com/nicoboss/nsz/releases/tag/5.0.0) · [更新窗口](../dist/Verification/Handheld-Switch-Compressed-Update.png) · [DLC 窗口](../dist/Verification/Handheld-Switch-Compressed-DLC.png) · [样本和原生内核测试](../dist/Verification/Handheld-0.77-Compatibility.log)

```sh
swift test --no-parallel --filter 'switchAddOnImport|switchCompressedArchive'
```
