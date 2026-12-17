# 单人游玩验收和暂缓事项

当前优先验收 Apple 芯片 Mac 上的 GB、GBC、GBA、DS 和 3DS 单人模式。每个正式版本的验收包括从游戏库导入、启动到可操作场景、按键或触控、画面与声音、游戏内存档及重开读回、即时存读档，以及适用的作弊码和单人模式。签名版 0.85.0 的本机复测使用 Apple M2 Max 和 macOS 27.2.1。 [完整发行版本清单](Compatibility.md)

## 本轮优先的 25 个正式版本

| 平台 | 正式版本 | 常用备份 | 逐款本机验收 |
| --- | --- | --- | --- |
| Game Boy | 红、绿、蓝、皮卡丘（黄版） | `.gb` | 0／4 |
| Game Boy Color | 金、银、水晶 | `.gbc` | 0／3 |
| Game Boy Advance | 红宝石、蓝宝石、绿宝石、火红、叶绿 | `.gba` | 0／5 |
| Nintendo DS | 钻石、珍珠、白金、心金、魂银、黑、白、黑 2、白 2 | `.nds` | 0／9 |
| Nintendo 3DS | X、Y、欧米伽红宝石、阿尔法蓝宝石 | 已解密的 `.3ds`、`.cci`、`.cxi` 或 `.cia` | 0／4 |

当前可用公开和原创样本复测各平台的单人路径。正式版验收还需要对应游戏备份，部分 DS 卡带另需原机 BIOS 和固件。第 7 世代 3DS 和 Switch 的既有验收状态继续记在完整清单。 [样本来源](FIXTURES.md) · [系统资料](README.md#平台)

## 本轮样本实测

| 平台 | 结果 |
| --- | --- |
| GB | Libbet 验证启动、画面、声音、按键和即时读档。原创样本验证 8 KiB 卡带存档可在关闭后读取。 |
| GBC | Conway’s Conquerors 验证启动、画面、声音和按键。更改后的语言设置写入卡带存档，关闭后重开仍然生效。 |
| GBA | Varooom 3D 验证启动、画面、声音、按键和即时读档。原创样本验证五种卡带配置的 Flash 存读档，其中三种验证了卡带时钟。 |
| DS | Quina 在 App 内完成启动、双屏触控、即时存档和完全退出后恢复。启动测试收到了音频帧。原创样本验证九种卡带配置的 Flash 存读档，以及合成卡带的安全启动。 |
| 3DS | 2048 在 App 内完成启动、方向键操作、即时存档和完全退出后恢复。另用原创卡带验证软件渲染和 Vulkan 3× 可接续同一份游戏内存档。公开和原创样本通过 `.3ds`、`.cci`、`.cxi`、`.cia`、`.zcia` 和 `.3dsx` 的启动检查。 |

GB、GBC 和 GBA 的输入与存读档测试直接使用签名 App 内的核心。 [复测记录](dist/Verification/Single-Player-0.85.log) · [DS 恢复画面](dist/Verification/Single-Player-DS-Quina.png) · [3DS 恢复画面](dist/Verification/Single-Player-3DS-2048.png)

3DS 的软件渲染和 Vulkan 3× 均为原创 512 Hz 测试音输出了相同的立体声 PCM。软件渲染下也捕获了 PocketFarm 操作时的音频，以及 libcwav 在 CSND 和 NDSP 下由按键触发的音效。宝可梦正式版的音乐和音效仍待逐款实测。 [3DS 音频实测](dist/Verification/3DS-Audio-NDSP-0.85.log) · [测试音](dist/Verification/3DS-Audio-NDSP-0.85.wav)

金手指已用签名 App 内的五类平台核心与原创诊断卡带复测。GB／GBC 通过 GameShark 和 Game Genie，GBA 通过 CodeBreaker 和 GameShark，DS 通过 Action Replay，3DS 在软件渲染和 Vulkan 3× 下均通过 Gateway。25 款宝可梦各自的作弊码仍待按地区和修订版实测。 [金手指复测记录](dist/Verification/Single-Player-0.85.log)

## 持续运行复测

Apple M2 Max 上用与本地 0.86.1 相同的签名核心复测了 8 款公开游戏。Libbet、Conway’s Conquerors、Varooom 3D 和 Anguna 以实时速率各运行了 90 秒。Quina、DS 版 2048、3DS 版 2048 和 3DS《扫雷》各覆盖约 90 秒模拟时间，其中《扫雷》的完整测试使用 Vulkan 3×。本轮指标记录内核运行和出帧，宝可梦正式版仍待实测。

3DS《扫雷》在软件渲染下操作时速度降至约 16 FPS，期间持续出帧。用相同输入切换到 Vulkan 3× 后完成了测试，早期一次测试出现约 283 毫秒的处理尖峰。后续使用 Vulkan 2× 跑完了同一组 5,400 帧，核心单帧最高耗时约 14.1 毫秒。0.86.3 在支持 Vulkan 的环境里为识别到的这款《扫雷》默认选用 2×。右键游戏卡片，仍可通过「内置 3D 分辨率」手动设置。软件渲染的性能问题仍待修复。

- GBA《Double Maze》v1.2.0 以实时速率游玩 90 秒，输出 5,376 帧和非静音音频，核心单帧最高耗时 4.44 毫秒。另一次复测完成第一关，重开后选关画面保留通关标记。 [作者发行页](https://github.com/griches/double-maze-gba/releases/tag/v1.2.0)
- 《Snake for 3DS》v1.3 在软件渲染和 Vulkan 2× 各推进 90 秒模拟时间，转向后持续更新画面。两种模式各输出 5,400 帧，核心单帧最高耗时分别为 11.95 和 2.82 毫秒。 [作者发行页](https://github.com/Zachary-Rude/Snake-for-3DS/releases/tag/v1.3)

## 暂缓和待实测

| 项目 | 后续验收 |
| --- | --- |
| 交换与对战 | GB／GBC 联机线与时空胶囊、GBA 无线交换和对战、DS 红外和本地无线、3DS 和 Switch 游戏内通信 |
| 跨世代迁移 | GBA 到 DS 的伙伴公园、DS 下载游玩和跨世代传送、迁移后两边存档的退出重读 |
| 联网和礼物 | DS 社区 WFC、在线交换、神秘礼物与对应游戏内提示 |
| 配件与双人玩法 | Pokéwalker 配对、e-Reader+ 活动、实体麦克风和相机在对应作品中的使用，以及《Let’s Go》的双 Joy-Con 协同投球 |
| 单人功能 | 宝可梦正式版的地图和战斗画面、背景音乐与音效、游戏内和即时存档、地区与修订版对应的作弊码，以及适用的快进和回溯 |
| 单人特殊场景 | 昼夜事件、3DS 体感与扫码，以及指定场景的即时读档 |

已通过的模拟器、样本和配件测试保留在完整验收清单。各项以对应正式场景的证据作为验收依据。 [完整证据](Compatibility.md#当前证据)

## 项目及验证空间

2026 年 12 月 17 日清理后，整个项目及验证产物的磁盘占用从约 72.9 GB 降至 30.62 GB，低于 40 GB 上限约 9.38 GB。签名 App 本体约 1.24 GB。移除了旧测试 App、重复编译缓存和闲置的项目测试虚拟机。本轮验证产物均在项目目录内。

用 `du -sk .` 复查整个项目。40 GB 按十进制计算，对应 39,062,500 KiB。 [复测记录](dist/Verification/Single-Player-0.85.log)
