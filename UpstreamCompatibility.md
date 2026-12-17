# 3DS 和 Switch 零售版的公开记录

查阅日期为 2026-12-16。本文覆盖截图里的 8 个原版 3DS 发行版本和 10 个原版 Switch 发行版本。Title ID 用于核对上游所指的游戏本体。截图里的《传说 Z-A》按初代 Switch 发行版计算。Handheld Studio 的实测状态见 [39 款验收清单](Compatibility.md) 和 [本机样本测试](ModernPlatforms.md)。

## Nintendo 3DS

Azahar 官方兼容性数据中，这 8 个 Title ID 的评级均为 **Great（1）**，表示可能有轻微图形或声音问题。上游按 OpenGL、Vulkan 的报告维护评级。软件渲染、具体 macOS 版本、主机和内核构建仍需各自验证。 [官方评级说明](https://github.com/azahar-emu/compatibility-list/blob/master/CONTRIBUTING.md#compatibility-rating) · [查阅时的官方数据快照](https://github.com/azahar-emu/compatibility-list/blob/6ec40d712a15a995bd9cbd36cf101e0c848feb85/compatibility_list.json)

| 游戏 | Title ID | 上游记录与环境 |
|---|---|---|
| 宝可梦 X | 0004000000055D00 | 2025-08-01 更新为 Great。2026-12-14 有用户在 M5 MacBook Air、macOS 27.0.1、Azahar 2127.1.1 等构建报告 Vulkan 启动黑屏、OpenGL 崩溃、软件渲染速度很慢。该用户表示 2123.4 运行流畅。 [评级提交](https://github.com/azahar-emu/compatibility-list/commit/d0f2f2f1e498add5bfb54d6e8feafccb8c2826a9) · [Mac 报告 #3003](https://github.com/azahar-emu/azahar/issues/3003) |
| 宝可梦 Y | 0004000000055E00 | Windows 10 Pro、Azahar 2122.1、OpenGL 的已收录报告完成流程。长时间运行后进入战斗和切换场景会变慢。 [报告 #79](https://github.com/azahar-emu/compatibility-list/issues/79) |
| 宝可梦 欧米伽红宝石 | 000400000011C400 | Windows 11、Azahar 2126.0、OpenGL 的已收录报告记录过战斗动作短暂延迟。报告中的启动黑屏发生于修改游戏数据后。2026-11-05 更新评级。 [评级提交](https://github.com/azahar-emu/compatibility-list/commit/821ef3be6209f334869024771ac2e1be783dcd39) · [报告 #178](https://github.com/azahar-emu/compatibility-list/issues/178) |
| 宝可梦 阿尔法蓝宝石 | 000400000011C500 | 2026-11-05 与红宝石同批更新为 Great。该提交未附蓝宝石的独立操作系统与构建信息。 [评级提交](https://github.com/azahar-emu/compatibility-list/commit/821ef3be6209f334869024771ac2e1be783dcd39) |
| 精灵宝可梦 太阳 | 0004000000164800 | Windows 10、Azahar 2121.1、OpenGL 的报告已收录。 [报告 #65](https://github.com/azahar-emu/compatibility-list/issues/65) |
| 精灵宝可梦 月亮 | 0004000000175E00 | 2025-08-01 更新为 Great。Windows 10 Pro、Azahar 2121.2 至 2122.1、OpenGL 的独立报告记录了部分斜面纹理异常。 [评级提交](https://github.com/azahar-emu/compatibility-list/commit/2f48cb7e32a4032abf61d4d6567e20f4dda30232) · [报告 #67](https://github.com/azahar-emu/compatibility-list/issues/67) |
| 精灵宝可梦 究极之日 | 00040000001B5000 | Windows 10 Pro、Azahar 2122.1、OpenGL 的已收录报告完成流程，有少量纹理问题。另有用户在 Windows 10、2125.1.2 和 2126.0 使用 OpenGL 运行游戏 1.2 时报告启动崩溃。 [报告 #70](https://github.com/azahar-emu/compatibility-list/issues/70) · [回归报告 #2179](https://github.com/azahar-emu/azahar/issues/2179) |
| 精灵宝可梦 究极之月 | 00040000001B5100 | 2025-08-01 更新为 Great。Android 13 单用户报告在开发构建 8a4f2cb 上遇到 Vulkan 3D 场景黑屏和停帧。另有 Apple M1、macOS Sequoia 15.6 用户报告 Azahar 2122.1 在户外读即时存档后上屏颜色异常。 [评级提交](https://github.com/azahar-emu/compatibility-list/commit/cb970c850c6953ea55789bed3be2f14e5d1501e1) · [Android 报告 #3000](https://github.com/azahar-emu/azahar/issues/3000) · [户外读档报告 #1293](https://github.com/azahar-emu/azahar/issues/1293) |

Handheld Studio 提供官方 2126.2 作为单独的启动选项。2126.2 修复了影响 2123.4 的安全问题。上述《宝可梦 X》报告中运行流畅的版本是 2123.4。2126.2 在这台 M2 Max 已通过公开 3D 样本的 Vulkan 测试，《宝可梦 X》仍待零售备份验证。 [官方安全公告](https://github.com/azahar-emu/azahar/security/advisories/GHSA-h74v-5mw8-qg8r) · [Mac 报告 #3003](https://github.com/azahar-emu/azahar/issues/3003) · [Vulkan 样本](dist/Verification/Azahar-2126-PICA.png)

## Nintendo Switch

Eden 的项目说明中，按游戏维护的支持清单仍待发布。Eden 0.2.1 的发行说明将 macOS 构建标为实验性，并提示可能出现图形问题与崩溃。Ryubing 文档和重建的 2024 年 Ryujinx 档案提供其他模拟器上曾检查过的环节。该档案的 Ingame 表示能进入游戏且存在兼容性问题，记录未统一说明主机平台和模拟器构建。 [Eden 项目说明](https://github.com/eden-emulator/mirror#compatibility) · [Eden 0.2.1 发行说明](https://git.eden-emu.dev/eden-emu/eden/releases/tag/v0.2.1#macos) · [Ryujinx 历史评级定义](https://github.com/ryujinx-mirror/ryujinx-games-list#ryujinx-game-compatibility-list)

| 游戏 | Title ID | 上游记录与环境 |
|---|---|---|
| 精灵宝可梦 Let's Go！皮卡丘 | 010003F003A34000 | Eden 未合并的控制器提案覆盖 Let's Go 系列，涉及掌机模式和单只 Joy-Con。Ryujinx 历史档案将皮卡丘版标为 Ingame，记录含崩溃标记。 [Eden 提案 #4808](https://git.eden-emu.dev/eden-emu/eden/pulls/4808) · [Ryujinx 历史档案 #327](https://gist.github.com/ezhevita/b41ed3bf64d0cc01269cab036e884f3d?permalink_comment_id=5217248) |
| 精灵宝可梦 Let's Go！伊布 | 0100187003A36000 | Eden 未合并提案在 Windows 的 Yoga 和 ROG Ally 上用伊布版的抚摸操作复现触屏拖动问题。Ryujinx 历史档案另列为 Ingame。 [Eden 提案 #4954](https://git.eden-emu.dev/eden-emu/eden/pulls/4954) · [Ryujinx 历史档案 #115](https://gist.github.com/ezhevita/b41ed3bf64d0cc01269cab036e884f3d?permalink_comment_id=5217248) |
| 宝可梦 剑 | 0100ABF008968000 | 2026-04 有一条 Apple M4 上使用 Eden 0.2.0 的社区报告标为可玩，另有一名用户同意。该报告未记录存读档和完整通关。Ryujinx 历史档案列为 Ingame，并有死锁和崩溃标记。 [EmuRank 社区报告](https://emurank.com/en/games/pokemon-sword-nintendo-switch/reports/dce25739-2347-4cca-8f80-2f8c3ad52fa0) · [Ryujinx 历史档案 #232](https://gist.github.com/ezhevita/b41ed3bf64d0cc01269cab036e884f3d?permalink_comment_id=5217248) |
| 宝可梦 盾 | 01008DB008C2C000 | Ryujinx 历史档案列为 Ingame，并有死锁和崩溃标记。查阅的 Eden Mac 构建资料缺少该作运行记录。 [Ryujinx 历史档案 #4035](https://gist.github.com/ezhevita/b41ed3bf64d0cc01269cab036e884f3d?permalink_comment_id=5217248) |
| 宝可梦 晶灿钻石 | 0100000011D90000 | Eden 0.2.1 Android 有基于该作的改版画面闪烁报告。原版在 Ryujinx 历史档案中列为 Ingame，带图形问题标记。 [Eden 改版报告 #4758](https://git.eden-emu.dev/eden-emu/eden/issues/4758) · [Ryujinx 历史档案 #3776](https://gist.github.com/ezhevita/b41ed3bf64d0cc01269cab036e884f3d?permalink_comment_id=5217248) |
| 宝可梦 明亮珍珠 | 010018E011D92000 | Ryubing 文档有该作的本地联机操作页面。文档未给出单机验收所用的系统和构建，查阅的 Eden Mac 构建资料也缺少该作运行记录。 [Ryubing 本地联机文档](https://github.com/Ryubing/docs/blob/main/docs/guides/ldn-guide.md#pokémon-brilliant-diamond-and-shining-pearl) |
| 宝可梦传说 阿尔宙斯 | 01001F5010DFA000 | Ryujinx 历史档案列为 Ingame，带图形问题和需更新标记。Ryubing 文档另列载入崩溃和模型不完整等排查项。查阅的 Eden Mac 构建资料缺少该作运行记录。 [Ryujinx 历史档案 #3817](https://gist.github.com/ezhevita/b41ed3bf64d0cc01269cab036e884f3d?permalink_comment_id=5217248) · [Ryubing 文档](https://github.com/Ryubing/docs/blob/main/docs/info/faq-%26-troubleshooting.md#pokémon-legends-arceus) |
| 宝可梦 朱 | 0100A3D008C5C000 | Eden 0.0.3 Windows 10 的 Radeon RX 580 Vulkan 报告记录了角色创建画面异常。Eden 0.0.4 记录后续图形改进，0.2.0 发行说明仍为遇到图形问题的 Windows 用户列出 MSVC 构建。 [旧版报告 #2630](https://git.eden-emu.dev/eden-emu/eden/issues/2630) · [0.0.4](https://git.eden-emu.dev/eden-emu/eden/releases/tag/v0.0.4) · [0.2.0](https://git.eden-emu.dev/eden-emu/eden/releases/tag/v0.2.0) |
| 宝可梦 紫 | 01008F6008C5E000 | 与《朱》一起列入 Eden 0.0.4 图形改进。另有尚未合并的 Adreno 提案。Ryujinx 历史档案的 Ingame 条目中带有 macOS 问题标记。 [Eden 0.0.4](https://git.eden-emu.dev/eden-emu/eden/releases/tag/v0.0.4) · [Adreno 提案 #4605](https://git.eden-emu.dev/eden-emu/eden/pulls/4605) · [Ryujinx 历史档案 #4217](https://gist.github.com/ezhevita/b41ed3bf64d0cc01269cab036e884f3d?permalink_comment_id=5217248) |
| 宝可梦传说 Z-A | 0100F43008C44000 | Eden 0.0.4 记录了图形改进。2026-11 的 Windows AMD Vulkan 用户报告仍出现建筑和物件缺失，对比的 NVIDIA 环境没有复现。 [Eden 0.0.4](https://git.eden-emu.dev/eden-emu/eden/releases/tag/v0.0.4) · [Windows 报告 #4817](https://git.eden-emu.dev/eden-emu/eden/issues/4817) · [Switch 发行规格](https://www.pokemon.co.jp/ex/legends_z-a/sc/lineup/250722_01/) |

任天堂提供《Let's Go！皮卡丘／伊布》共用的 Switch eShop 体验版，覆盖常磐森林、捕捉及训练家战斗。体验版需要任天堂账号领取，适用于已自备体验版的功能测试。两个零售发行版本各自需要实测。 [任天堂体验版说明](https://www.nintendo.com/jp/topics/article/5d458589-2a9d-11e9-b104-0a6d14145cb1)
