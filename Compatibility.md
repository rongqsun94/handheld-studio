# 宝可梦逐款验收

范围是截图中的 39 个日版发行版本。下表使用各版本的原版平台，验收《传说 Z-A》时使用初代 Switch 版。每一行都需要单独的实测记录。 [宝可梦官方游戏目录](https://www.pokemon.co.jp/game/) · [历代版本清单](https://bulbapedia.bulbagarden.net/wiki/Core_series#List_of_core_series_games) · [Z-A 官方版本信息](https://www.pokemon.co.jp/ex/legends_z-a/sc/lineup/250722_01/)

本阶段先验收 GB、GBC、GBA、DS 和 3DS 的单人游玩。交换、对战和跨世代迁移等事项暂缓，具体范围和空间上限见当前验收清单。 [单人游玩验收和暂缓事项](SinglePlayerAcceptance.md)

## 当前证据

39 个版本的上游资料按平台收录，包含公开报告中的运行环境、已知问题和对应的卡带编号或 Title ID。 [GB／GBC／GBA／DS 上游记录](ClassicCompatibilitySources.md) · [3DS／Switch 上游记录](UpstreamCompatibility.md)

- 六个平台均有作者公开发布的样本在本机运行。GB、GBC、GBA、DS 和 3DS 有应用内核的帧输出证据，DS 样本的触控操作更新了上下屏，GBC 样本的游戏内设置在重开后保留。Switch 样本经 Handheld Studio 的启动接口进入 Eden，方向键输入成功合并方块。 [样本与复现](FIXTURES.md) · [3DS 与 Switch 实测](ModernPlatforms.md)
- 0.56.0 把八个配套引擎连同原签名装进单个 `.app`。单独拷贝应用到干净目录后，GB、GBC、GBA、DS 和 3DS 的内置核心都产出了公开样本画面，Switch 的 2048 分别在包内 Eden 和 Ryubing 响应了方向键。Ryubing 的复测使用生成的独立测试系统资料。 [配套引擎验签](dist/Verification/Relocated-App-Companions.log) · [移动应用复测](Tests/relocated-app.md)
- 签名版 0.44.0 从一个 ZIP 导入并启动了六个平台的公开样本，核对了全部解压文件的 SHA-256。移走原 ZIP、重开应用并导入改名的 GBC 压缩包后，游戏保持同一条目，并从原 8 KiB 游戏内存档恢复了语言设置。 [签名版实测记录](dist/Verification/ZIP-ROM-Studio.log) · [游戏库画面](dist/Verification/Handheld-ZIP-Game-Library.png) · [复测步骤](Tests/zip-rom-import.md)
- 0.47.0 用签名版的卡带补丁入口为 GB、GBC、GBA 和 DS 公开样本导入 IPS、BPS、UPS 和 xdelta。四份补丁版在重开后均能启动，原始样本保持逐字节一致。测试确认错误底本的 BPS 被拒绝，补丁版有独立存档。 [签名版复测](dist/Verification/Cartridge-Patches-Studio.log) · [DS 补丁版画面](dist/Verification/Handheld-DS-Xdelta.png)
- 签名版 0.53.0 拒绝了同平台、同大小但 SHA-256 不符的 GBC 底本，重开后读回原版与补丁版各自的卡带进度。DS 测试验证了 IPS32 翻译画面和 xdelta 的底本 CRC32。批量审计将只有卡带编号或 Title ID 的匹配单列，卡带 SHA-1 精确匹配并成功渲染时才计入 `nativeBootFiles`。 [签名版实测](dist/Verification/Cartridge-Patch-Integrity-Studio.log) · [补丁复测](Tests/cartridge-patches.md)
- 《红》《绿》《蓝》《皮卡丘》《金》《银》的原版有 Super Game Boy 边框。《水晶》使用 Game Boy Color。0.45.0 用公开 Libbet 样本验证了两种 Super Game Boy 显示模式。Conway’s Conquerors 在 Game Boy 与 Game Boy Color 模式之间保存和读回了同一份 8 KiB 卡带进度。 [作品的边框资料](https://bulbapedia.bulbagarden.net/wiki/Super_Game_Boy#Gallery) · [签名版实测](dist/Verification/Game-Boy-Models-Studio.log) · [本机复测步骤](Tests/game-boy-models.md)
- 日版《水晶》使用 MBC30 卡带控制器。0.54.0 下载并运行了 ZoomTen 的公开诊断，在打包的 mGBA 和 SameBoy 中均通过 256 个 ROM 存储区、8 个 SRAM 存储区和 64 KiB 存档冷启动重读。SameBoy 联机模式中的两份存档也各自保留了对应的标记。 [卡带技术资料](https://github.com/gbdev/pandocs/blob/master/src/The_Cartridge_Header.md#0149--ram-size) · [作者发行版](https://github.com/ZoomTen/mbc30test/releases/tag/v1.1) · [签名内核实测](dist/Verification/Game-Boy-MBC30-Public.log) · [复测脚本](Tests/mbc30-behavior.py)
- 0.83.0 增加 GB／GBC 带 MBC3 时钟的存档导入和单独导出。新内核修复经过完整 512 天周期时的进位标志，保留了旧版即时档读取。原创 32 KiB GB 与 64 KiB GBC 样本验证了冷启动、导入中断恢复和联机前的时钟读取。 [实测记录](dist/Verification/Game-Boy-MBC3-Battery.log) · [格式说明](Tests/gb-battery-clock.md)
- DS 3D 分辨率通过原创诊断及 BlocksDS、devkitPro 的公开示例验证。诊断确认 2×、3×、4× 均提高了 3D 斜边的采样精度，2D 图层和下屏触点仍在正确位置。签名版读回了上一版 App 写入的原始分辨率即时存档。Quina 的 3× 输入回放还复现了录制时的最后一帧。 [测试方法](Tests/ds-opengl.md) · [4× 下屏触控实测](dist/Verification/Handheld-DS-3D-4x.png)
- 0.71.0 的内置 Nintendo DS 默认跟随 Mac 本地时间。软件、OpenGL 3×、双卡和红外内核通过暂停、快进、重置及旧即时档恢复测试。录制和回放按起始存档的时钟推进。正式版中的日期事件仍待用游戏备份实测。 [签名版时钟测试](dist/Verification/DS-Host-Clock.log) · [时钟复测](Tests/ds-host-clock.md) · [《钻石》操作手册](https://csassets.nintendo.com/noaext/image/private/t_KA_PDF/DS_Pokemon_Diamond#page=17)
- 自制 DS 诊断 ROM 验证 GBA 卡槽的卡带编号、32 KiB 存档读取和精确写回。宝可梦游戏内的迁移仍待对应存档验收。 [双卡验收脚本](Tests/slot2-behavior.py)
- 0.68.0 可导入桌面版 mGBA 带 16 字节时钟数据的 128 KiB GBA 存档。重新下载的 Varooom 3D 和原创诊断验证了软件及 3× OpenGL 双卡写回，以及原始时钟的导入和重新读取。《红宝石》《蓝宝石》《绿宝石》转入第四世代的伙伴公园流程仍待用正式版验收。 [实测记录](dist/Verification/GBA-Slot2-RTC.log) · [《白金》官方手册](https://csassets.nintendo.com/noaext/image/private/t_KA_PDF/DS_Pokemon_Platinum#page=10)
- 九个 DS 卡带编号对应的原创诊断验证了 512 KiB 游戏卡带存档的写入与冷启动读取，签名版 OpenGL 3× 内核也通过了同一组测试。使用红外卡带的六组配置还验证了卡带红外识别和命令转发。内核初始化失败时，内置错误画面不计作启动成功。 [DS 卡带测试](Tests/ds-cartridge-behavior.py) · [3× 实测记录](dist/Verification/DS-OpenGL-Cartridge-Saves.log)
- DeSmuME 运行原创诊断并生成了完整的 512 KiB 卡带存档。Handheld Studio 的解析器恢复了相同的全部卡带字节。Runtime 测试确认原始和 3× 模式都在导入重启后和冷启动后从卡带读到新字节，并且保留旧存档。 [DS 存档导入复测](Tests/ds-save-import.md)
- 两份原创 DS 卡带测试在同一台 Mac 上双向交换了 184 字节和 7 字节的红外数据，分别写入卡带存档，冷启动后均能读回。CC0 自制程序另验证了两个 DS 窗口的无线发现和双向发包。 [红外测试](Tests/ds-infrared-behavior.py) · [无线测试](Tests/ds-local-wireless.md)
- DS 下载游玩接收端通过原创 BIOS 入口、卡带芯片 ID、已有 Flash 读取和写回测试。签名内核还通过了公开无线样本的双向数据测试。《黑／白／黑 2／白 2》的游戏内下载及跨世代传送仍待正式版实测。 [实测日志](dist/Verification/DS-Download-Play-Diagnostic.log) · [两端操作与复测](Tests/ds-download-play.md)
- 签名版 0.42.0 可以成对切换 DS 下载游玩采用前和迁移后的进度。原创接收卡带在普通启动时读到了两套存档的不同 Flash 字节，重开应用后也能切回此前采用的那一对。测试核对了四份存档文件。 [成对切换与读档日志](dist/Verification/DS-Download-Play-Paired-Recovery.log)
- DS 的签名内核通过原创客户端验证了虚拟接入点关联、DHCP 和双向 UDP。DS 程序经同一台 Mac 的回环接口读回了正确数据，并丢弃一份内容错误的回包。游戏内的 WFC 登录、神秘礼物和联网交换仍待单独验证。 [本机网络复测](Tests/ds-wfc.md) · [运行记录](dist/Verification/DS-WFC-Loopback.log)
- 0.46.0 可为内置 DS 单人模式设置自定义 IPv4 DNS。原创程序在软件渲染和 3× OpenGL 下都从固件读到了指定 DNS，并用它从本机解析出测试地址。签名版实测了设置校验、重开后解析及恢复默认。正式游戏的社区 WFC 登录仍待验证。 [签名版实测](dist/Verification/DS-Custom-DNS-Studio.log) · [客体画面](dist/Verification/Handheld-DS-DNS-Guest.png)
- 原创 DS 与 H8 诊断通过卡带红外完成双向传输，分别通过卡带闪存和计步器 EEPROM 保存记录，冷启动后两端都能读回。原版《心金／魂银》的配对和散步回收仍需用游戏与配件备份验收。 [联机测试](Tests/ds-walker-behavior.py) · [任天堂操作手册](https://csassets.nintendo.com/noaext/image/private/t_KA_PDF/Pokewalker_Tri)
- 签名版 GBA e-Reader 双窗依次扫描了原创 BMP 和 RAW 点码。两张卡带通过联机线交换数据，将结果写入各自的常规存档，退出后可继续作为单人存档使用。 [扫卡与联机测试](Tests/gba-ereader-behavior.py) · [BMP 实测](dist/Verification/Handheld-GBA-eReader-BMP.png) · [RAW 实测](dist/Verification/Handheld-GBA-eReader-RAW.png)
- 0.75.0 验证了实际 DS 固件语言字段、日版 GBA 读卡器配对及 ZIP 中 3DS 安装包的启动。测试样本覆盖软件和 OpenGL 内核、独立联机玩家及移动源压缩包后读档。 [复测记录](dist/Verification/Handheld-ZIP-3DS-Regional-Compatibility.log)
- 0.76.0 的普通 DS 双窗联机可从当前单人档新建、恢复较早的联机进度，并采用任一玩家或两份进度。原创卡带诊断覆盖两个独立 512 KiB 存档、同一游戏双开的玩家选择和原单人档位恢复。 [联机进度复测](dist/Verification/DS-Link-Save-Rounds.log)
- 0.77.0 的 Switch 更新和 DLC 管理可导入压缩备份。还原的原创更新在 Eden 和 Ryubing 上运行到 1.0.1，两份 DLC 均被读取或登记。3DS 存档可选当前独立 Azahar 或两个手动指定目录，原创 3DS 卡带已冷启动读回迁移进度。 [复测记录](dist/Verification/Handheld-0.77-Compatibility.log)
- 0.78.0 的虚拟 Poké Ball Plus 通过原生 Palma 手柄识别、按键、摇杆和挥动复测，原创客体也验证了应用区数据的冷启动读回和按游戏隔离。《Let’s Go》本体仍待逐款实测。 [复测记录](dist/Verification/Handheld-Poke-Ball-Plus.log)
- 0.79.0 用原创程序验证了《红宝石》《蓝宝石》《绿宝石》日版对应的 Flash1M 和 RTC 配置。签名版重开后读到仍在推进的改表日期，两个 Flash 区的数据保持一致。工作台生成的存档也在桌面 mGBA 0.10.5 核心读回。三个正式版的游戏和每日事件仍待验收。 [时钟测试与复现](Tests/gba-cartridge-clock.md) · [签名版实测](dist/Verification/GBA-Cartridge-Clock.log)
- 0.80.0 的 GBA 有线和无线联机分别保存两位玩家的卡带时钟。签名版从游戏库采用两份原创联机进度，并在新进程读回各自改过的时间。恢复原单人档时两端读回各自原来的时钟。作者发布的 LinkUniversal 也在同一个签名内核从有线与无线模式接收了两路不同的按键。 [签名版实测](dist/Verification/GBA-Link-Cartridge-Clock.log) · [采用界面](dist/Verification/Handheld-GBA-Link-Clock-Adoption.png) · [作者发行版](https://github.com/afska/gba-link-connection/releases/tag/v8.0.5)
- 0.81.0 修复 DS 双卡模式的 GBA Flash 擦写。签名版软件和 OpenGL 核心用原创程序核对了 4 KiB 擦除边界、两个独立存储区以及擦写后的冷启动。 [签名内核记录](dist/Verification/DS-Slot2-Flash-Sectors.log) · [伙伴公园总线记录](https://ethanplant.ca/writing/pal-park/)
- 3DS 原创诊断程序通过模拟相机读出了两张原创二维码。签名版验证了运行时更换图片和清除画面，也读回了旧版本保存的 2048 盘面。 [切换后的扫码画面](dist/Verification/Handheld-3DS-Camera-QR-B.png) · [原机相机指令测试](Tests/azahar-camera-behavior.c)
- 0.58.0 支持以 Mac 相机提供实时画面。合成的 BGRA 实时画面在软件和 Vulkan 两种核心中均能让原创诊断扫描两种二维码，并验证了停止、切回图片及结束会话时的清理。下载的 devkitPro 原版相机示例在两个签名内核中核对了拍摄、保留上一帧和清空后的画面。物理相机采集与《X／Y》《欧米伽红宝石／阿尔法蓝宝石》的表情识别待实测。 [签名版界面与实时输入](dist/Verification/3DS-Live-Camera-Studio.log) · [公开样本日志](dist/Verification/3DS-Camera-Public-Guest.log)
- 0.57.0 为内置 3DS 播放加入体感瞄准和保持倒置。签名版在软件和 Vulkan 播放时均验证了瞄准、松开回中和保持倒置时的方向键输入。作者发布的 ROB 1.0 也记录到了六轴输入和恢复正向。旧版 2048 即时存档恢复了相同的棋盘，并能继续移动棋子。《X／Y》的倒置进化和《太阳／月亮》的 Poké Finder 仍待正式版验收。 [签名版实测](dist/Verification/3DS-Motion-Studio.log) · [原始读数与旧存档实测](dist/Verification/3DS-Motion-Guest-Compatibility.log) · [体感操作与复测](Tests/azahar-motion.md)
- 3DS 原创诊断及 devkitPro 的公开立体示例验证了游戏实际提交的左右眼画面、红青合成和立体深度。原创程序也验证了三种显示模式的下屏坐标。宝可梦正式版的立体场景仍待运行验证。 [公开示例实测](dist/Verification/3DS-Stereo-Public.log) · [各作品的立体场景与复测](Tests/azahar-stereo.md)
- 签名版游戏库通过 macOS 文档打开接口，把桌面目录里的 devkitPro 公开贴图样本交给 Azahar 2127.1.1 和 2126.2。两个版本的 Vulkan 3× 双屏输出均为 1200×1440。独立测试还验证了 2× 和 3× 的原生细分画面、3× 下屏触控以及 2126.2 的 4× 贴图。 [启动实测](dist/Verification/3DS-Vulkan-Launcher.log) · [渲染复测](Tests/azahar-vulkan-resolution.md)
- 0.36.0 的内置 3DS Vulkan 通过两份 devkitPro 公开贴图样本、原创 3D 和相机诊断。签名版在 3× 下读回了 0.35.0 写入的软件即时存档。内核双向验证还覆盖了下屏触控、红青和左右双幅，并用原创计数卡带验证了两种内核共用同一份游戏内存档。 [签名应用测试](dist/Verification/3DS-Native-Vulkan-App.log) · [公开样本和即时存档](dist/Verification/3DS-Vulkan-Bridge.log) · [相机实测](dist/Verification/3DS-Native-Vulkan-Camera.log)
- 0.64.0 的内置 3DS 采用流式即时读档。两份 devkitPro 公开样本在软件和 Vulkan 3× 的四组对照中，首次读档的额外物理内存从 595–640 MiB 降至 20–62 MiB。打包版在两种模式下分别恢复了两份旧档并验证了后续触控。截断、校验错误和意外尾部数据均被拒绝，游戏继续运行。 [性能及兼容性实测](dist/Verification/3DS-Streaming-States.log) · [复测说明](Tests/azahar-vulkan-native.md#即时存档复测)
- 0.67.0 的内置 3DS 默认时钟跟随 Mac 本地时间。在软件和 Vulkan 3× 下核对了暂停、快速跑帧、重置、冷启动和旧即时档恢复，样本中的时钟与 Mac 相差最多 1 毫秒。《太阳／月亮》的实际昼夜事件仍待正式版实测。 [时钟验证](dist/Verification/3DS-Host-Clock.log) · [《太阳／月亮》官方时间说明](https://press.pokemon.com/en/EXCITING-NEW-DETAILS-REVEALED-FOR-POKEMON-SUN-AND-POKEMON-MOON-)
- 0.69.0 支持 Azahar 的 Z3DS 压缩备份及 ZCIA 更新。公开的 2048 和扫雷已用压缩格式运行，原创卡带验证了两份压缩更新的安装、回退和切回本体。同一备份切换格式后可沿用游戏内存档，即时存档跟随各自的格式。 [运行与复测记录](dist/Verification/3DS-Z3DS-Compatibility.log)
- 0.72.0 可从游戏库安装并启动完全解密的 3DS CIA、ZCIA 本体和试玩版。作者公开发布的 Minesweeper 验证了两种输入和原软件包移走后的重新启动。原创诊断另核对虚拟 SD 卡安装、RomFS 读取和软件／Vulkan 模式之间的普通存档延续。 [本体安装测试](dist/Verification/3DS-Application-Install.log) · [Minesweeper 发行版](https://github.com/Cam-2002/Minesweeper-3DS/releases/tag/11)
- 0.83.0 从游戏库将原创 CIA 和 ZCIA 本体配成本地联机双窗。签名版的两扇窗口均执行了各自资料里的 1.0.2，并在游戏内分别核对了收到的 16 字节数据。独立测试还验证了本体版本的双向收发。 [界面](dist/Verification/3DS-CIA-ZCIA-Wireless-Setup.png) · [实测记录](dist/Verification/3DS-CIA-Wireless.log)
- 0.70.0 的内置 Azahar 可以读取内容相同的另一种备份格式所写的即时档。软件和 Vulkan 3× 分别验证了三组格式双向读回旧档、从原位继续读 RomFS 和冷启动读回新进度。工作台会核对完整的游戏内容，并继续按更新版本匹配存档。 [旧档实测](dist/Verification/3DS-RomFS-State-Rebind.log)
- 0.37.0 的内置 3DS 材质包用 devkitPro 公开立方体和原创替换图验证了 Vulkan 1× 与 3×。签名版可从游戏库导入、停用和移除。桥接测试覆盖 PNG、DDS 和 KTX、Title ID 隔离、坏材质回退和 0.36.0 即时存档双向重放。 [签名应用测试](dist/Verification/3DS-Texture-Pack-App.log) · [内核复测](Tests/azahar-textures.md)
- 0.38.0 的内置 3DS Gateway 作弊码在软件模式和 Vulkan 3× 中通过原创卡带的单条写入、多行条件、停用、重置和读档测试。更新测试确认本体与 1.0.1 使用各自的代码列表，切回同一版本会找回对应的设置。 [诊断卡带与测试代码](dist/Verification/3DS-Gateway-Demo.zip) · [测试记录](Tests/azahar-cheats.md)
- 0.73.0 在内置 DS 执行卡带程序前检查安全区。损坏的加密启动区和与卡带不匹配的 BIOS 会得到启动诊断。两种明文标记、原创加密卡带的 ARM9 执行与闪存写入，以及公开 Quina 的双屏触控都通过了复测。覆盖软件、OpenGL、双卡和红外路径。 [本机验证](dist/Verification/DS-Secure-Area.log) · [复测脚本](Tests/ds-encrypted-boot-behavior.py)
- DS 的打包版已用原创加密卡带验证缺少资料时报错、导入后启动及执行加密区中的 ARM9 指令。两个打包内核在默认和解释器模式下都通过了人工生成资料的测试。退出后核对了源文件，固件变化只写入工作副本。 [系统资料检查](dist/Verification/Handheld-DS-System-Ready.png) · [原创卡带启动](dist/Verification/Handheld-DS-Encrypted-Boot.png) · [加密区复测](Tests/ds-encrypted-boot-behavior.py)
- DS 普通模式和带 GBA 存档的双卡模式都通过了原创麦克风诊断。DS 客体录到模拟吹气和指定 PCM，停止输入后恢复静音。零售版《白金》的聒噪鸟录音仍待单独验证。 [打包版录到的音频](dist/Verification/Handheld-DS-Microphone.png) · [麦克风测试](Tests/build-ds-microphone-fixture.sh) · [《白金》上游报告](https://github.com/melonDS-emu/melonDS/issues/2360)
- 0.63.0 支持从「DS 麦克风」菜单开启 Mac 实时输入。原创 ARM7 诊断在软件、3× OpenGL 与 GBA 双卡模式下读到了注入的实时 PCM，并验证了缓冲中断、关闭后的静音和切回音频文件。实体麦克风及《白金》的游戏内录音待实测。 [实时输入验证](dist/Verification/DS-Live-Microphone.log)
- 0.59.0 加入独立 DSi 模式。签名版从桌面导入作者的相机程序，通过游戏目录中的运行副本显示了内外镜头两张合成图。原创卡带在 DSi 模式读写了 512 KiB 存档，关闭后带回普通 DS，并从备份还原了原进度。签名版拒绝启动缺少 ARM7i 程序的卡带，也拦截了会话尚未退出时的存档采用。正式版的实况转播器和实体相机待实测。 [签名版实测](dist/Verification/DSi-Mode-Studio.log) · [复测步骤](Tests/dsi-mode.md)
- 五个 GBA 日版卡带编号对应的 mGBA 配置已通过原创诊断。测试在同一地址分别写入两个 64 KiB 闪存区，导出 128 KiB 存档并在新会话读回。三个带实时时钟的配置在上海和洛杉矶两个进程时区下均读回正确的本地日期和时间，退出并重开后也通过。 [闪存与时钟测试](Tests/gba-flash-behavior.py) · [mGBA 卡带配置源码](https://github.com/mgba-emu/mgba/blob/master/src/gba/overrides.c#L101-L145)
- GBA 联机线已用两份不同的原创诊断 ROM 验证虚拟串口收发、独立键盘输入与存档写回。DS 已用公开 BlocksDS 样本在官方 melonDS 1.1 双窗内完成无线关联和双向发包。 [GBA 测试](Tests/gba-link-behavior.py) · [DS 测试](Tests/ds-local-wireless.md)
- GBA 无线适配器已用两份原创卡带验证广播、发现、连接和双向 32 位数据传输。打包版通过两套键盘按键启动广播和搜索，两端将对方的值写入各自的卡带存档。《火红》《叶绿》《绿宝石》的游戏内无线交换和对战仍待零售版实测。 [GBA 无线测试](Tests/gba-wireless-behavior.py) · [打包版实测](dist/Verification/Handheld-GBA-Wireless.png) · [任天堂无线适配器说明](https://www.nintendo.co.jp/n08/bprj/wa/index.html) · [《绿宝石》配件说明](https://www.nintendo.co.jp/n08/bpej/index.html)
- GB／GBC 联机线已在两种同型号配对和两种混合配对中完成双向串口传输。两个客体通过各自的按钮开始交换，重新启动后还读回各自的 MBC3 时钟。打包版游戏库实测了混合配对和两份存档写回。 [GB／GBC 测试](Tests/gb-link-behavior.py) · [双人界面](dist/Verification/Handheld-GB-Link.png)
- 0.62.0 用签名 mGBA 和 SameBoy 验证了两位玩家各自的 MBC3 时钟从单人进入联机，再随采用的存档回到单人。原创卡带通过了恢复、切回、旧档迁移和截断时钟拦截。原生测试另验证暂停后的冷启动、继续计时及只改时钟后立即退出。宝可梦游戏内的昼夜事件仍待对应版本实测。 [时钟验证记录](dist/Verification/Game-Boy-Clock-Adoption.log) · [存档采用复测](Tests/cable-save-adoption.md)
- GBC 的「仅红外」模式通过原创卡带在两个方向传输了不同的字节，并验证了停止发射后的静默及虚拟联机线断开时的串口行为。打包版通过双人键盘操作实测了红外双向收发和两份游戏内存档写回。《金》《银》《水晶》的游戏内礼物交换仍待对应零售版验证。 [GBC 红外测试](Tests/gbc-infrared-behavior.py) · [打包版实测界面](dist/Verification/Handheld-GBC-Infrared.png) · [任天堂《金》《银》说明](https://www.nintendo.com/jp/topics/article/76d1061e-b476-11e7-8cda-063b7ac45a6d)
- GB 和 GBC 的原创卡带已用串口命令验证 Game Boy 打印机的四级灰度、点阵位置和纸带留白。打包版从游戏库启动测试卡带并导出了 160×128 的 PNG。《皮卡丘》《金》《银》《水晶》的图鉴打印仍待对应零售版实测。 [打印机测试](Tests/gb-printer-behavior.py) · [打包版预览](dist/Verification/Handheld-GameBoy-Printer.png) · [导出样张](dist/Verification/Handheld-GameBoy-Print.png) · [任天堂配件回顾](https://www.nintendo.com/jp/topics/article/76d1061e-b476-11e7-8cda-063b7ac45a6d) · [《水晶》原版手册](https://pkproject.net/juegos/manual/manual-GBC-Pokemon-Cristal-EN.pdf#page=26)
- 3DS 私有房间已在 Azahar 两个独立实例之间验证。打包版可以启动两个窗口并显示私有房间信息。独立的 UDS 修复构建通过了原样 devkitPro 示例，两个客体完成无线发现、关联后读取 20 字节应用数据，并交换 4 字节数据。 [打包版房间](dist/Verification/Handheld-3DS-Room.png) · [UDS 修复实测](Tests/azahar-uds-fix.md)
- 3DS 游戏可分别保存启动方式。打包游戏库中的备用 Azahar 2126.2 已用 Vulkan 渲染公开的旋转贴图立方体。Azahar 2127.1.1 独立窗口也用 Vulkan 跑通了法线贴图样本。内置软件渲染对两个场景均通过即时存档的像素恢复检查。 [游戏库](dist/Verification/Handheld-3DS-Launch-Mode.png) · [2126.2 Vulkan](dist/Verification/Azahar-2126-PICA.png) · [2127.1.1 Vulkan](dist/Verification/Azahar-2127-PICA.png) · [软件渲染报告](dist/Verification/Azahar-PICA-Audit.json)
- 3DS 修复了同一进程切换游戏时沿用原存档目录的问题。原创卡带样本在两个目录分别保存了 1 和 2，切回第一个目录仍读到 1。打包版还将真实游戏内存档迁到独立 Azahar 2126.2，实测读档、写入、迁回及备份被替换的进度。 [复测脚本](Tests/build-azahar-save-fixture.sh) · [迁移与备份](dist/Verification/Handheld-3DS-Save-Transfer.png) · [迁回后读档](dist/Verification/Handheld-3DS-Save-Restored.png)
- 3DS 的原创本体和两个更新 CIA 已通过打包版游戏库的安装、切换、回退和停用。内置版回退时读回了各版本的即时存档，独立 Azahar 2126.2 实际运行了工作台安装的 1.0.2。 [3DS 更新实测与复现](Tests/azahar-update-guest.md)
- 3DS 双窗联机已从同一条单人游戏记录沿用原创 1.0.2 更新。主机和客机分别核对了对方发来的 16 字节数据，测试中的三份游戏存档通过逐字节核对。 [双窗更新与收发实测](Tests/azahar-link-update-guest.md)
- 0.65.0 可在 3DS 单人档和已建立的联机玩家档之间复制进度，以及从迁移界面恢复备份。原创计数卡带验证了双向冷启动读档与旧档恢复，另一位玩家的存档逐字节一致。打包版从桌面目录启动时，也成功打开了两扇使用独立配置的 Azahar 窗口。 [存档和双窗实测](dist/Verification/3DS-Wireless-Save-Transfer.log)
- Switch 的公开 2048 样本从打包游戏库进入了独立的 Eden 与 Ryubing 配置。Ryubing 运行时也通过了实际按键合并，Eden 在 Switchbrew 触屏样本中报告了拖动后的坐标。 [Ryubing 按键实测](dist/Verification/Ryubing-input.png) · [Eden 触屏实测](dist/Verification/Eden-Touch-Drag.png)
- Switch 原创六轴诊断程序从 Eden 的右 Joy-Con 和掌机模式读取了签名版浮动面板的瞄准、挥动和回正数据。两种模式都验证了面板操作后的键盘输入。《Let’s Go》两个版本的游戏内捕捉判定待实测。 [复测步骤](Tests/switch-motion.md) · [任天堂《Let’s Go》操作说明](https://pokemonletsgo.pokemon.com/en-gb/how-to-play/)
- 0.41.0 支持按游戏记住 Eden 的掌机、左 Joy-Con 或右 Joy-Con 体感模式。只接受这三种手柄的原创程序通过了六轴测试。签名版在重开应用后用左 Joy-Con 启动，实测方向键、瞄准和挥动。图形修复版同时修复了直接触点在拖动和持续按住期间被提前释放的问题。 [游戏库与体感实测](dist/Verification/Eden-Input-Studio.log) · [直接触摸驱动与鼠标实测](dist/Verification/Eden-Input-Native.log)
- 0.60.0 支持同屏双 Joy-Con。签名版在一个 Eden 实例中通过控制器选择界面连接到两只独立手柄，实测两套键位和摇杆、同时反向瞄准、各自回正及同帧挥动。另下载作者发布的 Jump’n’Bump，核对两路按键分别控制不同角色。《Let’s Go》的游戏内加入、对战和协同投球仍待正式版验收。 [签名版实测](dist/Verification/Switch-Dual-Joy-Con-Studio.log) · [作者样本实测](dist/Verification/Eden-Switch-Coop-Public.log)
- 0.61.0 修复 Eden 的两条进程残留路径。旧版采样分别定位到客体调试日志线程和关窗后的 Qt 事件循环。验证覆盖双 Joy-Con 会话的退出、面板和临时配置清理，以及联机房间双向传输后的正常退出。当前随附修复版需要 Apple 芯片和 macOS 27.2。 [测试记录](dist/Verification/Eden-Exit-Studio.log) · [日志线程的上游修复](https://git.eden-emu.dev/eden-emu/eden/pulls/4291)
- 0.62.0 将已验证的宏指令和直接触屏拖动补丁带入默认与联机 Eden。0.61.0 默认构建在两个公开 Deko3D 样本中触发宏执行异常。0.62.0 的默认入口实测绘制了相同的渐变和动态波形，2048 可正常输入，三种样本均完成正常退出。 [默认版对照记录](dist/Verification/Eden-Default-Macro-Studio.log) · [图形样本](Tests/eden-macro.md)
- 0.63.0 修复 Eden 在 1× 与 2× 缩放屏幕间移动窗口时触发的 Metal 设备丢失，也保护了退出时已经解除映射的 GPU 查询写入。原版 Deko3D 三角形在四轮共 96 次跨屏移动后均显示正常，四轮退出码均为 0。从游戏库启动的旧引擎发生延迟崩溃时，新版会报告对应游戏和系统信号。 [跨屏与退出验证](dist/Verification/Eden-Mac-Swapchain.log) · [崩溃提示实测](dist/Verification/Switch-Abnormal-Exit-Alert.png)
- 0.66.0 修复 Eden 读到损坏的着色器缓存或截断的 Vulkan 驱动缓存时可能在游戏出画面前崩溃的问题。用 Switchbrew 的 Deko3D 三角形跑了 15 组，均出画面并正常退出。包含旧缓存复用、损坏后重建及缓存正在被另一个进程占用时启动。 [缓存恢复实测](dist/Verification/Eden-Pipeline-Cache-Recovery.log)
- Switch 本地无线通过专用 Eden 构建，用原版 Switchbrew 样本在两扇 Vulkan 窗口内实测发现、接入和双向传输。两个玩家有独立的系统与存档目录。 [主机](dist/Verification/Switch-LDN-Host.png) · [客机](dist/Verification/Switch-LDN-Client.png) · [复现](Tests/new-switch-homebrew.md)
- 0.43.0 的签名版也从游戏库打开了两个独立的 Ryubing 1.3.3 窗口。两份原创程序通过本机 RyuLDN 进行发现、接入，并在游戏内逐字节核对了收到的 UDP 数据。各宝可梦游戏内的交换与对战仍待逐款实测。 [原生联机与复现](Tests/ryubing-ldn.md)
- 0.54.0 的两个 Ryubing 窗口实际运行了原创卡带的 1.0.1 更新，各自读取 Orchard DLC，并通过本机联机核对对端的版本和读取结果。关闭「沿用」后，两端均按原联机配置启动 1.0.0，DLC 保持关闭。只结束一端时另一位玩家继续使用临时选择，两个实例都退出后恢复配置。 [签名版实测](dist/Verification/Ryubing-Wireless-Content-Studio.log) · [房间界面](dist/Verification/Handheld-Ryubing-Content-Room.png)
- Switch 双窗以游戏库所选的 1.0.1 和 Orchard DLC 实际运行了原创卡带。两端都读取了 DLC 文件，并在同一私有房间核对对方的程序版本和读取结果。 [双窗更新和 DLC 实测](Tests/switch-ldn-content-guest.md)
- Switch 的原创未加密 `.nsp` 从游戏库在 Eden 和 Ryubing 上实际启动、显示画面并响应按键。Ryubing 另跑通独立 `.nso`。侧栏可检查两个模拟器各自的密钥文件和已注册固件目录。 [平台实测](ModernPlatforms.md#本机测试台账) · [资料检查](dist/Verification/Handheld-Switch-System.png)
- 另用合成密钥构建了原创加密 Switch 本体、更新和带票据的 NSP。Eden 同源测试内核运行了加密本体和更新，并从带票据的样本读到了原创 RomFS 内容。签名版 Ryubing 记录了三份样本的原生加载，离屏测试在渲染前结束。 [加密样本实测](dist/Verification/Switch-Encrypted-Original.log)
- 0.81.0 的游戏库在 Eden 和 Ryubing 都显示了同一原创加密 NSP 读出的 RomFS 文字。Ryubing 也显示了原创加密 XCI 的 1.0.2 更新画面。0.82.0 修复了启用每游戏倍率时的密钥查找，以及 Ryubing 自制程序的独立窗口启动。无票据加密样本以 3× 渲染成功，关闭后重开同一张游戏卡片读回账户存档。作者发布的《2048》也从游戏卡片打开了棋盘。 [桌面复测](dist/Verification/Switch-Encrypted-Desktop.log) · [加密样本读档](dist/Verification/Ryubing-Switch-Encrypted-Save-Reopened.png) · [公开 2048](dist/Verification/Ryubing-Switch-2048-082.png)
- Switch 游戏库接受 `.nsz` 和 `.xcz`，包括 ZIP 内的压缩备份。四份原创样本还原后逐成员与底本一致，均通过 Eden 和 Ryubing 的启动验证。 [压缩备份实测](dist/Verification/Switch-Compressed-Backups.log)
- 游戏库的 Switch 模组入口通过原创样本验证了 Eden 的 IPS 补丁和 Ryubing 的 RomFS 文件替换。两款模拟器都在停用模组后恢复了原来的游戏画面。 [模组验证](Tests/switch-mods.md)
- 0.39.0 的 Switch 内部倍率可按游戏和模拟器保存。Eden 的公开 2048 与 Ryubing 的公开 Deko3D 三角形均在相同窗口尺寸下导出了 1280×720 和 3840×2160 的原生画面。Ryubing 的原创 XCI 在签名版显示 `Docked (3x)`，截图保留在原资料目录，两份原生配置保持逐字节一致。 [倍率实测](Tests/switch-graphics.md) · [XCI 验证日志](dist/Verification/Switch-Graphics-Studio-Ryubing-XCI.log)
- 0.40.0 提供可选的 Eden 图形修复版。对照官方稳定版的崩溃，修补版实际绘出 Switchbrew 的渐变三角形、旋转茶壶及移动波形，开源 2048 也通过按键回归。 [原生画面与新旧对照](Tests/eden-macro.md)
- 0.45.0 可按游戏记住 Eden 图形修复版。关闭并重开签名版后，普通启动从修复版渲染了 Switchbrew 三角形并沿用 3× 倍率。另一款 2048 仍从标准 Eden 渲染实际棋盘。 [启动和构建校验](dist/Verification/Eden-Graphics-Preference.log) · [Switchbrew 画面](dist/Verification/Handheld-Eden-Preference-Triangle.png)
- 两个 Switch 内核均通过了原创卡带 XCI、带卡带起始区的 XCI 和含三个 NCA 的 NSP 加载测试。打包版还能区分完整卡带与截断副本。 [卡带与安装包验证](Tests/switch-card-images.md)
- Switch 的两个内核均通过原创 XCI 本体和两个 NSP 更新的版本切换验证，覆盖 1.0.0、1.0.1 和 1.0.2。 [更新与复现](Tests/switch-update-guest.md)
- 签名版 0.55.0 从 Eden 和 Ryubing 的游戏库入口分别拦截了本体副本、纯 DLC、其他游戏的更新，以及在应用或启动前被替换的更新文件。两个前端用保留的正确配置实际运行了原创 1.0.1。Ryubing 在所选更新文件暂时移走时启动了 1.0.0，并仍保留该选择。 [签名版复测](dist/Verification/Switch-Update-Identity-Studio.log) · [更新包头部分类](dist/Verification/Switch-Update-Header-Classification.log)
- Switch 的原创 DLC 合包已从打包版游戏库运行。Eden 在同一个 1.0.1 更新内验证了两项启用与全部关闭。Ryubing 在同一个合包里关闭了 Orchard，游戏仍读取到 Workshop 的数据。 [DLC 实测和复现](Tests/switch-dlc-guest.md)
- 0.84.0 从游戏库指定 1.0.1 时，仍能读取 Eden 外部目录里同一游戏的独立 DLC。测试目录另有 1.0.2，画面确认继续运行指定版本。选用另一份 DLC 时两份均可读，关闭全部 DLC 时两项均停用。 [签名版实测](dist/Verification/Eden-External-DLC.log) · [两项 DLC 同时启用](dist/Verification/Eden-External-DLC-084-Both.png)
- 0.85.0 进一步支持外部 NSP 或 XCI 中打包在一起的更新和 DLC。原创样本核对了较新更新、同版本号的不同程序和带票据的 DLC。提取出的附加内容可用，运行程序仍与游戏库选择一致。 [合包实测](dist/Verification/Eden-Mixed-DLC.log)
- Switch 的原创账户存档已从打包游戏库在 Eden 和 Ryubing 之间双向复制。两个内核重新启动后都读取了迁入的进度，Ryubing 还在还原备份后读回原进度。 [原始样本与读档验证](Tests/switch-save-guest.md)
- 0.58.0 的 Eden 和 Ryubing 都从单人账户把原创进度复制给联机玩家 1。重新开房后客体读到计数 2 并写出 3，复制回单人并重启后读到 3 并写出 4。两次复制均备份目标原进度，并核对另一位玩家的存档。Ryubing 的玩家 2 曾停在诊断程序启动前，随后用同一对资料重跑，两位玩家均读回并写入各自进度。 [签名版实测](dist/Verification/Switch-Wireless-Save-Studio.log) · [Eden 联机读档](dist/Verification/Eden-Switch-Wireless-Save-Seeded-Guest.png)
- 39 个发行版本纳入本地文件识别目录，共有 316 个可追溯的哈希、卡带编号和 Title ID。可批量检查文件头并记录内核是否产出画面。编号匹配用于确认文件属于哪个版本。Switch 启动仍由所选模拟器完成。 [识别目录](Resources/PokemonCatalog.json) · [启动报告](dist/Verification/ROM-Audit.json)
- 0.48.0 用原创 Switch 卡带及安装包验证了本体编号识别，用开源扫雷和 2048 验证了 3DS 文件诊断及内置启动。 [签名版实测](dist/Verification/Game-Readiness-Studio.log) · [复测步骤](Tests/game-readiness.md)
- 0.49.0 在 Mac 文件选择器导入编号文件夹和旧版并列分卷，合并后与原创 XCI、NSP 逐字节一致。Eden 和 Ryubing 均从游戏库启动并显示了各自样本读取的 RomFS 内容。缺少中间分卷或尾部数据范围时会提示错误。另用 4,299,096,062 字节的原创测试镜像核对了大文件合并的 SHA-256。 [签名版实测](dist/Verification/Switch-Split-Backup-Studio.log) · [复测步骤](Tests/switch-split-backups.md)
- 0.50.0 从游戏库采用了原创 GB／GBC 联机和 GBA 联机的两份卡带存档。单人重开后，两边客体从各自的 SRAM 读到了联机阶段写入的数据。签名版也验证了恢复采用前进度与切回联机进度。 [签名版实测](dist/Verification/Cable-Save-Adoption-Studio.log) · [操作与复测](Tests/cable-save-adoption.md)
- 0.51.0 用原创双卡样本验证了 DS Flash 和 GBA SRAM 写回、两份进度同时采用、重启后各自单人读回，以及成对恢复和切回。另用 128 KiB Flash 诊断覆盖 GBA 双存储区的写回与冷启动重读。 [签名版实测](dist/Verification/Slot2-Paired-Adoption-Studio.log) · [操作与复测](Tests/slot2-paired-adoption.md)
- 0.52.0 的 DS 下载游玩接收端实测以双卡采用后的来源 DS 存档启动，确认了起始文件摘要，并读到第一段写入的标记。第二段写入后，来源 DS 单人启动读回两段数据。签名版验证了三款游戏一起恢复和切回，也验证了按相反顺序逐段恢复。 [签名版实测](dist/Verification/DS-Migration-Chain-Studio.log) · [操作与复测](Tests/ds-migration-chain.md)
- 39 个商业版本尚无逐款运行记录。完成单个版本的验收需要玩家自备对应版本的游戏文件。Switch 的零售环境在所选模拟器中配置。 [Azahar 文件说明](https://github.com/azahar-emu/azahar/wiki/Dumping-Games) · [Eden 使用说明](https://eden-emu.dev/) · [Ryubing 使用说明](https://docs.ryujinx.app/guides/setup-guide/)

## 验收条件

1. 记录作品、地区、文件 SHA-256、模拟内核构建和 Mac 型号。通过正常游戏库操作导入并启动，自新档进入可操作的游戏场景。
2. 实际移动、打开菜单并打一场对战。确认画面、声音和按键正常，记录持续卡顿或明显图形问题。DS 和 3DS 同时验证适用的双屏和下屏触控。
3. 在游戏内保存，退出应用或外置模拟器，再从游戏库打开并读取存档。确认角色位置和进度一致。具有昼夜或定时机制的版本另测时钟。
4. 对应用内运行且内核提供状态接口的版本，检查即时存档的恢复、快进和回溯。对 Switch 记录 Eden 的实际运行能力。需要交换、联网或跨世代迁移时，再记录对应游戏对和操作结果。
5. 第 1、2 世代的联机覆盖同世代交换、对战和符合游戏条件后的时空胶囊交换。第 2 世代另测「神秘礼物」的红外收发。有 MBC3 的卡带另外验证时间经过退出和重开后仍与各自进度匹配。第 7 世代《究极之月》还应在户外场景保存并读取即时存档，检查上屏完整恢复。 [GB／GBC 联机内核](https://docs.libretro.com/library/sameboy/) · [《究极之月》旧版报告](https://github.com/azahar-emu/azahar/issues/1293)
6. DS 的《黑》《白》《黑 2》《白 2》验证首场可结算经验的对战、打开和退出队伍菜单、跨场景加载，以及退出后读回游戏内存档。《黑／白》另测 C-Gear 的红外配对及切换无线后的交换与对战。《黑 2／白 2》另测 Unova Link 的钥匙传送。 [DS-Homebrew 的场景记录](https://github.com/DS-Homebrew/nds-bootstrap/issues/233) · [任天堂开发者访谈](https://iwataasks.nintendo.com/interviews/ds/pokemon-black-white/0/2/) · [《白 2》操作手册](https://csassets.nintendo.com/noaext/image/private/t_KA_PDF/DS_pokemon_white_2#page=5)
7. GBA 的《火红》《叶绿》《绿宝石》在符合游戏条件后，分别验证无线适配器发现、交换、对战和退出重开后的存档。包括同版和两种不同作品的配对。 [任天堂《火红》《叶绿》说明](https://www.nintendo.co.jp/n08/bprj/wa/index.html) · [《绿宝石》原版手册](https://www.videogamemanual.com/gba/Pokemon%20-%20Emerald%20Version%20%28USA%29.pdf#page=55)
8. GBA 日版的《红宝石／蓝宝石》《火红／叶绿》和《绿宝石》分别验证对应的 e-Reader+ 卡片，确认扫描后能在游戏里使用活动内容，并在退出重开后保留。 [《红宝石／蓝宝石》卡片说明](https://www.pokemon.co.jp/game/other/eplus-2/?inc=other) · [《火红／叶绿》卡片说明](https://www.pokemon.co.jp/game/other/eplus-fl/) · [《绿宝石》卡片说明](https://www.nintendo.co.jp/n08/bpej/card/index.html)
9. 3DS 的《太阳／月亮》《究极之日／究极之月》验证游戏内读入对应二维码及岛屿扫描。《欧米伽红宝石／阿尔法蓝宝石》验证秘密基地二维码及游戏内登记。 [《太阳／月亮》扫码说明](https://www.pokemon.co.jp/ex/sun_moon/collect/160602_02.html) · [《究极之日》手册](https://www.nintendo.co.jp/data/software/manual/295826.pdf#page=25) · [《欧米伽红宝石》秘密基地手册](https://www.nintendo.com/eu/media/downloads/games_8/emanuals/nintendo_3ds_2/pok_mon_omega_ruby/ElectronicManual_Nintendo3DS_PokemonOmegaRuby_EN.pdf#page=50)
10. 《X／Y》《欧米伽红宝石／阿尔法蓝宝石》在 Pokémon-Amie 的表情环节验证内侧相机能识别连续变化的表情。 [《Y》操作手册](https://www.nintendo.com/eu/media/downloads/games_8/emanuals/nintendo_3ds_2/pok_mon_y/ElectronicManual_Nintendo3DS_PokemonY_en.pdf#page=66) · [《欧米伽红宝石》操作手册](https://csassets.nintendo.com/noaext/image/private/t_KA_PDF/manual-3DS-pokemon-omega-ruby-version-en?_a=DATC1RAAZAA0#page=36)
11. 第 5 世代另用含完整 DSi 区域的卡带备份启动独立 DSi 模式，核对存档读回。《黑／白》在实况转播器中验证两端的内侧相机和麦克风。《黑 2／白 2》还需验证实况转播器里的联机小游戏。 [任天堂开发者访谈](https://www.nintendo.com/es-es/Iwata-pregunta/Iwata-pregunta-Pokemon-Edicion-Negra-y-Pokemon-Edicion-Blanca/3-Mas-conexion-mas-diversion/3-Mas-conexion-mas-diversion-210098.html) · [《白 2》操作手册](https://csassets.nintendo.com/noaext/image/private/t_KA_PDF/DS_pokemon_white_2#page=8)

12. 《Let’s Go！皮卡丘／伊布》用同屏双 Joy-Con 验证玩家 2 挥动加入和离开；另外测试两人移动、对战指令和协同投球。 [任天堂同屏玩法](https://en-americas-support.nintendo.com/app/answers/detail/a_id/42579/p/989/c/950) · [宝可梦官方玩法说明](https://pokemonletsgo.pokemon.com/en-us/how-to-play/)

## 官方试玩

- 《Let's Go！皮卡丘》和《Let's Go！伊布》共用一份免费的初代 Switch 试玩，可在常磐森林捕捉野生宝可梦、挑战训练家和与搭档互动。可在 Switch 的 Nintendo eShop 下载，也可登录任天堂账号后从官网发送到自己的 Switch。联机对战、交换和正式版进度均需使用对应的正式版。 [任天堂日版试玩说明](https://www.nintendo.com/jp/topics/article/5d458589-2a9d-11e9-b104-0a6d14145cb1) · [任天堂试玩入口](https://www.nintendo.com/us/store/products/pokemon-lets-go-pikachu-switch/)
- 3DS 的《欧米伽红宝石／阿尔法蓝宝石》特别体验版有捕捉大钢蛇的任务，《太阳／月亮》特别体验版可使用小智的甲贺忍蛙。日本任天堂于日本时间 2023 年 3 月 28 日停止 3DS eShop 购买服务，试玩也停止下载和重新下载。此前已下载并留在主机上的试玩仍可运行。 [《欧米伽红宝石／阿尔法蓝宝石》官方说明](https://www.pokemon.co.jp/ex/oras/campaign/20141114_01.html) · [《太阳／月亮》官方说明](https://www.pokemon.co.jp/ex/sun_moon/topics/161004_01.html) · [日本任天堂服务公告](https://support.nintendo.com/jp/information/2022/0216.html) · [试玩下载说明](https://www.nintendo.com/au/support/articles/wii-u-and-nintendo-3ds-eshop-discontinuation/)
- 任天堂在 2025 年世界锦标赛提供了《传说 Z-A》Switch 2 版及《朱／紫》的现场试玩。本清单验收《传说 Z-A》时使用初代 Switch 正式版。 [任天堂现场试玩说明](https://services.prod1.event-service.nintendo.com/images/50d23a42-686b-473e-92a1-e974ba1e02e7.pdf)

以上是任天堂主机上的试玩渠道。Mac 上的逐款验收仍需要玩家提供对应的游戏备份，下面 39 个正式版本均待本机验收。

## 版本清单

表中的扩展名是常用输入。GB／GBC `.gb` 文件也会按卡带头自动归类，3DS 和 Switch 的完整输入格式见 [平台说明](ModernPlatforms.md)。

| 世代 | 发行版本 | 原版平台 | 常用文件 | 本机验收 |
|---|---|---|---|---|
| 1 | 宝可梦 红 | GB | `.gb` | 待验收 |
| 1 | 宝可梦 绿 | GB | `.gb` | 待验收 |
| 1 | 宝可梦 蓝 | GB | `.gb` | 待验收 |
| 1 | 宝可梦 皮卡丘（黄版） | GB | `.gb` | 待验收 |
| 2 | 宝可梦 金 | GBC | `.gbc` | 待验收 |
| 2 | 宝可梦 银 | GBC | `.gbc` | 待验收 |
| 2 | 宝可梦 水晶 | GBC | `.gbc` | 待验收 |
| 3 | 宝可梦 红宝石 | GBA | `.gba` | 待验收 |
| 3 | 宝可梦 蓝宝石 | GBA | `.gba` | 待验收 |
| 3 | 宝可梦 火红 | GBA | `.gba` | 待验收 |
| 3 | 宝可梦 叶绿 | GBA | `.gba` | 待验收 |
| 3 | 宝可梦 绿宝石 | GBA | `.gba` | 待验收 |
| 4 | 宝可梦 钻石 | DS | `.nds` | 待验收 |
| 4 | 宝可梦 珍珠 | DS | `.nds` | 待验收 |
| 4 | 宝可梦 白金 | DS | `.nds` | 待验收 |
| 4 | 宝可梦 心金 | DS | `.nds` | 待验收 |
| 4 | 宝可梦 魂银 | DS | `.nds` | 待验收 |
| 5 | 宝可梦 黑 | DS | `.nds` | 待验收 |
| 5 | 宝可梦 白 | DS | `.nds` | 待验收 |
| 5 | 宝可梦 黑 2 | DS | `.nds` | 待验收 |
| 5 | 宝可梦 白 2 | DS | `.nds` | 待验收 |
| 6 | 宝可梦 X | 3DS | `.cci` | 待验收 |
| 6 | 宝可梦 Y | 3DS | `.cci` | 待验收 |
| 6 | 宝可梦 欧米伽红宝石 | 3DS | `.cci` | 待验收 |
| 6 | 宝可梦 阿尔法蓝宝石 | 3DS | `.cci` | 待验收 |
| 7 | 精灵宝可梦 太阳 | 3DS | `.cci` | 待验收 |
| 7 | 精灵宝可梦 月亮 | 3DS | `.cci` | 待验收 |
| 7 | 精灵宝可梦 究极之日 | 3DS | `.cci` | 待验收 |
| 7 | 精灵宝可梦 究极之月 | 3DS | `.cci` | 待验收 |
| 7 | 精灵宝可梦 Let's Go！皮卡丘 | Switch | `.xci`、`.nsp` | 待验收 |
| 7 | 精灵宝可梦 Let's Go！伊布 | Switch | `.xci`、`.nsp` | 待验收 |
| 8 | 宝可梦 剑 | Switch | `.xci`、`.nsp` | 待验收 |
| 8 | 宝可梦 盾 | Switch | `.xci`、`.nsp` | 待验收 |
| 8 | 宝可梦 晶灿钻石 | Switch | `.xci`、`.nsp` | 待验收 |
| 8 | 宝可梦 明亮珍珠 | Switch | `.xci`、`.nsp` | 待验收 |
| 8 | 宝可梦传说 阿尔宙斯 | Switch | `.xci`、`.nsp` | 待验收 |
| 9 | 宝可梦 朱 | Switch | `.xci`、`.nsp` | 待验收 |
| 9 | 宝可梦 紫 | Switch | `.xci`、`.nsp` | 待验收 |
| 9 | 宝可梦传说 Z-A | Switch | `.xci`、`.nsp` | 待验收 |
