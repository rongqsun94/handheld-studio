# 原创 Switch 游戏内存档测试

原创程序使用 libnx 挂载当前账户的游戏内存档。每次运行会显示读到的计数和提交的新计数。按 Switch A 可再保存一次，按 Plus 可退出。样本的 Title ID 是 `0100000012AB3000`，SHA-256 是 `7322ff17b7303d56fb3716d4c4fc090abae7ca1c00960d71065b481039b9b55e`。测试工具从锁定版本生成 XCI 和隔离的系统目录。 [客体源码](switch-save-guest.c) · [libnx 存档驱动](https://switchbrew.github.io/libnx/fs__dev_8h.html) · [账户存档配置](https://www.switchbrew.org/wiki/NACP)

```sh
python3 Tests/switch-save-probe.py
```

Eden 的首次启动显示 `Read 0 | Wrote 1`，完全退出后重开显示 `Read 1 | Wrote 2`。脚本也核对真实存档中的四字节计数。Ryubing 的原生加载器会建立账户存档及其索引，脚本核对创建记录和生成的账户目录。 [复测脚本](switch-save-probe.py)

加上 `--build-only` 可以只准备桌面样本。将 `fixture_dir` 设为脚本打印的 `Verification files` 路径，用以下命令打开隔离游戏库。Eden 如果提示安装密钥，可以选 No 继续运行原创样本。将样本从 Eden 启动一次并退出，即得到值为 1 的原始进度。Ryubing 也可从自己的「启动内核」选项启动样本，单独创建自己的存档。

```sh
open -Fn --env "HANDHELD_DATA=$fixture_dir/Studio" \
  --env "XDG_DATA_HOME=$fixture_dir/eden/data" \
  --env "XDG_CONFIG_HOME=$fixture_dir/eden/config" \
  --env "XDG_CACHE_HOME=$fixture_dir/eden/cache" \
  --env "HANDHELD_STUDIO_RYUBING_PROFILE=$fixture_dir/profile-gui" \
  -a "$PWD/dist/Handheld Studio.app" --args --open-rom "$fixture_dir/Handheld Save Probe.xci"
```

打包版双向迁移使用两个独立的账户目录。先让 Eden 启动两次，写入计数 2，Ryubing 启动一次，写入计数 1。退出两边，从卡片打开「迁移 Switch 游戏内存档」，并填入 `0100000012AB3000`。

1. 选 Eden 来源和 Ryubing 目标后复制。从游戏库重开 Ryubing。客体显示 `Read 2 | Wrote 3`，原计数 1 保存在 Studio 的备份中。 [迁移界面](../dist/Verification/Handheld-Switch-Save-Transfer.png) · [Ryubing 读档](../dist/Verification/Ryubing-Switch-Save-Transferred.png)
2. 退出后把 Ryubing 的进度复制回 Eden。从游戏库重开 Eden，客体显示 `Read 3 | Wrote 4`。 [Eden 读档](../dist/Verification/Eden-Switch-Save-Transferred.png)
3. 退出两边，从「来源」选择初次迁移时创建的 Ryubing 备份。Studio 自动选择原来的 RyuPlayer 账户。还原后重开 Ryubing，客体显示 `Read 1 | Wrote 2`。恢复前的值 3 另行备份，Eden 的值仍为 4。 [恢复界面](../dist/Verification/Handheld-Switch-Save-Restore.png) · [Ryubing 读回原进度](../dist/Verification/Ryubing-Switch-Save-Restored.png)

运行 Ryubing 时发起的复制在打包版被拦下，原计数仍为 1。自动测试还覆盖非同一 Title ID 的账户条目、Eden 新旧路径并存、恢复时保留目标模拟器的元数据和 Ryubing 存档锁。 [Swift 回归测试](HandheldStudioTests/SwitchSaveTransferTests.swift)

## 单人与本地联机之间复制

用同一个原创样本初始化单人存档，再从游戏库打开 Eden 或 Ryubing 本地无线房间，以同一款样本创建两位玩家各自的账户存档。退出房间和游戏窗口。单人账户启动两次后计数为 2，联机玩家 1 首次启动后为 1。

1. 从游戏卡片打开「迁移 Switch 游戏内存档」，核对 `0100000012AB3000`，将单人账户进度复制给「联机玩家 1」。界面应显示备份，备份保存联机玩家 1 的旧计数 1。
2. 重新进入同一联机组合。玩家 1 读取计数 2 后提交计数 3。退出房间和两个窗口。
3. 把「联机玩家 1」的进度复制回单人账户。单人重开应读到计数 3 并写入计数 4。检查玩家 2 的已提交存档仍与复制前一致。
4. 选择第一步生成的联机备份。确认恢复目标是原来的联机玩家 1，即使两位玩家使用相同的账户名称和账号编号。

签名版 0.58.0 的 Eden 和 Ryubing 均通过单人到联机和联机带回单人的读写测试。自动回归另外覆盖还原到原联机玩家及活动房间的锁定。 [签名版日志](../dist/Verification/Switch-Wireless-Save-Studio.log) · [Ryubing 选择目标](../dist/Verification/Handheld-Switch-Wireless-Save-Ryubing-Seed.png) · [Eden 读回带回的存档](../dist/Verification/Eden-Switch-Wireless-Save-Adopted-Guest.png) · [Switch 存档回归](HandheldStudioTests/SwitchSaveTransferTests.swift)
