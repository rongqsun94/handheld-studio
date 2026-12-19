# 性能基线

在 Apple 芯片 Mac 的仓库根目录运行 `Scripts/check-performance.sh`。脚本校验公开样本，编译 Release 版 `HandheldAudit`，逐个执行 GBA《Varooom 3D》、DS《Quina》和 3DS《2048》《扫雷》，将 JSON 写到 `.build/performance`。内核默认从 `Cores/<架构>` 读取，也可用 `HANDHELD_PERF_CORE_DIR` 指定其他目录。存在 Azahar Vulkan 内核和 MoltenVK 时，另测《扫雷》Vulkan 2×。`HANDHELD_PERF_VULKAN_LIBRARY` 可指定该动态库。 [公开样本来源](../FIXTURES.md)

```bash
HANDHELD_PERF_FRAMES=600 HANDHELD_PERF_WARM_UP=120 Scripts/check-performance.sh

"$(swift build -c release --show-bin-path)/HandheldAudit" --performance \
  --frames 600 --warm-up 120 --scenario quina --interpreter \
  --core Cores/arm64/melondsds_clock_libretro.dylib .build/fixtures/quina.nds
```

每个场景使用新的临时存档目录。报告记录样本和核心的文件名、SHA‑256、核心版本、分辨率及输入序列版本。脚本优先选择应用使用的修补核心，另支持基础核心作 CI 复测。比较前后结果时应保留相同输入序列、样本、核心和测量帧数。《Quina》使用固定的下屏触控序列，《2048》提供无输入的参照，《扫雷》使用历史复测的方向键与 A 键序列。

- `coreFrame` 包含 `rb_run` 内的模拟和图形读回。`presentationCopy` 记录生成 `CGImage` 及适用双屏裁切的耗时。`presentationBytes` 是从核心输出交给 CPU 图像的源像素字节数。两路均以毫秒报告 p50、p95、p99 和最大值。
- `sampledVisualChanges` 比较连续画面的稀疏像素采样，`nonBlackFrameSamples` 用来辨别输出全黑。静态帧也可能反复收到视频回调。
- `coreAudioFrames` 是内核产生的立体声音频帧。离屏程序按最快速度推进，报告里的 `source` 为 `headless-unpaced`。扬声器播放、SwiftUI 菜单响应、实际显示间隔和文件写入需要运行 App 测量。
- 百分位使用最近 8,192 个样本，最大值覆盖完整会话。`stagesWithoutSamples` 标出没有得到样本的阶段。每个阶段同时提供总计数与抽样计数。

## Mac 离屏复测

2026 年 12 月 18 日在 Apple M2 Max、macOS 27.2.1 上，用本机修补核心分别预热 120 帧、测量 600 帧。下表是该次测量，耗时单位为毫秒。

| 样本 | 核心 p50 | 核心 p95 | 核心 p99 | 核心最大 | 图像准备 p95 | 非黑画面采样 |
|---|---:|---:|---:|---:|---:|---:|
| GBA《Varooom 3D》 | 0.865 | 1.068 | 1.367 | 2.248 | 0.055 | 596／600 |
| DS《Quina》解释器 | 0.966 | 4.873 | 5.091 | 8.208 | 0.103 | 597／600 |
| 3DS《2048》软件渲染，无输入 | 0.925 | 0.988 | 1.179 | 2.606 | 0.160 | 600／600 |
| 3DS《扫雷》软件渲染 | 1.254 | 240.392 | 274.936 | 305.115 | 0.261 | 465／600 |
| 3DS《扫雷》Vulkan 2× | 1.860 | 3.340 | 5.355 | 321.404 | 0.117 | 465／600 |

《扫雷》在同一输入序列下，软件渲染用了 47.39 秒，Vulkan 2× 用了 1.56 秒。软件路径的长帧主要出现在 `rb_run` 内，图像准备只占很小一段。Vulkan 也记录到了 321.404 ms 的单帧尖峰，复测时应同时看 p99 和最大值。 [历史长测记录](../SinglePlayerAcceptance.md#持续运行复测)

## Metal 呈现实验

运行 `Scripts/check-metal-presentation.sh`，用相同的像素缓冲比较 CoreGraphics 离屏绘制和 Metal 纹理上传、GPU 裁切。脚本逐像素核对输出，报告写到 `.build/performance/metal-presentation.json`。Apple M2 Max 上预热 100 帧、测量 600 帧，得到以下 p95，单位为毫秒。 [基准源码](../Scripts/check-metal-presentation.swift)

| 双屏输入 | CoreGraphics 离屏绘制 | Metal 从上传到完成 | Metal GPU 执行 |
|---|---:|---:|---:|
| DS 原始分辨率，256×384 | 0.255 | 0.299 | 0.015 |
| 3DS 3×，1200×1440 | 1.710 | 1.118 | 0.051 |

这些测量使用离屏目标，覆盖从 CPU 像素上传纹理的呈现路径。 [Vulkan 读回路径](../Sources/RetroBridge/RetroVK.c)

Apple 芯片 Mac 上单人运行 GB、GBC、GBA、原始分辨率 DS 和软件 3DS 时，播放界面使用与 iPad 共用的 Metal 软件帧呈现。核心用四个可复用的缓冲区交出 RGBA 像素，双屏共用一次纹理上传。截图、即时存档预览、录制和暂停时逐帧执行使用独立的 CPU 像素副本。软件 Metal 初始化或绘制失败时，该游戏会话切回 CoreGraphics，后台从持有的帧准备图片和双屏裁切。`HANDHELD_METAL_DISPLAY=0` 也可用来对照这条路径。

在 Apple 芯片 Mac 的桌面会话中，可以用实际播放器窗口复测软件平台。测试核对 Metal 提交和上传、普通播放期间的 CPU 拷贝次数、暂停时的回退画面、回退后继续播放，以及重新开局后再次启用 Metal。

```sh
env -u HANDHELD_METAL_DISPLAY HANDHELD_VERIFY_SOFTWARE_METAL=1 HANDHELD_PERF_REPORT=1 \
    swift test --no-parallel --filter MacSoftwareMetalRuntimeTests
```

支持分开交付眼图像的 Azahar 软件核心会在红青模式下交出左右眼和触屏像素，Metal 用左眼的红色通道和右眼的绿色、蓝色通道生成上屏。截图和快存预览从持有的同一帧生成 400×480 图像，录制会切回核心提供的合成画面。软件光标可见或缓冲区占满时，核心提供带叠加内容的合成画面。回归使用原创 3DS Stereo Demo 检查像素、触屏、快存、录制和 GPU 恢复。

```sh
HANDHELD_VERIFY_SOFTWARE_METAL=1 HANDHELD_VERIFY_SOFTWARE_3DS_ATLAS=1 HANDHELD_PERF_REPORT=1 \
    swift test --no-parallel --filter nativeSoftware3DSMetalPreservesStereoTouchAndPausedFallback
```

Mac 软件渲染的 Azahar 可以用同一个《2048》样本、同一个核心和 400×480 输出比较 Metal 与 CoreGraphics。在有 Metal 的桌面会话中运行以下脚本。Swift 测试已编译时可加 `--skip-build`。

```sh
Scripts/check-software-azahar-presentation.sh
```

每条路径单独打开实际播放器，预热 30 个核心帧，再测至少 60 个连续游玩帧。暂停后连拍 5 张 PNG，测试会解码每个文件，并检查连拍期间没有推进游戏。报告分别记录呈现阶段准备 CPU 图片的次数和像素字节数、Metal 上传的字节数，以及含编码和写盘的截图时间。`comparison.json` 核对样本和核心摘要，随原始测试日志写入 `.build/performance/software-azahar.*`。这些计数衡量实际呈现和截图路径。帧率仍受模拟速度和系统调度影响，PNG 用时也受编码和存储影响。 [测试源码](HandheldStudioTests/MacSoftwareAzaharPerformanceTests.swift)

在 M2 Max 上的一次《2048》对照中，60 帧内 Metal 路径记录 0 次 CPU 图像准备和 46.08 MB 纹理上传，CoreGraphics 路径记录 60 次 CPU 图像准备，共 46.08 MB。两个会话的核心帧率均接近 60 fps。另用原创立体样本在同一软件核心里交替采样，每条路径取 80 帧。核心出帧及交付耗时的 p95 分别为 52.52 ms（左右眼像素）和 55.33 ms（核心合成画面）。

Apple 芯片 Mac 上的内置 3DS Vulkan 2× 和 3× 会在硬件、驱动和呈现管线支持时自动启用共享纹理。Vulkan 通过 IOSurface 和 Metal 共享事件交接画面，MetalKit 呈现上下屏并支持原像素、平滑和 LCD 滤镜。缓冲都在使用时，单帧可临时使用 CPU 像素。共享呈现不可用时，App 使用 CoreGraphics。可用 `HANDHELD_METAL_DISPLAY=0 "dist/Handheld Studio.app/Contents/MacOS/HandheldStudio"` 复测强制使用 CoreGraphics 的路径。`sharedMetalPresentations` 记录已完成的共享纹理呈现提交，`presentationCopies` 记录 CPU 图像准备次数。 [原生纹理交接复测](azahar-vulkan-native.md)

`swift test --filter MetalGameDisplayTests` 核对两个绘制区域、带行填充的输入、滤镜及触屏区域边缘像素。在已构建 Vulkan 核心并准备好 3DS Stereo Demo 后，可用 `env -u HANDHELD_METAL_DISPLAY HANDHELD_VERIFY_SHARED_METAL=1 swift test --no-parallel --filter azaharVulkanSharesStableMetalLeaseWhileCapturingOnDemand` 验证默认共享纹理。测试比较暂停画面、截图与 CoreGraphics 回退的同一触控像素，检查读档预览与恢复呈现，并验证 1200×1440 MP4 录制期间的界面响应和录制结束后的纹理交接。

在同一台 M2 Max 上以 Vulkan 3× 运行《3DS Stereo Demo》，通过实际 App 验证了上下和左右布局、下屏触控和即时存档读写。启用共享纹理的会话记录了 1,443 个核心帧、1,418 次共享纹理呈现和 7 次 CPU 图像准备。核心耗时 p99 为 4.23 ms，帧间隔 p99 为 17.37 ms，主线程采样间隔 p99 为 44.46 ms。这次交互会话的两次后台存读档计时分别为 343 ms 和 723 ms，读档期间仍可操作布局与滤镜。

此前采用 CPU 像素上传纹理的交互会话记录了 1,360 帧，核心耗时 p99 为 6.58 ms，帧间隔 p99 为 17.62 ms，CPU 图像准备 p99 为 1.77 ms。单次即时存档耗时 280.46 ms。两场测试包含各自的交互操作。

在 Mac 上设置 `HANDHELD_VULKAN_FENCE_METRICS=1` 后，关闭 Vulkan 游戏时会向标准错误输出各位置的围栏等待、帧锁获取和退出时设备空闲等待。报告记录调用次数、总耗时、最长耗时以及达到 60 Hz 单帧时间的次数。围栏和设备空闲还记录错误计数。视频编码和取得 Vulkan 队列锁的耗时需要另外测量。

使用 M2 Max 和 3DS Stereo Demo 在 Vulkan 3× 分辨率分别运行 180 帧。直接交接 Metal 画面、保留三个共享缓冲以及逐帧读取 CPU 像素的最长围栏等待分别为 2.57 ms、1.37 ms 和 3.92 ms。保留三个缓冲期间有 177 帧回退到 CPU，缓冲释放后恢复共享呈现。三种模式的等待均低于 16.67 ms。

在同一台 Mac 的播放器回归中，1200×1440 MP4 录制、截图、读档和恢复 Metal 呈现通过。该会话的最长围栏等待为 0.70 ms。

在 M2 Max 上用同一 3× 样本分别复测 180 帧的三种模式，最长帧锁等待为 0.291 µs，退出时最长设备空闲等待为 83.75 µs。故障注入覆盖了更长的锁等待和设备丢失，并核对了设备清理顺序。

## App 会话

可在 Mac 或 iPad 的 Xcode 运行方案中添加 `HANDHELD_PERF_REPORT=1`。Mac 也可用这个环境变量直接启动从当前源码构建的 App 可执行文件。游玩后回到游戏库，报告写入 App 的临时目录 `HandheldPerformance.json`。把环境变量改为可写的绝对路径可指定文件，下一局关闭时更新同一文件。

App 会话同时记录模拟帧、按实际调度测得的帧间隔、复制和存档写入。iPad 与 Mac 普通单人游玩也记录主线程 RunLoop 的采样间隔和工作线程把帧交给界面的耗时。这两个指标可用于观察界面调度，完整的输入到屏幕延迟需要另外测量。

iPad 的 GB、GBC、GBA 和 DS 播放共用 Mac 的 Metal 采样管线。核心把 RGBA 像素写入四个可复用的缓冲区，播放界面直接上传一份像素，DS 再从同一张纹理绘制两块屏幕。缓冲区占满时，模拟仍继续，最后一帧可在槽位空出后补交。即时存档预览和 Metal 不可用时使用 CoreGraphics。后台准备 CPU 图片时，每次只处理一帧，另保留最新的待处理画面。`softwareTextureUpload` 记录上传次数和耗时，`softwareTextureUploadBytes` 记录上传字节数，`softwareMetalPresentations` 记录成功完成的呈现。模拟器回归在横屏截取两块 DS 屏幕并检查实际像素，真机帧耗时需另测。

Mac 播放器的栏位按钮和快捷键在后台序列化即时存档、编码预览及写盘。读档先在后台读取和验证文件，再由专用核心线程恢复。回归通过在核心线程上设置等待点，验证主线程在存读档期间仍可处理任务，且旧会话完成后不会改写重开的游戏界面。

Mac 手动导入、导出游戏内存档及复位在后台执行。导出在一次核心调用内取得卡带存档和时钟。DS 导入及复位检查重新读回的 Flash，GB 和 GBC 的时钟存档另外验证重开失败后的成对回滚。Mac 和 iPad 的即时存档读取共用文件及状态大小校验，遇到无法读取的可选预览时仍可恢复有效进度。

暂停时点击「前进一帧」或按 ⌘→ 会提交单帧任务。即使核心暂时在等待，界面仍能处理事件。帧完成后画面会更新，游戏继续保持暂停。这时保存即时存档会等待已接收的单帧，并使用它的状态与预览。

Mac 单人以原速录制 MP4 或 GIF 时，专用核心线程同时准备画面和录制所需的音频。Vulkan 录制直接交付 CPU 帧，最后一帧交给编码器后恢复共享纹理。每次只接收一帧，上一帧交付后才采集下一帧的输入。暂停会立即停止提交新帧。停止录制会立即进入保存中，等已接收的一帧交付后再结束编码。

单人游玩的 DS 麦克风 PCM 和 3DS 相机画面由同一核心线程在运行游戏帧前接收。暂停后，已提交的游戏帧可以完成，相机预览仍能接收新画面，后续相机更新不推进游戏。回归测试刻意阻塞核心队列，检查主线程仍能处理定时事件，并在解除阻塞后检查 DS 游戏内的音量条和 3DS 游戏内的摄像头画面。

Mac 在后台解码 DS 麦克风音频和 3DS 相机图片，模拟线程按提交顺序接收音频、图片和立体显示设置。有 `Tests/build-ds-microphone-fixture.sh` 生成的本地测试卡带时，`swift test --no-parallel --filter dsMicrophoneClipKeepsTheRunLoopResponsiveAndReachesTheGuest` 会验证界面响应、读取实际音频、清除信号及重新打开游戏后的会话隔离。

Mac 连续回溯和工具栏单步回溯会在核心线程解压并恢复状态，再用中性输入重绘一帧。回归测试刻意阻塞 GBA 核心，检查界面定时器仍可执行。松开回溯键可取消尚未开始的恢复，暂停时点击回溯只重绘一次。测试用 mGBA 即时存档里的帧计数核对回溯前后的实际进度。

Mac 定时输入录制和回放使用专用核心线程，每次提交一帧。只有成功执行的帧才会写入录制或推进回放。暂停可取消尚未执行的帧，恢复后会重试同一帧。回归测试在核心线程阻塞时检查主线程定时器，并核对恢复后最后一帧的像素摘要。

打开回放、开始和结束输入录制、返回原进度都在后台完成。回归在真实核心线程设置等待点，核对界面响应、取消后保留原画面和暂停状态，以及回放最后一帧的一致性。DS 回放在临时工作目录运行。测试会故意让目录复制失败，再检查原会话能继续，原始固件和虚拟卡仍保有原来的内容。

退出正在播放或已播完的 DS 回放，会先关闭隔离核心，再删除临时固件和虚拟 SD。退出输入录制时先保存卡带进度，再在后台原子写入回放。回放输出目录失效时，录制和当前会话保留供重试。回归会移开原始 DS 工作目录，并检查后台退出后的原始文件、存档锁和临时目录。

Mac 的 GB、GBC 和 GBA 双人模式也由核心线程运行。GBA 回归测试让核心暂停接收新帧，检查主线程定时器在等待期间仍在运行，并确认只按第二位玩家的按键时，只有第二块画布推进。

Game Boy 打印机在核心线程收集打印数据，暂停后仍保留已打印的纸条，断开连接前会先收齐已开始的帧。可运行 `python3 Tests/gb-printer-behavior.py --emit-only --emit-dir .build/fixtures` 生成原创测试卡带，再用 `swift test --no-parallel --filter macRuntimeKeepsGameBoyPrinterResponsiveAndPublishesPaper` 检查界面响应和纸张输出。这个回归使用 `Scripts/build-sameboy.sh` 提供的 SameBoy 和 RGBDS。

DS 本地无线的两个玩家进程和使用 Pokéwalker 的 Mac 播放器由各自的核心线程按 1× 推进。一次只提交一帧，核心忙时等下一次定时事件。回归分别阻塞两位玩家和 Pokéwalker 的实际核心线程，确认界面能处理事件，并在解除阻塞后检查双屏继续出帧。 [双进程通信复测](ds-local-wireless.md)

Mac 和 iPad 暂停时会立即保留当前画面。已经执行的普通游戏帧可以收尾，旧画面和音频会在暂停后失效，恢复只接收本轮游玩的输出。Mac 已提交的录制帧仍会交给编码器。回归测试在实际核心队列设置等待点，分别验证暂停、快速恢复、录制收尾与 iPad 暂停读档的行为。

两端共用原生核心的打开、命令队列和关闭流程。卡带存档或原生清单在准备阶段验证失败时，工作线程先关闭刚打开的核心，再把错误交给界面。退出时，已接收的任务按队列顺序完成，关闭后的任务不会访问旧核心。

Mac 的快存、读档、截图和录制统一使用后台入口。软件画面的 Metal 快存测试会先卡住模拟线程，确认暂停画面仍在屏幕上，预览在队列放行前没有产生 CPU 像素复制。放行后，写入快存的预览像素应与同一帧的 PNG 截图一致。

Mac 和 iPad 共用专用模拟线程、定时节拍和单帧执行代码。每个生产播放器最多提交一个待处理的连续帧，核心忙时跳过额外的定时事件，让存读档和关闭命令及时进入队列。回归依次用 Mac 会话和 iPad 播放器的后台工作模块运行同一款公开游戏，确认线程一致，并验证释放 iPad 播放器后能继续启动下一局。

Mac 的播放调度器在连续时钟、快进、逐帧任务、暂停单步和回溯之间切换，并持有回溯检查点和已提交的帧。运行时将输入、即时存档状态和外设需求交给调度器，再显示完成的画面。即时存档使用启动时选定的游戏、核心和存档路径，并等待已接受的单步后才读取状态。回放测试另外核对 1× 至 4× 的历史录制在实际游戏画面上的最后一帧。

快进回归在真实的 mGBA 卡带已经生成 PCM 时暂缓写入扬声器缓冲区。切换到 2× 或 4× 后，测试核对界面仍能响应、旧采样作废、画面和帧数照常交付，并检查返回 1× 后有新采样写入。

Mac 普通应用内启动在后台检查 ROM、加载核心、恢复卡带存档、读取即时存档预览并准备首帧。切换时先完成旧核心的电池存档和销毁，再启动新核心。测试会在真实核心线程前设置等待点，验证等待期间界面仍能处理任务、重复请求会被拒绝，以及失败或取消后可以再次打开游戏。

Mac 双人联机、e-Reader、DS 联机席位与 Pokéwalker 共用这条后台启动流程。DS 席位在首帧完成并确认红外端点后才通知主窗口就绪。返回游戏库或打开外部模拟器会等待旧会话的卡带存档写入与核心退出。GBC 退出回归会阻塞真实核心，同时核对界面响应、存档内容和存档锁的释放。

iPad 即时存档在核心线程把游戏状态和无损画面写入同一文件。暂停时读取会显示保存时的画面，游戏继续保持暂停。旧存档缺少画面时可正常读取进度，继续游戏后显示新画面。Mac 和 iPad 复用同一个 PNG 预览编解码器。

在 Mac 迁移到独立模拟线程之前，用 GBA《Varooom 3D》打开、保存并读回即时存档后退出。该短会话记录了 634 帧，核心耗时 p99 为 0.573 ms，实际帧间隔 p99 为 50.733 ms，最长 129.427 ms。采样包含弹窗和存读档操作，不能当作连续游玩的帧间隔基线。

两端现在使用 C11 单生产者、单消费者的立体声环形缓冲。写满时保留最近的声音数据。清空时开启新一代缓冲，正在读取的旧块如果跨越清空，会整块补静音。历史报表的锁冲突字段继续保留，当前实现写零。

GBA 游玩流程在 iPad 模拟器上各采集了一局短会话。采集覆盖启动和退出，音频帧数包括两个声道组合起来的每次取样。

| GBA iPad 模拟器短会话 | 请求音频帧 | 抢锁补静音 | 抢锁丢输入 | 供给不足 |
|---|---:|---:|---:|---:|
| 原环形缓冲 | 202,026 | 11,884 | 6,588 | 2,652 |
| C11 环形缓冲 | 204,123 | 0 | 0 | 2,644 |

新版本这次会话的读取覆盖补静音和跨清空丢帧均为 0。自动化期间，工作线程交付画面的 p99 为 14.893 ms，主线程 RunLoop 采样间隔的 p99 为 24.895 ms。这里的数字来自 iPad 模拟器的一次流程，包含自动化操作和启动阶段。真机的稳定播放和输入延迟仍需实测。

`underrunFrames` 记录供给不足，`overwrittenFrames` 记录写入时超过剩余容量，`overrunSilenceFrames` 记录读取期间被新数据覆盖而补的静音，`resetDroppedFrames` 和 `resetSilenceFrames` 记录与清空重叠的写入和读取。启动、恢复或主动清空缓冲也可能出现暂时欠载。判断声音异常时，应固定设备及音频输出，分开观察启动和稳定游玩，并对照听到的异常。

```bash
swift test --no-parallel --filter 'AudioRingTests|PlaybackVolumeTests'
```
