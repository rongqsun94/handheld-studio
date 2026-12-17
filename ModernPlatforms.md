# 3DS 和 Switch 兼容性

在这台 Apple 芯片 Mac 上，3DS 可以按游戏选择内置软件渲染或独立 Azahar。Switch 支持在每款游戏上单独选择 Eden 或 Ryubing。两个 Switch 模拟器分别管理存档、控制器和图形设置。 [Azahar 发行页](https://github.com/azahar-emu/azahar/releases/latest) · [Eden 发行页](https://git.eden-emu.dev/eden-emu/eden/releases) · [Ryubing 发行页](https://git.ryujinx.app/projects/Ryubing/releases/tag/1.3.3)

## 安装位置和输入格式

| 平台 | 接收的文件 | 外置程序查找位置 |
|---|---|---|
| 3DS | `.3dsx`，已解密的 `.3ds`、`.cci`、`.cxi`，Azahar 的 `.bcci`、`.bcxi`。完全解密的 `.cia`、`.zcia` 本体及试玩版由内置 Azahar 安装。 | `Azahar.app` |
| Switch | `.nro`、`.nsp`、`.xci`、`.nca`、`.nso`。导入 `.nsz` 后以 `.nsp` 启动，导入 `.xcz` 后以 `.xci` 启动。零售软件使用玩家在所选模拟器配置的主机资源。 | `eden.app` 或 `Ryujinx.app` |

可在 App 内指定这些 `.app` 的位置。自动查找时依次检查 `~/Library/Application Support/Handheld Studio/Engines`、主程序旁的 `Engines` 目录、应用内附带的引擎和常用的 Applications 目录。命令行验证可通过 `HANDHELD_STUDIO_AZAHAR_APP` 和 `HANDHELD_STUDIO_EDEN_APP` 指定完整 `.app` 路径。Eden 的 ARM64 0.2.1 原始应用已保存在本地 `dist/Engines/eden.app`，也是本机一体包采用的来源。 [Azahar 文件格式说明](https://github.com/azahar-emu/azahar/wiki/Dumping-Games) · [Eden 命令行说明](https://github.com/eden-emulator/mirror/blob/master/docs/user/CommandLine.md)

右键 3DS 游戏，在「此游戏的启动方式」中选择「自动（内置优先）」「独立 Azahar」或「Azahar 2126.2」。2126.2 使用 `System/Azahar 2126.2` 下独立的设置和游戏存档，首次运行默认使用 Vulkan。2126.2 是修复此项安全问题的首个官方版本。随应用附带的独立 Azahar 会从 macOS 用户缓存启动，方便直接从桌面目录运行 Handheld Studio。 [游戏库](dist/Verification/Handheld-3DS-Launch-Mode.png) · [2126.2 发行说明](https://github.com/azahar-emu/azahar/releases/tag/2126.2) · [官方安全公告](https://github.com/azahar-emu/azahar/security/advisories/GHSA-h74v-5mw8-qg8r)

右键选择「检查 3DS 游戏文件」可以查看容器状态。有数据时会显示 Title ID、产品编号和版本。加密的卡带或软件包需要已解密备份。CIA 或 ZCIA 本体和试玩版可直接导入，也可从 ZIP 导入。首次点击游戏卡片时，工作台会核对 Title ID 和内容哈希，再安装到该游戏的内置 Azahar SD 卡。安装后可以从原游戏卡片继续打开，移动原软件包也能保留启动和进度。 [CIA 复测](Tests/3ds-compression.md#cia-本体安装) · [可执行样本](dist/Verification/Handheld-3DS-Executable-Backup.png) · [Azahar 备份文档](https://github.com/azahar-emu/azahar/wiki/Dumping-Games)

使用内置播放器时，右键游戏选择「内置 3D 分辨率」，可选原始、Vulkan 2× 或 Vulkan 3×。设置保存在 Handheld Studio 游戏库。软件和 Vulkan 内核使用同一份游戏内存档，并通过了双向即时存档验证。 [内置版测试](Tests/azahar-vulkan-native.md)

对于能读到 Title ID 的 3DS 游戏，右键选择「管理 3DS 材质包」，导入解压后的 Azahar 材质包文件夹。应用为这款游戏保存一份副本，支持 PNG、DDS、KTX 和 `pack.json`。可在同一窗口更换、停用或移除材质包。设置在下次内置启动时生效，原始分辨率下会使用 Vulkan 1×。 [Azahar 材质包格式](https://citra.azahar-emu.org/help/feature/custom-textures/) · [实测](Tests/azahar-textures.md)

内置 3DS 的「更多 → 作弊码」接受 Gateway 代码。每行输入两组 8 位十六进制，也可导入带有 `[名称]` 的 Azahar `.txt` 列表。导入的条目默认停用。工作台按游戏文件和当前更新保存代码，让回退到旧版本时找回对应的设置。 [Azahar 文本格式](https://github.com/azahar-emu/azahar/blob/2127.1.1/src/core/cheats/gateway_cheat.cpp) · [复测](Tests/azahar-cheats.md)

有 Title ID 的 3DS 卡带可以从右键菜单的「用 Azahar Vulkan 启动」直接选择原始、2×、3× 或 4× 3D 内部分辨率。选择写入该 Title ID 的 Azahar 单游戏配置，供以后从 Azahar 启动时继续使用。独立 Azahar 和 2126.2 分别使用自己的设置和游戏内存档。上屏原始分辨率为 400×240，3× 时内部尺寸为 1200×720。 [Azahar 分辨率设置](https://github.com/azahar-emu/azahar/blob/2127.1.1/src/citra_qt/configuration/configure_enhancements.ui)

独立 Azahar 加载游戏后会把生效的渲染选项保存到全局配置。没有单独设置画质的其他游戏可能沿用该倍率。 [Azahar 载入游戏源码](https://github.com/azahar-emu/azahar/blob/2127.1.1/src/citra_qt/citra_qt.cpp)

从游戏库启动独立 Azahar 时，Handheld Studio 用 macOS 的文档打开接口发送选定的卡带文件。这条路径也适用于存放在桌面目录的卡带。 [Apple Launch Services](https://developer.apple.com/documentation/coreservices/launch_services)

右键 Switch 游戏，在「此游戏的启动内核」中选择 Eden 或 Ryubing。选择保存在当前游戏条目。随包的 Eden 0.2.1 保留原签名，从 macOS 用户缓存启动，避开桌面目录权限导致的卡死。Ryubing 1.3.3 的官方通用 macOS 应用位于 `dist/Engines/Ryujinx.app`。Ryubing 使用独立配置启动 `.nro`、可识别的独立 `.nso` 和自制 ExeFS `.nsp`。零售 `.xci` 和 `.nsp` 使用 Ryubing 的日常配置。 [Ryubing 官方设置说明](https://docs.ryujinx.app/guides/setup-guide/)

在侧栏打开「Switch 系统资料」，选择要检查的模拟器。窗口显示该模拟器实际使用的资料目录、`prod.keys` 和已注册固件文件的状态，也可直接打开资料目录或模拟器。放好玩家自备资料后，回到 Studio 会重新检查。固件版本、密钥有效性和游戏能否启动由模拟器在运行时验证。 [系统资料界面](dist/Verification/Handheld-Switch-System.png) · [Eden 设置说明](https://github.com/eden-emulator/mirror/blob/58c1e20ee58efa3900ba616207d460886214480b/docs/user/QuickStart.md) · [Ryubing 官方设置说明](https://docs.ryujinx.app/guides/setup-guide/)

Ryubing 的默认用户资料会逐个读取 `system` 中的密钥文件，缺少的文件可从 `~/.switch` 读取。0.82.0 将同一查找规则用于每游戏渲染倍率，游戏存档与账户仍写入日常资料。便携与自定义资料使用各自的 `system`。 [桌面复测](dist/Verification/Switch-Encrypted-Desktop.log)

右键 `.xci`、`.nsp` 或 `.nca` 可打开「检查 Switch 游戏文件」。XCI 检查卡带头、根分区表和 secure 分区内的文件范围，也支持带 0x1000 字节卡带起始区的镜像。NSP 检查文件表和数据范围。工作台从所选模拟器的本地系统资料读取 NCA 文件头，核对本体程序与包元数据的编号。独立 NCA 可显示程序编号。游戏版本及启动由所选模拟器检查。 [本体识别](dist/Verification/Handheld-Switch-Base-Inspection.png) · [截断提示](dist/Verification/Handheld-XCI-Truncated.png) · [NCA 格式](https://switchbrew.org/wiki/NCA_Format)

FAT32 导出的分卷也可直接导入。用 ⌘O 选择 `游戏.xci` 或 `游戏.nsp` 文件夹，也可选其中的 `00`、`01` 等分卷。并列分卷支持 `游戏.xc0`、`游戏.ns0`、`游戏.xci.00` 和 `游戏.nsp.00`。将同组文件放在一起。导入需要可容纳合并文件的本地空间，合并后的副本可在游戏卡片上选「在 Finder 显示」。 [新版分卷说明](https://github.com/DarkMatterCore/nxdumptool/issues/142#issuecomment-1774049632) · [旧版文件命名](https://github.com/oMaN-Rod/nxDumpFuse#supported-filename-formats) · [复测步骤](Tests/switch-split-backups.md)

用 ⌘O 或拖放导入 `.nsz`、`.xcz`，ZIP 里的压缩备份也能导入。工作台支持整段和分块压缩，保留源文件，在游戏库中使用还原的游戏副本。XCZ 的卡带分区表会重新生成。导入会检查包的结构和本地可用空间。 [NSZ 格式说明](https://github.com/nicoboss/nsz/tree/78a12fe652a1f5ea4a7d8d1ca1d3dab80df1b377) · [复测步骤](Tests/switch-card-images.md#压缩备份)

工作台的游戏卡片可以管理 Switch 更新和 DLC。本地通信测试应记录两边使用的游戏版本。Eden 和 Ryubing 也保留原生的管理入口。 [Eden 更新与 DLC 说明](https://github.com/eden-emulator/mirror/blob/58c1e20ee58efa3900ba616207d460886214480b/docs/user/InstallingUpdatesDLC.md) · [Ryubing 更新与 DLC 说明](https://github.com/Ryubing/docs/blob/main/docs/guides/setup-guide.md#managing-dlc)

## 本机测试台账

| 样本 | 操作 | 结果 |
|---|---|---|
| 3DS 开源 2048 1.1.1，`.3dsx` | 用 Azahar 2127.1.1 ARM64 libretro 核心的软件渲染运行。 | 收到 120 帧，双屏合成画面为 400 × 480。 |
| devkitPro 的贴图立方体与法线贴图场景 | 贴图立方体从打包游戏库进入独立 Azahar 2126.2，法线贴图用独立 2127.1.1 验证。内置软件渲染对两个场景分别跑帧、保存并恢复。 | 两个独立窗口均用 Vulkan 运行，实时状态栏显示约 60 FPS。两个内置场景各收到 180 帧，12 个采样画面均不同。读取快照后，每个场景连续 31 帧的上屏取样像素均与原动画一致。 [2126.2 Vulkan](dist/Verification/Azahar-2126-PICA.png) · [2127.1.1 Vulkan](dist/Verification/Azahar-2127-PICA.png) · [软件渲染报告](dist/Verification/Azahar-PICA-Audit.json) · [样本源码](https://github.com/devkitPro/3ds-examples/tree/be2001fee08cf8ec7d3366e095e83f6f75da8942/graphics/gpu) |
| 3DS 原创诊断和 devkitPro 立体示例 | 在内置 Azahar 切换 2D、红青 3D、左右双幅，调节原机立体深度并点击下屏。 | 样本提供的左右眼图像具有随深度变化的视差。红青合成与对应眼图的颜色通道一致，左右双幅的下屏仍能接收触点。 [签名版双幅画面](dist/Verification/Handheld-3DS-Stereo-SideBySide.png) · [逐像素复测](Tests/azahar-stereo.md) |
| Switch 开源 2048 1.1.0，`.nro` | 通过 Handheld Studio 的启动接口传给 Eden 0.2.1。新测试配置中的密钥提示选择 No，然后向游戏发送方向键。 | MoltenVK 显示约 60 FPS，游戏成功合并方块，分数从 0 变为 4。 |
| Switch 开源 2048 1.1.0，`.nro` | 用 Ryubing 1.3.3 的游戏窗口在独立配置运行，再输入方向键。 | Apple M2 Max 上通过 Vulkan 渲染。开源样本分数从 0 变为 4。 [Ryubing 实测截图](dist/Verification/Ryubing-input.png) |
| Switch 原创六轴诊断，`.nro` | 从签名版以右 Joy-Con 和掌机两种模式启动 Eden 0.2.1。用鼠标拖动瞄准、点击回正和挥动，再按键盘上的游戏 A 键。 | 两种模式都读到了加速度和角速度的变化，挥动结束后回到中立，实际键盘输入仍进入游戏。 [体感面板](dist/Verification/Handheld-Switch-Motion.png) · [掌机数据](dist/Verification/Eden-Motion-Handheld.png) · [复测步骤](Tests/switch-motion.md) |
| Switch 原创 ExeFS 样本，未加密的 `.nsp` 和独立 `.nso` | 从打包游戏库分别用 Eden 0.2.1 和 Ryubing 1.3.3 打开同一 NSP。NSO 另由 Ryubing 启动。 | 三次均渲染了文字界面，按下 Switch A 后，计数从 0 变为 1。 [Eden NSP](dist/Verification/Eden-ExeFS-Input.png) · [Ryubing NSP](dist/Verification/Ryubing-ExeFS-Input.png) · [Ryubing NSO](dist/Verification/Ryubing-NSO-Input.png) · [样本复现](Tests/new-switch-homebrew.md#switch-exefs-包) |
| Switch 原创卡带和安装包 | 标准 XCI、带卡带起始区的 XCI 和标准 NSP 均包含原创 Program、Control 和 Application CNMT。 | Eden 的客体在三个输入中均读到 RomFS 文字。Ryubing 的原生加载器均读到同一作品、版本和 Title ID。 [复现与截图](Tests/switch-card-images.md) |
| Switch 原创压缩备份 | 还原整段压缩 NSZ、分块 NSZ、带 AES-CTR 的混合分块 NSZ 和分块 XCZ。 | 四份输出与原始备份的各成员逐字节相同。Eden 运行四份输出的客体并读出 RomFS 文字，Ryubing 的原生加载器四次均完成加载。 [验证记录](dist/Verification/Switch-Compressed-Backups.log) |
| Switchbrew 本地无线示例，`.nro` | 从打包的 Studio 游戏库打开两个专用 Eden 窗口，加入同一个本机房间，使用示例的建网、扫描和方向键操作。 | 两端保持 Vulkan 渲染。主机收到上方向键消息，客机收到左方向键消息。 [房间](dist/Verification/Switch-LDN-Room.png) · [主机](dist/Verification/Switch-LDN-Host.png) · [客机](dist/Verification/Switch-LDN-Client.png) |
| 3DS 开源 2048 与扫雷 | 用修补版 Azahar 重复保存和恢复即时存档，并按键改变《2048》的棋盘后再次恢复。 | 通过应用桥接的测试中完成 24 次恢复，12 次《2048》的棋盘像素与按键前一致。恢复耗时约 0.6–0.8 秒。 |
| 3DS 官方工具链的 UDS 自制示例 | 用独立的 `Azahar UDS.app` 启动两个隔离客体，在 Mac 的回环房间内完成发现与连接。 | 原样示例读取到 20 字节应用数据，随后双方分别收到对方发来的 4 字节数据。 [主机](dist/Verification/3DS-UDS-Fixed-Host.png) · [客户端](dist/Verification/3DS-UDS-Fixed-Client.png) |

两个《2048》样本来自作者发布页。Switch 的启动前后画面保存在 `dist/Verification/Eden-start.png` 与 `dist/Verification/Eden-input.png`。 [3DS 样本](https://github.com/0rientd/2048-port-3ds/releases/tag/v1.1.1) · [Switch 样本](https://github.com/BernardoGiordano/2048/releases/tag/1.1.0)

可通过 `./Scripts/check-azahar-states.sh` 和 `swift Tests/verify-switch-launch.swift --run` 复测。后一个命令从打包 App 启动，在独立配置里检查游戏库记录、Eden 日志和正在渲染的窗口。 [公开零售版兼容性记录](UpstreamCompatibility.md)

`./Scripts/check-azahar-pica.sh` 使用锁定的 devkitPro 工具链复建两个公开 3D 样本，并调用打包版的启动审计和即时存档测试。脚本使用 Lima 运行工具链。 [复测脚本](Scripts/check-azahar-pica.sh)

Ryubing 的打包版启动检查是 `swift Tests/verify-ryubing-launch.swift --run`。它验证游戏库保存的启动方式、独立自制程序配置和正在运行的 2048 窗口。Eden 的公开触屏样本还验证了起始触点与拖动后的新坐标。 [Eden 触屏证据](dist/Verification/Eden-Touch-Drag.png) · [Switchbrew 样本与图形测试](Tests/new-switch-homebrew.md)

在侧栏点 Azahar，可以为独立运行和联机选择 `dist/Engines/Azahar UDS.app`。该构建使用软件渲染，适合复测 UDS。官方发布版 Azahar 仍可选用于硬件渲染。 [UDS 修复与复现](Tests/azahar-uds-fix.md)

## Switch 内部渲染倍率

选中游戏，在游戏库底部或右键菜单的「内部倍率」选择 1×、2×、3×、4×，或「沿用模拟器」。每个游戏可以为 Eden 和 Ryubing 分别保存设置。倍率在从游戏库单人启动时生效，也适用于从同一入口启动的 Eden 体感游戏。独立联机环境使用自己的设置。 [Eden 倍率定义](https://github.com/eden-emulator/mirror/blob/58c1e20ee58efa3900ba616207d460886214480b/src/common/settings_enums.h#L145) · [Ryubing 倍率说明](https://docs.ryujinx.app/guides/setup-guide/)

Eden 和 Ryubing 的桌面启动使用本次游戏的临时画质设置，原有存档、更新和模组继续从原资料目录读写。Ryubing 的自制程序启动直接传入倍率。首次使用桌面 Ryubing 的预设前，先打开一次模拟器生成原生设置。便携版 Eden 的倍率在其游戏属性中管理。 [实测记录](Tests/switch-graphics.md)

Eden 图形修复版在稳定版 0.2.1 上加入 GPU 宏指令崩溃和直接触点拖动的修复。当前构建需要 Apple 芯片和 macOS 27.2 或更新版本。在「Eden 应用」勾选「为此游戏启用图形修复版」，以后从游戏库以 Eden 单人或体感启动时均会使用修复版。「用图形修复版启动」可临时试用一次。两种构建须指向同一系统和存档资料目录。 [图形样本复测](Tests/eden-macro.md) · [触点驱动复测](dist/Verification/Eden-Input-Native.log)

从 0.66.0 起，随包的 Eden 默认修复版、图形修复版和联机版都会检查着色器缓存的记录。检测到空记录、截断或阶段不匹配时，从当前游戏的着色器数据重新编译。有效的旧缓存仍可以直接读入。 [缓存恢复实测](dist/Verification/Eden-Pipeline-Cache-Recovery.log)

## Switch 模组

右键 Switch 游戏卡片打开「管理 Switch 模组」，选择模拟器并核对自动填入的 16 位 Title ID。未加密的标准 ExeFS `.nsp` 也可从其元数据读取 Title ID。需要手填时，可从模拟器的游戏详情或模组目录核对，Studio 按游戏和模拟器分别记住所用编号。每个模组使用自己的文件夹，里边直接放 `romfs`、`exefs` 或 `cheats`。安装会复制这些层。同名目录会提示换名。 [Eden 模组说明](https://github.com/eden-emulator/mirror/blob/master/docs/user/Mods.md) · [Ryubing 模组说明](https://docs.ryujinx.app/guides/setup-guide/#managing-mods)

Eden 使用其有效的 `load` 路径，Ryubing 使用该游戏启动配置下的 `mods/contents`。停用会把文件夹移出模拟器扫描的目录，恢复会移回。游戏重启后重新读取模组。模拟器自身的启用选项和模组要求的游戏版本仍适用。 [模组界面](dist/Verification/Handheld-Switch-Mods.png) · [本机实测与复现](Tests/switch-mods.md)

## Switch 游戏更新

右键标准 XCI 或含 NCA 的 NSP 游戏，打开「管理 Switch 游戏更新」。选模拟器并核对本体 Title ID，再用「添加更新包」选择 NSP、XCI、NSZ 或 XCZ。选中要运行的包，点「应用」，然后用同一个模拟器重新启动游戏。直接登记的 NSP 或 XCI 应留在原位置。 [Eden 更新说明](https://github.com/eden-emulator/mirror/blob/58c1e20ee58efa3900ba616207d460886214480b/docs/user/InstallingUpdatesDLC.md) · [Ryubing 更新说明](https://docs.ryujinx.app/guides/setup-guide/#managing-game-updates)

添加、保存以及从游戏库启动时，工作台使用当前模拟器的系统资料核对可读的 NCA 元数据编号。可明确识别为本体、纯 DLC 或其他游戏更新的文件会被拦下。原始 NSP 或 XCI 的头部暂时无法核对时，所选模拟器会在启动时检查。NSZ 和 XCZ 则在添加时核对内容编号并还原，在应用数据目录的 `Imported Switch Add-Ons` 中保存本机副本。添加更新和 DLC 不会创建游戏卡片。 [NCA 格式](https://switchbrew.org/wiki/NCA) · [CNMT 格式](https://switchbrew.org/wiki/CNMT) · [更新管理复测](Tests/switch-update-guest.md)

Eden 可以跟随模拟器配置、仅启动本体，或在本次启动时使用选定的更新包。后两种选择使用临时配置，沿用已有的存档目录。指定更新时，Eden 可继续读取外部目录中与该游戏匹配的 DLC。独立 DLC 直接从原位置读取。如果外部 NSP 或 XCI 中同时有更新，工作台会把其中的 DLC 内容和对应票据写入本次启动的临时包。便携版 Eden 的更新仍在其 Add-Ons 界面管理。Ryubing 使用自己的每款游戏更新清单。退出 Ryubing 后，可以选用某个更新或清除当前选择，已登记的其他包仍可再次选择。 [原创本体与两个更新包的复现](Tests/switch-update-guest.md) · [外部合包复测](dist/Verification/Eden-Mixed-DLC.log)

## Switch DLC

右键游戏卡片，打开「管理 Switch DLC」。选定模拟器后，工作台会尝试从本体读取 Title ID。也可以手动核对后填入。用「添加 DLC 包」选择 NSP、XCI、NSZ 或 XCZ，工作台借助该模拟器的本地系统资料检查内容编号。确认设置后，所选模拟器会从登记位置加载数据。压缩包在核对后还原成独立副本，原文件可保留在任意位置。

Eden 按包勾选。「同时加载所选包」会在启动时读入勾选的单独 DLC 包，也允许读取原先安装的 DLC。选定的游戏更新可以一起启动。「关闭全部 DLC」在本次启动中停用这一款游戏的所有 DLC。便携版 Eden 在其 Add-Ons 管理。Ryubing 按包列出每一项 DLC，退出模拟器后可逐项勾选并应用。 [原创 DLC 样本与复现](Tests/switch-dlc-guest.md)

Switch 双窗联机可勾选「沿用 Eden 的更新和 DLC」。每位玩家使用所选游戏在工作台保存的 Eden 选项，房间页显示各自所选的更新包和 DLC。无论如何选择更新和 DLC，开房时都要通过存档目录隔离检查。首次导入系统资料时，可以先关掉这项选项，再分别配置两个 Eden 窗口。

Ryubing 双窗的「沿用 Ryubing 的更新和 DLC」从单人的原生资料读取每款游戏选中的更新及已启用的 DLC。两个窗口都退出后，联机目录恢复原来保存的选择。 [Ryubing 双窗操作与复测](Tests/ryubing-ldn.md)

## Switch 游戏内存档

在两边运行同一款游戏并各建一次存档，然后退出模拟器。右键游戏卡片打开「迁移 Switch 游戏内存档」，核对本体的 16 位 Title ID，再选择来源和目标账户。工作台会尝试从已配置的模拟器资料自动读取编号，也支持手填。Eden 使用实际配置的存档目录，Ryubing 通过账户元数据查找该游戏的存档。两种流程都只处理独立的普通账户存档。 [Eden 存档路径实现](https://github.com/eden-emulator/mirror/blob/58c1e20ee58efa3900ba616207d460886214480b/src/core/file_sys/savedata_factory.cpp) · [Ryubing 存档目录实现](https://git.ryujinx.app/projects/Ryubing/src/tag/1.3.3/src/Ryujinx/Common/ApplicationHelper.cs)

复制会保留来源。覆盖前把目标进度存入该游戏的「Switch Save Backups」，再整体替换目标的游戏文件。恢复时在「来源」选相应备份，界面会优先选中原账户。打包版已用原创 XCI 完成双向复制，两个内核重新启动后都读到了新进度。还原 Ryubing 的初次备份后，重开游戏读到了原来的计数 1。 [迁移界面](dist/Verification/Handheld-Switch-Save-Transfer.png) · [样本与复现](Tests/switch-save-guest.md)

## 3DS 游戏内存档

先在游戏内保存并退出，再右键游戏卡片打开「迁移 3DS 游戏内存档」。内置 Azahar、当前独立 Azahar 和随包的 Azahar 2126.2 都可直接选为来源或目标。工作台读取当前独立版的存储配置，包括其自定义 SDMC 目录。也可分别为来源和目标选择包含 `Nintendo 3DS` 文件夹的 SDMC 目录。 [存档路径复测](Tests/azahar-save-routing.md)

复制按游戏的完整 Title ID 定位普通存档及其格式资料。覆盖前会把目标进度保存在该游戏的 `3DS Save Backups` 下，也可从「来源」选已有备份恢复。来源和目标指向同一份存档时会提示。如果旧版把同一 Title ID 的存档写到了其他游戏的内置目录，来源菜单也会列出那些目录。 [Azahar 的存档结构](https://github.com/azahar-emu/azahar/blob/2127.1.1/src/core/file_sys/archive_source_sd_savedata.cpp) · [上游路径问题](https://github.com/azahar-emu/azahar/issues/2694)

迁移适用于可以读取基础 Title ID 的 NCCH 游戏，涵盖常见的 `.cci`、`.3ds` 和 `.cxi`，范围是普通游戏内存档。即时存档、额外数据、更新和 DLC 使用各自的目录。 [Azahar 存档导出说明](https://github.com/azahar-emu/citra-web-archive-shared-hugo-scripts/blob/master/wiki/wiki/Dumping-Save-Data-from-a-3DS-Console.md)

从 0.65.0 起，打开过的本地无线组合会在迁移窗口里显示玩家档位。先开一次对应的游戏组合并退出两扇 Azahar 窗口。右键想迁移的游戏，在「迁移 3DS 游戏内存档」选择单人来源和对应玩家目标。同一款游戏双开时也可以分别选择玩家 1 或玩家 2。之后如需采用联机进度，把该玩家选为来源、单人档位选为目标。目标原有进度会列在「来源」的备份中，可选择原来的档位或另一个档位恢复。

本机原创 CCI 样本从内置 Azahar 保存进度 1，独立 Azahar 2126.2 读到 1 并保存为 2。迁回后重新打开内置 Azahar，读到 2，备份文件仍为 1。两个公开 3D 场景也在修复前后的签名内核之间分别双向读取了即时存档，124 帧的上屏取样均一致。 [独立版读档](dist/Verification/Azahar-3DS-Save-Loaded.png) · [迁移和备份](dist/Verification/Handheld-3DS-Save-Transfer.png) · [内置版重新读档](dist/Verification/Handheld-3DS-Save-Restored.png) · [游戏内存档复测](Tests/build-azahar-save-fixture.sh)

## 3DS 游戏更新

右键已识别本体 Title ID 的 3DS 游戏，选择「管理 3DS 游戏更新」。选择内置 Azahar、兼容版 2126.2、独立 Azahar 或自选 SD 卡后，可以安装已解密的更新 CIA。工作台核对本体和更新编号以及包中内容的 SHA-256。各个 Azahar 存储有独立的已启用版本和备份。

更换或停用更新前，工作台会保存当前更新。可从列表启用任一备份，或用「切回本体」停用当前更新。内置版的即时存档按更新内容区分，本体继续使用旧栏位。界面里的包版本取自 TMD，可能和游戏标题画面显示的版本不同。 [Azahar 更新加载实现](https://github.com/azahar-emu/azahar/blob/2127.1.1/src/core/loader/ncch.cpp) · [3DS 更新测试与复现](Tests/azahar-update-guest.md)

3DS 本地无线窗口默认沿用每款游戏在单人启动方式下启用的更新。工作台在启动前将更新内容同步到两份独立联机 SDMC，房间页显示两位玩家的包版本。「切回本体」以后再开同一组联机窗口，也会沿用本体。替换前会保留联机目录原有的更新备份。若想继续使用联机目录里已有的版本，可以关掉「沿用单人游戏的更新」。 [联机更新实测](Tests/azahar-link-update-guest.md)

## 截图中的零售游戏

| 官方平台 | 截图中的游戏 | 本机验证进度 |
|---|---|---|
| 3DS | X、Y、欧米伽红宝石、阿尔法蓝宝石 | 格式样本已运行，零售版本待逐款验证。 |
| 3DS | 太阳、月亮、究极之日、究极之月 | 格式样本已运行，零售版本待逐款验证。 |
| Switch | Let's Go！皮卡丘、Let's Go！伊布 | 平台样本已运行，零售版本待逐款验证。 |
| Switch | 剑、盾 | 平台样本已运行，零售版本待逐款验证。 |
| Switch | 晶灿钻石、明亮珍珠 | 平台样本已运行，零售版本待逐款验证。 |
| Switch | 宝可梦传说 阿尔宙斯 | 平台样本已运行，零售版本待逐款验证。 |
| Switch | 朱、紫 | 平台样本已运行，零售版本待逐款验证。 |
| Switch | 宝可梦传说 Z-A | 以原版 Switch 游戏验收。Eden 曾记录此作的图形修复，本机零售版本待验证。 |

《火红》《叶绿》在截图中各算一款，原版走 GBA 内核。任天堂后来也发售了 Switch 版。Eden 面向初代 Switch，《宝可梦传说 Z-A Nintendo Switch 2 Edition》是另一发行规格。 [宝可梦官方软件目录](https://www.pokemon.co.jp/game/) · [《Z-A》商品信息](https://www.pokemon.co.jp/ex/legends_z-a/sc/lineup/250722_01/) · [Eden 发行说明](https://git.eden-emu.dev/eden-emu/eden/releases)

零售验收按作品和区域记录启动、实际游玩、读写存档、图形异常与帧率。开源样本已经给出了文件路由、游戏渲染和键盘输入的运行证据。

### Switch 游戏内的本地通信

0.43.0 支持在同一台 Mac 上用 Ryubing 启动两个独立的游戏窗口。选择「Ryubing 本地无线联机」后，工作台会配置两边接入同一个私有 RyuLDN 房间。首次建立玩家目录时复制可用的单人系统资料。以后用同一组游戏再次联机，会继续使用两位玩家各自的资料和存档。 [操作与本机实测](Tests/ryubing-ldn.md)

零售版联机验收要分别记录模拟器房间连接、游戏内发现和一场实际交换或对战。同一种游戏的两个玩家需使用各自的进度，并在游戏内解锁对应入口。以下入口按游戏官方说明整理。 [Eden 房间说明](https://git.eden-emu.dev/eden-emu/eden/src/tag/v0.2.1/docs/user/Multiplayer.md) · [Ryubing LDN 说明](https://github.com/Ryubing/docs/blob/main/docs/guides/ldn-guide.md)

| 游戏 | 游戏内入口 |
|---|---|
| Let's Go！皮卡丘／伊布 | 通信 → 和别人一起玩 → 附近玩家。双方选择相同的三个宝可梦图标。 [任天堂说明](https://en-americas-support.nintendo.com/app/answers/detail/a_id/42579) |
| 剑／盾 | Y-Comm → 本地通信 → 连接交换或对战。双方输入相同的八位密码。 [任天堂说明](https://en-americas-support.nintendo.com/app/answers/detail/a_id/48235) |
| 晶灿钻石／明亮珍珠 | 宝可梦中心楼上 → 联盟房间 → 本地房间。 [宝可梦官方说明](https://diamondpearl.pokemon.com/en-us/features/) |
| 传说 阿尔宙斯 | 祝庆村交换所 → 附近的人。双方输入相同的八位交换密码。 [任天堂说明](https://en-americas-support.nintendo.com/app/answers/detail/a_id/57750) |
| 朱／紫 | 宝可入口站 → 本地通信。可进入连接交换、连接对战或集友圈。 [任天堂说明](https://en-americas-support.nintendo.com/app/answers/detail/a_id/60279) |
| 传说 Z-A | 连接游玩 → 附近玩家。双方须使用相同游戏更新版本。 [任天堂说明](https://en-americas-support.nintendo.com/app/answers/detail/a_id/68627) |
