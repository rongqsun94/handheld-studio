# Switch 模组测试

这些测试只使用原创程序和自制补丁，覆盖 Eden 的 ExeFS 补丁，以及 Eden 和 Ryubing 的 RomFS 文件替换。商业游戏的模组还需核对各版本的 Title ID，以及补丁要求的游戏版本和 Build ID。 [Eden 的补丁加载实现](https://github.com/eden-emulator/mirror/blob/58c1e20ee58efa3900ba616207d460886214480b/src/core/file_sys/patch_manager.cpp) · [Ryubing 的模组加载实现](https://git.ryujinx.app/api/v1/repos/projects/Ryubing/raw/src/Ryujinx.HLE/HOS/ModLoader.cs?ref=1.3.3)

## Eden 的 ExeFS 补丁

在项目根目录运行下面的命令。脚本使用现有的 [Switch ExeFS 样本源码](switch-exefs-guest.c) 和固定版本的 devkitPro 工具链，生成未加密的 `.nsp` 与匹配该程序 Build ID 的 `.ips` 补丁。

```sh
python3 Tests/switch-mod-probe.py
```

脚本在隔离配置中运行两个 Eden CLI 进程，检查原程序的调试消息、模组成功加载后的新消息，以及两次文字界面已更新的回执。加 `--build-only` 可以只生成图形测试所需文件。脚本会打印 ROM、模组文件夹和运行日志的位置。采用这个工具链时，原始 NSP 的 SHA-256 为 `401d267373fdf0af24088141f9a5881ff7c617a461a41104d4fba2172b33121d`，IPS 的 SHA-256 为 `55e8dc70b61164bcc554c7f50f7d1113bb4c4f9a16317c24893a198d87b2195d`。 [CLI 构建步骤](eden-native-build.md) · [复测脚本](switch-mod-probe.py)

1. 导入 `Handheld ExeFS Probe.nsp`，用 Eden 运行。画面有 `Original guest loaded from NSP`。
2. 退出 Eden。在游戏卡片上右键打开「管理 Switch 模组」，选择 Eden 并核对 Title ID `0100000012AB1000`。选择「导入模组文件夹…」，导入脚本生成的 `Guest Label Override`。
3. 重开游戏。画面改为 `Patched! guest loaded from NSP`。退出后停用该模组并重开，原始文字恢复。使用「恢复」把文件夹放回模组目录。 [导入后](../dist/Verification/Eden-ExeFS-Mod.png) · [停用后](../dist/Verification/Eden-ExeFS-Mod-Disabled.png)

## Eden 和 Ryubing 的 RomFS 文件替换

下面的命令用同一套工具链编译原创 RomFS 读取程序，并用固定提交的 hacPack 生成只供这项测试使用的 NCA。脚本会把生成的测试密钥写入两个隔离配置，并验证 Ryubing 在有模组时替换一个文件。加 `--build-only` 可单独生成测试资料。 [生成脚本](check-ryubing-romfs.py) · [样本源码](switch-romfs-guest.c) · [hacPack 源码](https://github.com/DarkMatterCore/hacPack/tree/e506cb58b7843d86df7518156debd28f3b575638)

```sh
python3 Tests/check-ryubing-romfs.py
```

把命令输出的 `Verification files` 路径传给下列命令可用同一份 NCA 验证 Eden。没有安装模组时，客体从 RomFS 读到 `Original RomFS message`。启用模组后，Eden 报告 LayeredFS 已应用，客体读到 `Studio LayeredFS replacement`。 [Eden 复测脚本](switch-mod-probe.py)

```sh
python3 Tests/switch-mod-probe.py --romfs-fixture '/刚生成的测试目录'
```

打包版 GUI 可用 `python3 Tests/check-ryubing-romfs.py --build-only --gui-profile` 生成单独的测试资料。`profile-gui` 中的原创版本记录用来通过 Ryubing 的启动检查。用下列命令打开 Studio，将 `fixture_dir` 设为脚本打印的 `Verification files` 路径。

```sh
open -Fn --env "HANDHELD_DATA=$fixture_dir/Studio" \
  --env "HANDHELD_STUDIO_RYUBING_PROFILE=$fixture_dir/profile-gui" \
  -a "$PWD/dist/Handheld Studio.app"
```

导入脚本生成的 `.nca`，选择 Ryubing，再打开「管理 Switch 模组」。填入 `0100000012AB2000`，导入脚本打印的模组文件夹。打包版实测从游戏库进入 Ryubing 后，画面显示 `Studio LayeredFS replacement`。退出、停用并从游戏库重开后，画面恢复成 `Original RomFS message`。 [导入后](../dist/Verification/Ryubing-RomFS-Mod.png) · [停用后](../dist/Verification/Ryubing-RomFS-Mod-Disabled.png)
