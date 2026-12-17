# Switch 游戏更新测试

运行脚本构建原创游戏 `Handheld Update Probe`。它生成版本为 1.0.0 的 XCI，以及版本 1.0.1 和 1.0.2 的更新 NSP。两个更新包各包含重新编译的程序、版本信息和 Patch CNMT。游戏的 Title ID 为 `0100000012AB4000`。每个程序启动后都会在画面显示自己的编译版本，格式为 `Running original program version 1.0.2`。 [构建脚本](switch-update-probe.py) · [游戏源码](switch-update-guest.c) · [CNMT 格式](https://switchbrew.org/wiki/CNMT)

```sh
python3 Tests/switch-update-probe.py
```

脚本需要项目已有的 Lima Switch 构建环境、Eden CLI 和打包版 Ryubing。它为每次运行创建临时目录，并生成样本专用的密钥和配置。仅生成样本与图形测试配置时，加上 `--build-only`。 [Eden CLI 构建说明](eden-native-build.md) · [卡带测试](switch-card-images.md)

| 样本 | SHA-256 |
|---|---|
| `Handheld Update Probe.xci` | `71e6f77a1fbad98b98a66ce4aeaa883172b792a748a28711ecf5e09bc6c28603` |
| `Handheld Update 1.0.1.nsp` | `f71dd1213fe39c503276442564a0517f9ba464a263bc7998b233aa141025a74a` |
| `Handheld Update 1.0.2.nsp` | `c42f9435cf03359c8820fbec8b216d0e8f1784a0031768fecfd48ff17067c0ea` |

Eden 0.2.1 从隔离 NAND 读取指定更新，日志记录对应的 ExeFS 版本。三个版本都实际执行了各自的游戏程序，并由程序输出编译版本。脚本也保留已安装的 1.0.2，禁用更新后验证游戏实际运行 1.0.0。Ryubing 1.3.3 把两个 NSP 保留在同一隔离配置，按 1.0.0 → 1.0.2 → 1.0.1 → 1.0.0 的顺序重新启动。脚本核对每次加载的游戏版本和主程序 NSO 的 Build ID。Ryubing 的自动化检查止于原生加载器，画面输出可以用下方的图形配置复验。 [Eden 更新加载器](https://github.com/eden-emulator/mirror/blob/58c1e20ee58efa3900ba616207d460886214480b/src/core/file_sys/patch_manager.cpp) · [Ryubing 更新加载器](https://git.ryujinx.app/projects/Ryubing/src/tag/1.3.3/src/Ryujinx.HLE/Loaders/Processes/Extensions/NcaExtensions.cs)

打包版 Handheld Studio 0.16.0 使用隔离的游戏库和模拟器配置运行了三个版本。两个模拟器的游戏画面都显示了实际执行程序的版本，Eden 原有的 Qt 配置通过逐字节比较。游戏库的更新界面也完成了 Eden 的文件登记与选择，以及 Ryubing 的选择和清除。试验使用原创程序及其专用测试系统资料。 [更新管理界面](../dist/Verification/Handheld-Switch-Updates.png)

| 模拟器 | 本体 | 更新 1.0.1 | 更新 1.0.2 |
|---|---|---|---|
| Eden 0.2.1 | [画面](../dist/Verification/Eden-Switch-Update-1.0.0.png) | [画面](../dist/Verification/Eden-Switch-Update-1.0.1.png) | [画面](../dist/Verification/Eden-Switch-Update-1.0.2.png) |
| Ryubing 1.3.3 | [画面](../dist/Verification/Ryubing-Switch-Update-1.0.0.png) | [画面](../dist/Verification/Ryubing-Switch-Update-1.0.1.png) | [画面](../dist/Verification/Ryubing-Switch-Update-1.0.2.png) |

将 `fixture_dir` 设为构建脚本打印的 `Verification files` 路径，启动独立的工作台实例。导入样本的 XCI，再从游戏卡片添加要测试的更新 NSP。Ryubing 使用目录内已有的 `profile-gui`。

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

## 更新包与游戏编号

工作台通过可读取的 NCA Meta 头部匹配更新编号。它能识别独立更新以及同一游戏的本体与更新合包。XCI 的检查使用卡带游戏内容所在的 `secure` 分区。仅含 Control 和 Meta 的更新也可通过编号核对。模拟器随后读取实际 Patch CNMT 和可用内容。 [NCA 头部](https://switchbrew.org/wiki/NCA) · [XCI 分区](https://switchbrew.org/wiki/XCI) · [CNMT 格式](https://switchbrew.org/wiki/CNMT)

分类复测使用原创的 1.0.1、1.0.2、本体 XCI 和 Orchard DLC。将同一原创本体与 1.0.2 的 NCA 合入一个临时 XCI 后，也识别出匹配的更新。报告包含生成方式和六个输入文件的 SHA-256。 [分类实测](../dist/Verification/Switch-Update-Header-Classification.log)

签名版 0.55.0 在 Eden 和 Ryubing 中保存了另一份原创诊断的 1.0.1 更新。添加同游戏的本体副本、同游戏的纯 DLC 或另一游戏的更新时，界面均给出对应提示。在点「应用」之前把候选更新换成纯 DLC，或把已选更新在启动之前替换为纯 DLC，也会拦下这次操作。两款模拟器都能用保存的正确配置运行 1.0.1。暂移走已选文件后，Ryubing 仍用自己的启动流程运行了 1.0.0，本来的更新选择保留在资料中。Eden 也用一份历史上保存了更新 Title ID 的游戏库记录启动了 1.0.1。 [签名版实测](../dist/Verification/Switch-Update-Identity-Studio.log) · [Eden 更新画面](../dist/Verification/Handheld-Switch-Update-Identity-Eden-Retained-Guest.png) · [Ryubing 本体画面](../dist/Verification/Handheld-Switch-Update-Identity-Ryubing-Missing-Update-Base.png)
