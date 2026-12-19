# Handheld Studio

Handheld Studio 是 Apple 芯片 Mac 上的本地掌机模拟器。下载包内置 Game Boy、Game Boy Color、Game Boy Advance、Nintendo DS 和 Nintendo 3DS 单人游玩的核心，主程序要求 macOS 14 或更新版本。

## 下载和开始玩

1. 在 Releases 下载 `Handheld-Studio-macOS-arm64.zip`，解压并把 `Handheld Studio.app` 拖到「应用程序」。
2. 打开 App，把自己的一个游戏文件从访达拖到游戏库。导入成功后会自动启动。一次导入多个游戏时，点击想玩的卡片。
3. 首次打开时，空游戏库会显示支持的文件和常用按键。也可以点「导入测试游戏」试跑随包样本。

[GitHub Releases](https://github.com/rongqsun94/handheld-studio/releases) · [用户手册](USER_GUIDE.md) · [测试资源](FIXTURES.md) · [单人验收进度](SinglePlayerAcceptance.md)

部分 DS 和 3DS 游戏需要自己的系统资料或兼容的备份格式。Switch 和需要独立模拟器的高级模式通过外部引擎设置开启。下文也记录了完整本地开发版的功能和复测，部分历史验证产物留在本地 `dist/Verification`。

Handheld Studio 的自有代码使用 GNU GPLv3。随包的内核、第三方组件和试玩样本各自使用原许可。 [项目许可证](LICENSE) · [发行组件与对应源码](Resources/Release%20Components.md)

## iPadOS 开发版

在 Apple 芯片 Mac 上安装 Xcode 和 CMake，打开 [HandheldStudio-iPad.xcodeproj](HandheldStudio-iPad.xcodeproj)，选择 `HandheldStudio-iPad` 方案，再选择 iPad 模拟器或已签名配对的 iPad 运行。最低系统版本为 iPadOS 17。首次构建会获取固定版本的模拟核心源码，将 mGBA 和 melonDS 直接打包进 App。

iPad 版支持 GB、GBC、GBA 和 DS。可从「文件」导入，也可用同一局域网里的浏览器批量上传。游戏导入后会按平台出现在游戏库。 [iPad 操作手册](USER_GUIDE.md#ipad-版) · [核心构建脚本](Scripts/build-ipad-cores.sh)

## 操作

| 功能 | 操作 |
| --- | --- |
| 找游戏 | 游戏库支持按平台、作品名或文件名搜索。能匹配目录标识的宝可梦文件会显示对应中文作品名。点击卡片启动，右键可以在 Finder 定位原文件。 |
| ZIP 导入 | 拖入 ZIP 或按 ⌘O 选择文件。支持未加密的 ZIP 和 ZIP64，可一次导入包内多层文件夹中的游戏，包括 3DS `.cia` 和 `.zcia` 本体与试玩版。再次导入内容和格式相同的游戏时，沿用已有的 ZIP 导入条目和存档。 |
| Switch 分卷 | 拖入含编号文件的 `.xci` 或 `.nsp` 文件夹，也可选同一组的任意一个分卷。工作台按编号合并、检查容器并复制进本机游戏目录。 |
| Switch 压缩备份 | 拖入 `.nsz`、`.xcz` 或包含它们的 ZIP。工作台在本地还原为 `.nsp` 或 `.xci`，保留原始文件。请为游戏副本预留磁盘空间。 [复测步骤](Tests/switch-card-images.md#压缩备份) |
| 卡带补丁 | 右键 GB、GBC、GBA 或 DS 游戏，选择「应用卡带补丁」。支持 IPS、IPS32、UPS、BPS 与 xdelta，可核对补丁作者提供的底本校验值。补丁版拥有独立存档，右键可查看补丁信息。 |
| Game Boy 主机模式 | 选中或右键 GB／GBC 游戏，选择「Game Boy 主机模式」。支持强化显示的卡带可选择 Super Game Boy，并可隐藏边框保留卡带配色。设置下次单人启动生效。 |
| 键盘 | 方向键，A/B/X/Y 对应 X/Z/A/S，肩键 Q/W，开始 Return，选择右 Shift。 |
| 手柄 | 支持 macOS 游戏手柄。右扳机临时快进，左扳机回溯。3DS 支持摇杆输入。 |
| 快进与回溯 | 工具栏可以选 1×、2×、4×。按住 Tab 临时快进，按住 Delete 回溯，也可点击回溯按钮退一步。 |
| 存档 | 游戏内存档独立保存。GB、GBC、GBA、DS 和使用修补版 Azahar 的 3DS 有三个带截图的即时存档栏位。0.64.0 降低了内置 3DS 即时读档的内存峰值。多个内核构建之间应优先交换游戏内存档。 [3DS 验证报告](dist/Verification/3DS-Streaming-States.log) |
| GB／GBC 卡带时钟 | 带 MBC3 时钟的卡带可导入附带 44 或 48 字节时钟的 `.sav`。在「更多」选择「导出游戏内存档和时钟」可生成带 48 字节时钟的文件，原有导出操作仍提供原始存档。 [时钟与存档复测](dist/Verification/Game-Boy-MBC3-Battery.log) |
| DS 存档导入 | 启动对应游戏，选择「更多 → 导入游戏内存档」。接受原始 `.sav`、DeSmuME `.dsv` 和 NO$GBA `.sav` 的未压缩及 RLE 格式。导入会重启游戏，将原来的进度备份为 `Before import.sav`。 |
| GBA 存档和卡带时钟 | 在单人游戏中选择「更多 → 导入游戏内存档」。支持桌面版 mGBA 的 128 KiB Flash 存档。使用 128 KiB Flash 和实时时钟的卡带会分别在单人和联机档保存时钟。用「采用联机存档」可把两位玩家各自的时钟带回单人。采用 DS 双卡进度时也会保留已有时钟数据。 |
| 3DS 文件检查 | 右键游戏选择「检查 3DS 游戏文件」。可查看 Title ID、产品编号、包版本及 Z3DS 压缩状态。 |
| 3DS 压缩备份 | 可直接导入压缩自制程序 `.z3dsx` 和压缩卡带 `.zcci`、`.zcxi`、`.z3ds`。用「切换压缩或原始备份」核对同一游戏并切换格式。游戏内存档可以沿用，内置播放器也能从「即时存档」读取另一种格式的栏位。 [复测步骤](Tests/3ds-compression.md) |
| DS 时钟 | 内置 Nintendo DS 默认跟随 Mac 本地时间。右键游戏，在「DS 时钟（下次启动）」中可改为随模拟运行。输入录制和回放期间按起始档里的时钟推进。 [复测步骤](Tests/ds-host-clock.md) |
| DS 系统语言 | 右键 DS 游戏，选择「DS 系统语言（下次启动）」。默认跟随固件，可为单款游戏选择日语等语言。内置双窗分别使用两款游戏的设置。 [复测步骤](Tests/ds-firmware-language.md) |
| 3DS 时钟 | 内置 3DS 的默认时钟跟随 Mac 本地时间。暂停后恢复、快进或读取即时存档时，游戏内时间继续以 Mac 为准。 [公开样本复测](Tests/azahar-vulkan-native.md#主机日期和时间复测) |
| 3DS 存档迁移 | 退出 3DS 游戏和 Azahar 后，右键游戏选择「迁移 3DS 游戏内存档」。可直接选择内置或独立 Azahar，也可分别为来源和目标指定 SD 卡目录。已建立的联机玩家档位也可选择。目标原有存档会自动备份。 |
| 3DS 相机 | 使用内置播放打开 3DS 游戏，点击「相机」选择本地图片扫码，或开启 Mac 相机传送实时画面。 |
| 3DS 体感 | 从内置播放器打开「3DS 体感」，拖动瞄准区可改变方向，松开后停止转动。「倒置主机」可在关掉面板后继续使用，点「回正」恢复正向。 [验收与样本](Tests/azahar-motion.md) |
| 3DS 立体显示 | 使用内置播放打开 3DS 游戏，点「立体 3D」，可选红青 3D 或左右双幅，并调节原机立体深度。两种模式都可继续点按下屏。 |
| 内置 3DS 分辨率 | 右键 3DS 游戏，从「内置 3D 分辨率」选原始、Vulkan 2× 或 Vulkan 3×。设置按游戏保存，下次使用内置播放器启动时生效。可以用随包的 `3DS Stereo Demo` 试用。 |
| 3DS 材质包 | 右键有 Title ID 的 3DS 游戏，选择「管理 3DS 材质包」导入解压后的文件夹。可以更换、停用或移除。启用材质包时，以「原始」分辨率启动会自动使用 Vulkan 1×。 |
| 3DS Vulkan 分辨率 | 右键有 Title ID 的 3DS 卡带，选「用 Azahar Vulkan 启动」，再选原始、2×、3× 或 4×。倍率写入独立 Azahar 的这款游戏设置，继续使用所选 Azahar 的游戏内存档。 |
| 截图与显示 | 可导出 PNG。内置原像素、平滑缩放和 LCD 滤镜。DS 和 3DS 可切换上下屏、左右屏或放大主屏，鼠标点下屏。 |
| DS 3D 分辨率 | 右键 DS 游戏卡片，从「3D 分辨率」选择原始、2×、3× 或 4×，下次单人启动生效。随包的 `DS 3D Resolution Demo` 可从「文件 → 导入测试游戏」试用。 |
| 录像 | 应用内游戏的「更多 → 录制游戏」导出 MP4。选择保存位置后开始录制，点「停止录制」保存。双屏会一起录制。暂停、快进和回溯期间跳过录制。 |
| GIF 动图 | 应用内游戏的「更多 → 录制 GIF」可录制最长 15 秒的循环动图。可以点「停止 GIF」提前保存。DS 和 3DS 会录下两块屏幕。 |
| 输入录制与回放 | GB、GBC、GBA 和 DS 单人游戏的「输入回放」菜单可录制或打开 `.hhreplay`。点「停止并保存回放」导出。播放结束后点「返回原进度」。 |
| 逐帧 | 上述四个平台暂停后可点「前进一帧」或按 ⌘→，录制和回放时也可用。 |
| 作弊码 | GB、GBC、GBA、DS 和内置 3DS 的「更多 → 作弊码」支持多行录入、单条启用、编辑和删除。3DS 支持导入 Azahar 的 `.txt`，条目默认停用，按游戏和更新版本分别保存。 |
| 帧率 | 播放窗口的「更多」菜单里可打开帧率显示。 |
| DS 双卡 | 点 DS 游戏卡片上的卡槽图标，选择游戏库里已有存档的 GBA 游戏，即可建立两份工作存档。完成迁移并退出后，右键选择「管理双卡迁移存档」来成对采用或切换进度。也可手动选 `.gba` 和可选的存档文件运行并导出 GBA 副本。 |
| DS 麦克风 | 在播放窗口的「DS 麦克风」菜单选择「开启 Mac 实时麦克风」，经系统授权后把当前输入设备的声音送给游戏。也可按住 M 或手柄左摇杆键模拟吹气，或选择音频文件并送入其前 10 秒。选定文件后，这两个快捷键会从头输入所选音频。 |
| DS 解释器 | 右键单款 DS 游戏，勾选「用解释器启动（关闭 JIT）」。重开时生效，选择保存在该游戏的条目里。 |
| GB／GBC、GBA 联机线 | 右键游戏，选择对应的「联机线」菜单。在同一台 Mac 上并排运行两款游戏，使用两套键盘按键或两只手柄。 |
| 采用联机存档 | 两位玩家在游戏内保存并退出后，从原玩家 1 的游戏卡片重开同一组联机设置。点「采用联机存档」可把一位或两位玩家的进度带回单人。Game Boy／Game Boy Color 的 MBC3 时钟随对应进度保存。同一条目开双人时须选定一位玩家。可在同一窗口恢复采用前的进度。 |
| GBA 无线适配器 | 右键 GBA 游戏，选「GBA 联机线」，在双人设置里选「无线适配器」。两位玩家在同一台 Mac 上进入各自游戏的无线通信功能。 |
| GBA e-Reader | 导入读卡器卡带备份后，右键 GBA 游戏选择「连接 e-Reader」。播放时点击「添加点码」，可排入单条 RAW、BIN 或特定尺寸的单色 BMP。 |
| GBC 红外联机 | 在 GB／GBC 联机设置中为两位玩家选择 GBC 游戏，再选「仅红外」。两位玩家可以分别在游戏里进入相应的红外通信功能。 |
| Game Boy 打印机 | 右键 GB／GBC 游戏，选择「连接 Game Boy 打印机并启动」。在游戏里执行打印，然后用「查看打印内容」预览和保存 PNG。 |
| DS 本地无线 | 右键 DS 游戏，选择「DS 本地无线联机」打开官方 melonDS。然后从 System → Multiplayer → Launch new instance 打开第二个窗口。 |
| DSi 增强模式 | 选中含 DSi 程序的 DS 卡带，打开「DSi 模式…」。可以沿用首次启动时的 DS 存档，在独立窗口配置相机和麦克风，再把 DSi 进度带回内置 DS。 |
| DS 下载游玩 | 在目标游戏的卡片打开「DS 下载游玩」，选择来源卡带。一个窗口打开主机游戏，另一个窗口保留来源卡带并启动 DS 系统菜单。两边结束后可成对采用会话存档，也可成对切回采用前的进度。 |
| DS 卡带红外 | 右键 DS 游戏，选择「DS 卡带红外联机」。可继续当前联机进度、从两份当前单人档新建，或恢复较早的联机进度。退出两个窗口后也可采用联机存档继续单人。 |
| Pokéwalker | 右键《心金》或《魂银》，选择「连接 Pokéwalker」。第一次选择自备的 48 KiB 固件和 64 KiB EEPROM。计步器画面、三个按键和「模拟步行」会显示在游戏右侧。 |
| 3DS 本地无线 | 右键 3DS 游戏，选择「3DS 本地无线联机」。解密的卡带和 CIA、ZCIA 本体均可使用。两个 Azahar 窗口各自读取存档，默认沿用对应单人游戏的更新。 |
| Switch 本地无线 | 右键 Switch 游戏，选择「Switch 本地无线联机」。两个 Eden 窗口各用自己的配置和存档，可以沿用游戏库里保存的 Eden 更新和 DLC 选择。 |
| Ryubing 本地无线 | 右键 Switch 游戏，选择「Ryubing 本地无线联机」。两扇窗口自动接入 Mac 本机房间，可沿用单人 Ryubing 中选好的更新和 DLC。 |
| Switch 体感 | 右键 Switch 游戏，在「Eden 启动体感」记住掌机、单 Joy-Con、同屏双 Joy-Con 或虚拟 Poké Ball Plus。只用一次时选择「使用 Eden 体感游玩」。 |
| Switch 模组 | 右键 Switch 游戏，选择「管理 Switch 模组」。选择 Eden 或 Ryubing，导入包含 `romfs`、`exefs` 或 `cheats` 的已解压文件夹。列表可停用或恢复模组。重启游戏后，所选模拟器重新读取模组。 |
| Switch 内部倍率 | 选中 Switch 游戏，在底部或右键菜单选择「内部倍率」。Eden 和 Ryubing 可分别记住 1×–4× 或「沿用模拟器」。从游戏库单人启动时生效。 |
| Eden 图形修复版 | 打开「Eden 应用」，勾选「为此游戏启用图形修复版」可记住选择，也可临时「用图形修复版启动」。修复版需要 Apple 芯片和 macOS 27.2 或更新版本，并沿用该游戏的内部倍率。 |
| Switch 文件检查 | 右键 `.xci`、`.nsp` 或 `.nca`，选择「检查 Switch 游戏文件」。可检查卡带分区和安装包文件表，并从所选模拟器的本地资料读取本体 Title ID。 |
| Switch 游戏更新 | 右键游戏，选择「管理 Switch 游戏更新」。可添加 NSP、XCI、NSZ 或 XCZ。选择版本并应用后重新启动游戏。压缩包通过 Title ID 核对后会还原成一份本机副本。 |
| Switch DLC | 右键游戏，选择「管理 Switch DLC」，可添加 NSP、XCI、NSZ 或 XCZ。Eden 可以加载选定的追加内容包或临时关闭全部 DLC。Ryubing 可以在同一个包内分别开关每一项 DLC。 |
| 3DS 游戏更新 | 右键可识别的 3DS 游戏本体，选择「管理 3DS 游戏更新」。可给指定 Azahar 存储安装已解密的更新 CIA 或 ZCIA、切回本体或启用备份版本。 |
| Switch 存档迁移 | 退出模拟器和联机窗口后，右键游戏选择「迁移 Switch 游戏内存档」。核对本体 Title ID，再选择单人账户或联机玩家作为来源和目标。目标的原进度会自动备份，可从来源列表还原。 |

## 平台

| 平台 | 常用文件 | 运行方式 |
| --- | --- | --- |
| Game Boy / Game Boy Color | `.gb`、`.gbc` | 应用内置 mGBA 内核 |
| Game Boy Advance | `.gba` | 应用内置 mGBA 内核 |
| Nintendo DS | `.nds` | 应用内置 melonDS DS 内核 |
| Nintendo 3DS | `.3dsx`、`.cci`、`.cxi`、`.z3dsx`、`.zcci`、`.zcxi`、`.z3ds`、`.cia`、`.zcia` 等 | 完全解密的 CIA、ZCIA 本体和试玩版可由内置 Azahar 安装并启动。卡带备份还可用独立 Azahar 或 2126.2 启动。 |
| Nintendo Switch | `.nro`、`.xci`、`.nsp`、`.xcz`、`.nsz` 等 | 游戏库默认使用 Eden，可为某款游戏选择 Ryubing。侧栏的「Switch 系统资料」显示所选模拟器的密钥文件和固件目录状态。 |

带加密安全区的 DS 游戏需要实体主机的原生 BIOS 和 DS 模式固件。点击侧栏的「DS 系统资料」，选择装有 `bios7.bin`、`bios9.bin` 和固件的文件夹。文件也可放在该文件夹的 `melonDS DS` 子目录。系统会检查 BIOS 尺寸与固件格式，并为运行建立工作副本。原来放在「系统资料目录」里的文件也可以继续使用。支持内置 BIOS 的自制样本可直接启动。也可以在「DS 系统资料」勾选「仅使用内置 BIOS 和固件」，保留已导入的文件，取消勾选即可恢复原设置。遇到安全区解码失败的启动提示时，可以核对卡带备份和原机 BIOS。 [melonDS DS 系统文件说明](https://docs.libretro.com/library/melonds_ds/#bios)

「DS 系统资料 → DS 联网 DNS」可填写社区 WFC 服务提供的 IPv4 地址。下次使用内置 melonDS 单人启动时，第一组 Wi-Fi 连接会使用该地址。清空后点「保存 DNS」可恢复内核默认。不同 DNS 使用各自的固件工作副本和即时存档栏位，游戏内存档沿用同一份。任天堂的原 WFC 服务已于 2014 年停止，社区服务的游戏支持以该服务为准。 [melonDS DS 联网说明](https://docs.libretro.com/library/melonds_ds/#wi-fi) · [任天堂服务状态](https://www.nintendo.co.jp/netinfo/en_US/index.html) · [回环 DNS 复测](Tests/ds-wfc.md)

3DS 相机把本地图片送到模拟镜头。默认保留图片比例并四周留白，适合完整包含在图片里的二维码。图片可以在游戏运行时替换，源图会在结束本次游玩后清除。《太阳／月亮》《究极之日／究极之月》的二维码扫描以及《欧米伽红宝石／阿尔法蓝宝石》的超级秘密基地使用外侧相机，各游戏自行处理二维码内容。 [《太阳／月亮》扫码说明](https://www.pokemon.co.jp/ex/sun_moon/collect/160602_02.html) · [《究极之日》操作手册](https://www.nintendo.co.jp/data/software/manual/295826.pdf#page=25) · [《欧米伽红宝石》秘密基地操作手册](https://www.nintendo.com/eu/media/downloads/games_8/emanuals/nintendo_3ds_2/pok_mon_omega_ruby/ElectronicManual_Nintendo3DS_PokemonOmegaRuby_EN.pdf#page=50)

「开启 Mac 相机」经系统授权后，把默认相机的实时画面送给当前运行的 3DS 游戏。关闭面板可以继续操作，工具栏相机图标会标示开启状态。关闭相机、换成图片或退出游戏后停止传送。《X／Y》和《欧米伽红宝石／阿尔法蓝宝石》的 Pokémon-Amie 表情玩法使用内侧镜头。 [《Y》操作手册](https://www.nintendo.com/eu/media/downloads/games_8/emanuals/nintendo_3ds_2/pok_mon_y/ElectronicManual_Nintendo3DS_PokemonY_en.pdf#page=66) · [《欧米伽红宝石》操作手册](https://csassets.nintendo.com/noaext/image/private/t_KA_PDF/manual-3DS-pokemon-omega-ruby-version-en?_a=DATC1RAAZAA0#page=36)

3DS 内置播放默认使用 2D。红青模式配红青眼镜，左右双幅保留两眼的完整上屏画面。深度滑块对应原机的 3D 滑杆，场景是否出现视差由游戏决定。可从「文件 → 导入测试游戏」打开随包的 `3DS Stereo Demo` 试用。《X／Y》和《欧米伽红宝石／阿尔法蓝宝石》的部分对战与剧情支持立体显示。 [《X／Y》官方说明](https://www.nintendo.co.jp/3ds/ekjj/detail/index.html) · [《欧米伽红宝石／阿尔法蓝宝石》官方说明](https://www.nintendo.co.jp/3ds/ecrj/detail/sp/index.html) · [本机复测](Tests/azahar-stereo.md)

内置 3DS Vulkan 3× 的单眼上屏为 1200×720，并使用同一份游戏内存档。随包的软件和 Vulkan 内核可以互读即时存档，切换内置渲染方式后可以接着原进度游玩。 [内置 Vulkan 实测](Tests/azahar-vulkan-native.md)

3DS 商业标题使用 Azahar 可读取的游戏备份，Switch 商业标题使用按所选模拟器文档配置的环境。3DS 应用内播放支持手动即时存读档。开源样本读档耗时约 0.6–0.8 秒，因此持续回溯仍仅在较早的掌机平台启用。需要本地交换、跨世代迁移或联网时，应按具体游戏和内核单独验证。截图中的《传说 Z-A》走 Switch 版路径。 [GB／GBC／GBA／DS 上游记录](ClassicCompatibilitySources.md) · [3DS／Switch 上游记录](UpstreamCompatibility.md)

支持 GBA 卡槽的第 4 代宝可梦可在满足游戏内条件后使用伙伴公园迁移。先从游戏库选择已有存档的 GBA 游戏。完成游戏内迁移并保存后，退出游戏再采用两张卡带的进度。采用时应用为两款游戏一起选择新进度，并弹出虚拟 GBA 卡带。迁移前后的两套进度可以成对来回切换。 [伙伴公园官方说明](https://www.pokemon.co.jp/ex/b2w2/system/system09.html) · [双卡迁移操作与复测](Tests/slot2-paired-adoption.md)

DS 的高清设置按游戏保存，默认使用原始分辨率。Apple 芯片版的单人模式使用同一个 melonDS 内核。通常在 1× 启用 JIT，2× 至 4× 用 OpenGL 提高 3D 内部渲染分辨率，并保留 2D 图层的像素边界。高清模式和带可写存档的 GBA 卡槽使用解释器。即时存档可以在软件和 OpenGL 渲染间恢复，输入回放依照录制时的倍率和设置。联机和 Pokéwalker 会话继续使用原始分辨率。 [melonDS 显示设置](https://melonds.kuribo64.net/faq.php) · [分辨率、触控和读档复测](Tests/ds-opengl.md)

迁移 DS 进度时，从源模拟器选择对应游戏的游戏内存档。Handheld Studio 根据文件内容识别支持的格式，导出时使用原始 `.sav`。遇到其他 NO$GBA 压缩方式，可在源模拟器中另存为 Raw。 [格式说明和本机复测](Tests/ds-save-import.md)

选好的 DS 麦克风音频只在当前游玩期间可用。游戏进入录音画面后即可输入，暂停或读档会停止当前输入。实时输入也会在退出、重置、切换音频来源或开始回溯时关闭。普通和带存档的双卡模式都通过了 DS 自制诊断，打包版也从文件选择器载入了双声道 WAV，再由 DS 客体录到单声道信号。 [模拟吹气](dist/Verification/Handheld-DS-Microphone-Blow.png) · [本地音频](dist/Verification/Handheld-DS-Microphone.png) · [静音](dist/Verification/Handheld-DS-Microphone-Idle.png) · [本机复测脚本](Tests/build-ds-microphone-fixture.sh)

作弊码格式取决于平台。GB／GBC 支持 GameShark 和 Game Genie，GBA 可输入 CodeBreaker 或 8＋8 位 GameShark 代码，DS 使用 Action Replay，内置 3DS 使用 Gateway。3DS 的软件渲染与 Vulkan 读取同一游戏版本的作弊码设置。联机线和带存档的 DS 双卡模式使用各自的内核配置。关闭一条代码会停止后续执行，游戏已经写入的数值仍会保留。 [mGBA 内核说明](https://docs.libretro.com/library/mgba/) · [melonDS DS 内核说明](https://docs.libretro.com/library/melonds_ds/) · [3DS 复测](Tests/azahar-cheats.md)

录像使用各内核输出的原始画布和游戏声音。关闭游戏窗口时会保存正在录制的片段。已验证 GB、GBC、GBA、DS、3DS 的 MP4 画面，以及 GB、GBC、GBA、DS 样本的立体声音轨。 [录像示例](dist/Verification/Handheld-Recording.mp4) · [录像回归测试](Tests/HandheldStudioTests/GameplayRecorderTests.swift)

GIF 导出适用于 GB、GBC、GBA、DS 和 3DS 的内置播放。录制使用原始画布，长边最多 480 像素，采样最高每秒 20 帧，导出无声循环动图。暂停时停在当前录制位置，逐帧前进可以继续录制。 [打包版 DS 动图](dist/Verification/Handheld-DS-Gameplay.gif) · [GIF 测试](Tests/HandheldStudioTests/GameplayGIFRecorderTests.swift)

输入回放从起始即时存档重现每帧按键和 DS 下屏触控，单段最多 216,000 帧，约一小时。打开回放时需要相同的游戏文件、内核构建、系统设置及启用的作弊码。最后一帧会与录制时的画面比对。播放期间暂停游戏内存档自动写入，DS 回放使用临时的固件与虚拟 SD 卡副本。返回时恢复原来的画面、进度和运行速度。DS 双卡、联机、麦克风、快进和回溯在这一模式下不可用。 [四平台回放测试](Tests/HandheldStudioTests/InputReplayRuntimeTests.swift) · [打包版回放截图](dist/Verification/Handheld-Input-Replay.png)

两种联机线模式共用双人按键。玩家 2 用 I/K/J/L 移动，G/F 对应 A/B，1/2 对应 START/SELECT。GBA 的 L/R 用 R/T。每位玩家有独立的联机存档。首次联机可复制大小匹配的单人卡带存档，也可在开始前选择存档副本。GBA 联机核心的每位玩家存档是 128 KiB。选定同一游戏组合会续用上次的联机进度，可从「更多」菜单导出两位玩家的存档。联机用正常速度和游戏内存档。 [GBA 双人画面](dist/Verification/Handheld-GBA-Link.png) · [mGBA Splitscreen](https://docs.libretro.com/library/mgba_splitscreen/) · [SameBoy](https://docs.libretro.com/library/sameboy/)

「采用联机存档」把选中的进度分别复制到独立的单人存档目录。恢复采用前的进度后，可随时「切回联机进度」，两套进度可以各自继续游玩。该入口也适用于在同一组游戏中通过 GBC 红外或 GBA 无线适配器写下的普通卡带存档。GB／GBC 的单人时钟由 mGBA 的时钟文件推进，联机的时钟由 SameBoy 保存在各玩家的目录里。 [复测步骤](Tests/cable-save-adoption.md) · [MBC3 卡带时钟](https://gbdev.io/pandocs/MBC3.html)

GBA「无线适配器」为两个玩家各接上一只虚拟适配器，在同一台 Mac 上发现并连接。同一对游戏在线缆和无线模式之间切换时会继续使用各自的双人存档。《火红》《叶绿》《绿宝石》的原版支持无线适配器。《红宝石》《蓝宝石》使用联机线。 [任天堂《火红》《叶绿》配件说明](https://www.nintendo.co.jp/n08/bprj/wa/index.html) · [任天堂《绿宝石》说明](https://www.nintendo.co.jp/n08/bpej/index.html) · [无线适配器测试](Tests/gba-wireless-behavior.py)

e-Reader 可以单独打开，也可作为 GBA 联机的玩家 2。日版《红宝石／蓝宝石》《火红／叶绿》和《绿宝石》会在游戏库中筛选日版 Card e-Reader+，请使用对应游戏系列的卡片。添加点码并排好顺序，再在读卡器界面扫描。两张卡带的进度保存在各自的常规卡带存档。日本初版读卡器可单独扫卡。 [任天堂 Card e-Reader+ 说明](https://www.nintendo.co.jp/n08/hardware/card_e_p/index.html) · [《红宝石／蓝宝石》卡片](https://www.pokemon.co.jp/game/other/eplus-2/?inc=other) · [《火红／叶绿》卡片](https://www.pokemon.co.jp/game/other/eplus-fl/) · [《绿宝石》卡片](https://www.nintendo.co.jp/n08/bpej/card/index.html)

GB／GBC 联机由 SameBoy 运行，可以在两款 GB 或 GBC 游戏之间接通，也可以连接一款 GB 与一款 GBC 游戏。各玩家的 MBC3 时钟在联机目录里单独保存。SameBoy 和单人使用的 mGBA 各自保存原生时钟格式，单人进度种子会带入卡带存档。跨世代的宝可梦交换仍要使用游戏内的时空胶囊，等待符合条件后开放。 [《水晶》操作手册](https://pkproject.net/juegos/manual/manual-GBC-Pokemon-Cristal-EN.pdf#page=21)

选择「仅红外」会连接两台模拟 GBC 的红外端口并断开虚拟联机线。两种连接方式使用同一对游戏原有的双人存档。《金》《银》《水晶》的「神秘礼物」在达到游戏内条件后从标题菜单进入。 [任天堂《金》《银》说明](https://www.nintendo.com/jp/topics/article/76d1061e-b476-11e7-8cda-063b7ac45a6d) · [《水晶》操作手册](https://pkproject.net/juegos/manual/manual-GBC-Pokemon-Cristal-EN.pdf#page=24)

打印机模式由 SameBoy 运行，沿用大小匹配的游戏内存档，并单独保存该内核的卡带时钟。可在同一次游玩中预览收到的纸带，灰阶和游戏指定的上下留白会写入原尺寸 PNG。《皮卡丘》《金》《银》《水晶》的原版支持该配件，均可打印图鉴。 [任天堂配件回顾](https://www.nintendo.com/jp/topics/article/76d1061e-b476-11e7-8cda-063b7ac45a6d) · [《水晶》原版手册](https://pkproject.net/juegos/manual/manual-GBC-Pokemon-Cristal-EN.pdf#page=26) · [打印机测试](Tests/gb-printer-behavior.py)

「DS 卡带红外联机」为同一台 Mac 上的两个窗口提供卡带红外和本地无线，键盘操作当前窗口。配对按玩家顺序保存，每位玩家有独立进度。可用当前单人进度新建联机房间，也可恢复较早的联机进度。两扇窗口退出后，可按玩家把进度采用到单人游戏，并随时切回采用前的档位。《黑／白》的 C-Gear 先经红外配对，再使用本地无线传输。 [联机存档操作与复测](Tests/ds-local-wireless.md#联机进度与单人存档) · [任天堂开发者访谈](https://iwataasks.nintendo.com/interviews/ds/pokemon-black-white/0/2/)

「DS 本地无线联机」也可以打开官方 melonDS 1.1。独立版的 Config → Input and hotkeys 可配置按键，两位玩家使用其系统资料与存档设置。单人进度可通过 Handheld Studio 的「导出游戏内存档」复制。 [独立版联机复现](Tests/ds-local-wireless.md) · [官方 melonDS 1.1](https://github.com/melonDS-emu/melonDS/releases/tag/1.1)

「DSi 模式…」检查卡带中的 ARM9i 和 ARM7i 程序范围。独立 melonDS DSi 使用该游戏目录里的卡带运行副本、配置和进度。首次启动可复制已有的 DS 游戏内存档。要带回进度，退出独立窗口后重新打开模式面板，选择「采用 DSi 存档」。替换前的 DS 进度可在 Finder 中查找，也可在普通 DS 模式导入。随附的 DSi 模拟器面向 Apple 芯片，最低系统为 macOS 27.2。 [公开相机和存档测试](Tests/dsi-mode.md)

DSi 的 Config → Camera settings 可分别设置内侧和外侧镜头。公开自制程序可用开源 BIOS 和内置固件直接启动。实机卡带若需要原生 DSi 系统资料，可在 Config → Emu settings 的 DSi-mode 页选择自备镜像。若使用 NAND，请选工作副本。《黑／白》的实况转播器在 DSi 上可使用相机和麦克风，正式版通话需用对应卡带和系统资料验收。 [任天堂开发者访谈](https://www.nintendo.com/es-es/Iwata-pregunta/Iwata-pregunta-Pokemon-Edicion-Negra-y-Pokemon-Edicion-Blanca/Pokemon-Edicion-Negra-y-Pokemon-Edicion-Blanca/3-Mas-conexion-mas-diversion-210098.html) · [melonDS 开源 DSi 启动](https://github.com/melonDS-emu/melonDS/pull/2523)

「DS 下载游玩」使用内置双窗和独立会话存档。先在「DS 系统资料」导入原版 DS 或 DS Lite 的两个 BIOS 和可启动固件。宝可梦第 4→5 世代迁移由第 5 世代游戏在通关后的设施发起，接收端保留第 4 世代卡带并进入 DS 下载游玩。两端在游戏内保存并退出后，在同一页面选择「采用两份会话存档」。0.42.0 起，同一组游戏可在「恢复采用前的进度」和「切回迁移后进度」之间成对切换，两套进度分别保留。 [《白》官方说明书](https://csassets.nintendo.com/noaext/image/private/t_KA_PDF/DS_Pokemon_White#page=13) · [《白 2》官方说明书](https://csassets.nintendo.com/noaext/image/private/t_KA_PDF/DS_pokemon_white_2#page=7) · [开发与测试记录](Tests/ds-download-play.md)

同一对 DS 游戏有多次采用记录时，可在下载游玩窗口选择具体的「迁移记录」。如果第 4 代的当前存档来自上一段 GBA 双卡迁移，两次迁移的记录会衔接。可在第 5 代游戏的下载游玩窗口用「恢复整段迁移前的进度」或「切回整段迁移后进度」，一次切换三款游戏的存档。 [跨世代操作与复测](Tests/ds-migration-chain.md) · [两段迁移的官方说明](https://www.pokemon.co.jp/ex/b2w2/system/system09.html)

Pokéwalker 由独立的 H8 硬件模拟器运行。计步器通过本机红外通道与 DS 卡带通信，步行按钮向模拟加速度计送入数据。DS 沿用该游戏的普通存档，计步器的 EEPROM 工作副本保存在该游戏自己的配件目录。进入游戏标题菜单的 Pokéwalker 选项后，按原机手册执行配对或散步操作。 [任天堂配件手册](https://csassets.nintendo.com/noaext/image/private/t_KA_PDF/Pokewalker_Tri) · [PocketWalker 硬件模拟核心](https://github.com/h4lfheart/pocketwalker/tree/86026a0d52e36915cd3a2626b6c8041251f93a20)

3DS 双窗使用各自的 Azahar 系统配置和存档。给两个窗口设置不同的 3DS 用户名，再用 Multiplayer → Direct Connect to Room 加入 Handheld Studio 显示的房间，随后在游戏里选择本地通信。房间监听本机 127.0.0.1，关闭两个 Azahar 窗口后会自动退出。 [双窗沿用更新的实测](Tests/azahar-link-update-guest.md) · [3DS 联机复现](Tests/azahar-local-wireless.md)

Switch 双窗使用 `dist/Engines/Eden Local.app`。在两个 Eden 窗口的 Network 设置中各选一个活动网络接口，关闭飞行模式，再用不同的昵称加入 Studio 的私有房间。此联机构建面向 Apple 芯片，最低系统版本为 macOS 27.2。原版 Switchbrew 无线样本已从打包应用完成双窗口 Vulkan 渲染、发现、接入和双向收包。 [主机收包](dist/Verification/Switch-LDN-Host.png) · [客户端收包](dist/Verification/Switch-LDN-Client.png) · [各作品的本地通信入口](ModernPlatforms.md#switch-游戏内的本地通信)

Ryubing 同机联机使用随包的 1.3.3 图形前端和工作台启动的本机房间。两位玩家的配置、账号和存档各自持续保存。首次启动时会从单人 Ryubing 复制可用的密钥和固件。勾选「沿用 Ryubing 的更新和 DLC」可以在这一场联机使用单人资料中的内容选择，两个游戏窗口退出后恢复本来为各位玩家保存的选择。 [运行方法和测试](Tests/ryubing-ldn.md)

要把原来的单人进度带进 Eden 或 Ryubing 的本地房间，先用目标联机玩家在对应游戏组合中保存一次，再退出模拟器和联机房间。在「迁移 Switch 游戏内存档」中选择单人进度和目标玩家。联机结束后可用同一入口把该玩家的进度复制回单人账户。被替换的进度保留在备份列表中，恢复时会定位到原账户或原联机玩家。 [原创存档诊断](Tests/switch-save-guest.md)

Switch 体感使用 Eden。浮动面板通过本机回环发送虚拟加速度计和陀螺仪数据。关闭面板后可在侧栏重新打开，退出 Eden 会结束该次体感会话。左 Joy-Con 使用方向键一侧的按键，右 Joy-Con 使用 A／B／X／Y 一侧。可以从「文件 → 导入测试游戏」试用随包的 `Switch Motion Diagnostic`。《Let’s Go》在电视模式支持挥动 Joy-Con 投球，掌机模式通过移动主机瞄准并用 A 键投球。 [任天堂操作说明](https://pokemonletsgo.pokemon.com/en-gb/how-to-play/) · [体感复测](Tests/switch-motion.md)

「双 Joy-Con（同屏双人）」在同一个 Eden 窗口连上玩家 1 的左 Joy-Con 和玩家 2 的右 Joy-Con。两组键盘按键、瞄准、挥动和回正独立。「一起挥动」同时启动两只虚拟手柄的动作。游戏窗口保留键盘焦点，浮动面板接收鼠标。《Let’s Go》里可挥动右 Joy-Con 加入或离开同屏冒险。 [按键表与复测](Tests/switch-dual-joy-con.md) · [任天堂同屏玩法说明](https://en-americas-support.nintendo.com/app/answers/detail/a_id/42579/p/989/c/950)

「虚拟 Poké Ball Plus（电视模式）」用 WASD 操作摇杆，X 按下摇杆，Z 操作顶部键。体感面板提供鼠标瞄准、挥动和回正。随包 Eden 支持虚拟配件应用区读写，有标题编号的游戏按 Eden NAND 和游戏分别保存数据。 [Poké Ball Plus 复测](Tests/switch-poke-ball-plus.md)

Apple 芯片和 macOS 27.2 或更新版本默认使用随附的 Eden。默认、图形和本地联机三个构建均包含关窗退出、GPU 宏指令、直接触屏拖动与跨屏渲染修复。较早系统的默认入口使用官方标准包，手动指定模拟器时使用所选的应用。 [退出复测](Tests/eden-exit.md) · [图形与触控复测](Tests/eden-macro.md)

从游戏库启动的 Eden 或 Ryubing 意外退出时，工作台会显示对应游戏和进程的退出代码或系统信号。

应用数据目录是 `~/Library/Application Support/Handheld Studio/`。直接导入的游戏引用原文件，ZIP 中的游戏副本保存在 `Imported Games`，移走原压缩包后仍可启动。移除游戏库条目只移除该引用。每款应用内运行游戏的快照单独保存在数据目录。3DS 可按 Title ID 在内置内核和独立 Azahar 之间复制游戏内存档。即时存档记录游戏文件和内核指纹。 [3DS 存档用法](ModernPlatforms.md#3ds-游戏内存档)

## 设计

- **游戏库**用 SwiftUI 实现。游戏记录、平台和磁盘路径各有独立类型，`StudioCoordinator` 管理游戏启动、弹窗操作和存档迁移的执行顺序。
- **应用内播放**由 `RetroBridge` 管理核心的加载、运行和卸载。`RetroLaunch` 校验各平台启动参数，画面、音频、输入、联机与外设回调由各自的模块处理。Mac 和 iPad 共用 `RetroBridge.h` 的调用接口。声音交给 AVAudioEngine，DS 和 3DS 下屏触控按原始画布坐标换算。
- **画面呈现**在支持的设备上把帧缓冲直接交给 Metal。使用 CoreGraphics 时，Mac 和 iPad 共用后台画面准备和双屏裁切逻辑。iPad 每次准备一帧，等待期间只保留最新一帧，暂停读档和旋转时也使用已准备的画面。
- **存档**在游玩中定期写入卡带进度，退出时也会保存，写入使用原子替换。Mac 和 iPad 共用卡带存档的读取校验和四秒计时规则。系统时间变更不会延后自动存档。Mac 即时存档控制器把读写绑定到具体核心会话，播放器负责画面和音频更新。即时存档和回溯基于内核状态。回溯对较大的快照压缩，并限制内存用量。
- **输入回放**将起始内核状态、卡带存档、连续相同输入和最后一帧的哈希写入一个可校验的文件。
- **外部播放**把较新的独立模拟器作为明确的启动路径。游戏库与各模拟器的系统配置保持独立。
- **iPad 单人运行时**在同一串行队列加载核心、运行模拟帧、保存和关闭会话。界面将输入状态交给模拟队列，并接收最近一张由队列持有的画面。即时存档可记录无损画面，已有存档继续兼容。
- **Mac 应用内播放**在专用线程上加载、运行、存档并关闭核心，保持 melonDS JIT 的线程状态。普通单人启动在后台检查游戏文件并准备核心、首帧和存档预览。切换时先完成上一局的存档和关闭。游玩期间界面提交最新输入并接收最近画面，卡带自动存档、即时存读档、输入录制和回放切换在后台执行。支持的内置 3DS Vulkan 2× 和 3× 会话默认通过 Metal 共享纹理呈现。单人原速录制、DS 麦克风和 3DS 相机都由核心线程处理逐帧数据。

## 构建与测试

[快速和完整回归流程](Tests/continuous-integration.md) · [性能采样与结果复现](Tests/performance.md)

```sh
./Scripts/fetch-cores.sh
./Scripts/fetch-ryubing.sh
./Scripts/fetch-azahar-compatibility.sh
python3 Scripts/fetch-fixtures.py
./Scripts/build-melonds.sh --unified
./Scripts/build-pocketwalker.sh
./Scripts/build-azahar.sh --vulkan
./Scripts/build-azahar.sh --local-room
./Scripts/build-azahar-uds.sh
./Scripts/build-mgba-splitscreen.sh
./Scripts/build-mgba-cheats.sh
./Scripts/build-sameboy.sh
swift test --no-parallel
./Scripts/check-native-cores.sh
python3 Tests/fixture-behavior.py
python3 Tests/slot2-behavior.py
python3 Tests/gba-link-behavior.py
python3 Tests/gba-wireless-behavior.py
python3 Tests/gba-ereader-behavior.py
python3 Tests/gb-link-behavior.py
python3 Tests/gba-flash-behavior.py
python3 Tests/ds-cartridge-behavior.py
python3 Tests/ds-infrared-behavior.py
python3 Tests/ds-walker-behavior.py
python3 Tests/cheat-behavior.py
python3 Tests/azahar-local-room.py
python3 Tests/validate-pokemon-catalog.py
python3 Tests/rom-audit-behavior.py
./Scripts/check-azahar-states.sh
./Scripts/build-app.sh
```

构建产物是 `dist/Handheld Studio.app`。构建会把 `dist/Engines` 中可用的配套模拟器连同原签名装入应用。将 `.app` 单独复制到同一台 Mac 的其他目录时，工作台可以直接找到这些引擎。侧栏仍可指定自己的模拟器，工作台也会继续识别应用旁的 `Engines` 目录。首次用 Eden 运行 Switch 的 2048 测试样本时，可以在密钥提示里选择 No。随包的游戏内容仅来自作者的公开测试资源。 [移动应用复测](Tests/relocated-app.md)

构建完成后运行 `./Scripts/package-macos-release.sh`，可在 `dist/Release` 生成只包含五类内置平台、附带试玩和许可声明的发行 ZIP 及 SHA-256 校验文件。发行包使用构建目录中已准备好的 Vulkan 库与样本。 [内核和样本来源](Resources/Release%20Components.md)

DS 无线测试会从公开发行包提取 `mptest.nds` 并核对校验值。 [下载和测试命令](Tests/ds-local-wireless.md)

对本地备份目录批量识别并生成启动报告，可运行下面的命令。扫描只读取原文件。启动检查使用临时系统与存档目录。Switch 零售文件由选定的模拟器读取，CIA 包由 Azahar 安装。 [39 款识别目录](Resources/PokemonCatalog.json) · [公开样本启动报告](dist/Verification/ROM-Audit.json)

```sh
"dist/Handheld Studio.app/Contents/Helpers/HandheldAudit" --boot "/你的游戏备份目录"
```

对 `.xci` 和 `.nsp`，`switchContainer` 会报告文件列表或结构问题。加上 `--switch-keys "/你的/prod.keys"` 后，`switchGame` 可读取完整本体的 Title ID 并尝试匹配目录。Switch 启动仍由所选模拟器完成。3DS 的 `threeDS` 字段区分可执行、加密、待安装和无效输入。 [批量检查复测](Tests/game-readiness.md)

批量审计会为 GB、GBC、GBA 和 DS 卡带计算 SHA-1，并在匹配文件上显示 `catalogEvidence` 和地区。`nativeBootFiles` 汇总目录中的 SHA-1 精确匹配并成功渲染的卡带。仅卡带编号或 Title ID 匹配的启动结果在 `identityOnlyNativeBootFiles` 中计数。核对日版时可以查看文件记录的 `region`。 [批量审计复测](Tests/rom-audit-behavior.py)

DS 的批量启动检查可加 `--ds-system "/你的 DS 系统资料目录"`。报告显示各文件的状态，检查使用临时副本。缺少原机资料时报告 `nativeDSSystemFiles`，无法解码卡带启动区时报告 `invalidDSSecureArea`。

`python3 Tests/ds-encrypted-boot-behavior.py` 用原创卡带和生成的测试数据验证 DS 加密区启动、ARM9 执行及闪存写入。打包版也完成了从游戏库提示缺少资料到导入并运行的流程。 [资料导入](dist/Verification/Handheld-DS-System-Ready.png) · [原创卡带启动](dist/Verification/Handheld-DS-Encrypted-Boot.png)

本机跑通了打包版的一键样本导入、DS 键盘和下屏点击、即时存档以及 3DS 双屏。Swift 测试覆盖应用内的五个平台，桥接层另验证了 GB 时钟、GBC 和 GBA 的卡带存档及 3DS 卡带格式。Switch 的 2048 通过打包版游戏库启动，Eden 显示 60 FPS。 [游戏库截图](dist/Verification/Handheld-Library.png) · [DS 触控截图](dist/Verification/Handheld-DS.png) · [3DS 截图](dist/Verification/Handheld-3DS.png) · [Switch 截图](dist/Verification/Handheld-Switch.png)

打包版 0.7.0 已读回 0.6.0 的 GBA 即时存档，并在同一个游戏库里完成作弊码编辑、应用和带声录像。修补版 mGBA 可在关闭 Game Genie 或适用的 GBA GameShark 代码后恢复被修改的 ROM 字节。 [作弊码界面](dist/Verification/Handheld-Cheat-Editor.png) · [录像界面](dist/Verification/Handheld-Recording.png) · [mGBA 源码补丁](Scripts/patches/mgba-cheat-reset.patch)

双卡测试使用原创 DS 诊断 ROM 和公开 GBA 赛车样本。测试读取已插入卡带的编号和 SRAM，并验证退出时的完整写回。统一的 melonDS DS 核心也提供卡带红外和下载游玩。Switch 的图形启动回归测试为 `swift Tests/verify-switch-launch.swift --run`，会在桌面打开测试窗口并使用独立配置。 [核心补丁清单](Scripts/patches/manifest.json)

`swift Tests/verify-ryubing-launch.swift --run` 验证游戏库按作品保存内核选择后，能从打包版启动 Ryubing 的公开 2048。3DS 联机可在侧栏的 Azahar 设置里选择 `dist/Engines/Azahar UDS.app`。这个独立构建修复了读取无线应用数据的长度错误，使用软件渲染。 [Ryubing 实测](dist/Verification/Ryubing-input.png) · [3DS 修复复现](Tests/azahar-uds-fix.md)

`python3 Tests/check-switch-exefs.py` 用固定的 devkitPro 工具链复建原创 Switch `.nsp`，验证 Eden 载入并运行其中的程序。打包版在 Eden 和 Ryubing 的窗口里都完成了图形和按键验证，Ryubing 另跑通了独立 `.nso`。 [Eden NSP](dist/Verification/Eden-ExeFS-Input.png) · [Ryubing NSP](dist/Verification/Ryubing-ExeFS-Input.png) · [Ryubing NSO](dist/Verification/Ryubing-NSO-Input.png)

Switch 模组用原创样本测试。Eden 的 IPS 改变了游戏内文字，停用后重开恢复原文。相同的原创 NCA 验证了 Eden 和 Ryubing 的 RomFS 文件替换。 [模组界面](dist/Verification/Handheld-Switch-Mods.png) · [复现步骤](Tests/switch-mods.md)

Switch 的原创 XCI 和两个 NSP 更新包用于核对游戏版本切换。样本会在画面显示实际运行程序的编译版本。 [更新验证与复现](Tests/switch-update-guest.md)

Switch 的原创账户存档通过了 Eden 与 Ryubing 双向迁移。两个内核都在重新打开游戏后读到复制来的计数，再提交下一次保存。 [存档复测](Tests/switch-save-guest.md)

修补版 Azahar 用同步的线程停止标志关闭软件渲染器，应用也避免对同一即时存档重复执行序列化。针对公开的 3DS《2048》和《扫雷》，桥接层回归脚本通过了 24 次恢复操作，其中 12 次比较了按键前后与读档后的《2048》棋盘。打包版也完成了保存和读取栏位 1 的操作。 [打包版读档截图](dist/Verification/Handheld-3DS-State.png) · [源码补丁](Scripts/patches/azahar-state-workers.patch) · [复测脚本](Scripts/check-azahar-states.sh)

`./Scripts/fetch-azahar-compatibility.sh` 下载并验证 Azahar 2126.2 官方 Mac 构建，将其安装到 `dist/Engines`。`./Scripts/check-azahar-pica.sh` 可复建两个公开 3DS 图形样本，并检查打包版的帧输出和即时存档。 [3DS 启动方式与图形实测](ModernPlatforms.md) · [下载脚本](Scripts/fetch-azahar-compatibility.sh)

`./Tests/build-ds-microphone-fixture.sh --verify` 使用锁定的 BlocksDS 工具链构建诊断卡带，并在打包的两个 DS 内核中核对游戏侧收到的音频采样。 [诊断卡带源码](Tests/ds-microphone-guest.c) · [麦克风接口文档](https://blocksds.skylyrac.net/tutorial/intermediate/peripherals/#7-microphone)

`./Tests/build-azahar-save-fixture.sh --verify` 使用锁定的 devkitPro 工具链构建原创 3DS 卡带，验证同一进程中各个存档目录的写入，并从新的进程读回进度。 [卡带源码](Tests/azahar-save-guest.c) · [存档隔离补丁](Scripts/patches/azahar-save-roots.patch)

第三方组件的来源可查阅 [mGBA](https://github.com/mgba-emu/mgba/blob/master/LICENSE)、[melonDS DS](https://github.com/JesseTG/melonds-ds)、[Azahar](https://github.com/azahar-emu/azahar) 和 [Eden](https://git.eden-emu.dev/eden-emu/eden/releases)。本地构建使用临时签名。公开发布需要另外核对第三方许可证及对应源码和发行要求。
