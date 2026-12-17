# Switch 自制程序测试

在 Apple Silicon Mac 的项目根目录运行下面的命令。构建使用 Lima 与固定的 devkitPro ARM64 镜像。镜像、工具链和生成文件使用项目的 `.build` 目录，样本输出在 `.build/switch-local-sdk/fixtures`。省略 `--examples` 时只下载并校验 Switchbrew 发布的 hbmenu。 [Switchbrew 示例源码](https://github.com/switchbrew/switch-examples/tree/669786898205b7beb25ff1731e72982e6d0397d3) · [hbmenu v3.6.1](https://github.com/switchbrew/nx-hbmenu/releases/tag/v3.6.1)

```sh
Scripts/check-switch-homebrew.sh --examples
```

## 画面与输入

| 样本 | 操作 | 预期结果 |
| --- | --- | --- |
| `deko_examples.nro` | 用方向键选 08，再按 Switch A | 显示旋转的茶壶，多通道缓冲区合成出着色结果。 |
| `deko_examples.nro` | 按 Switch Plus 回选单，选 09 再按 A | 计算着色器持续更新 256 个顶点，屏幕显示移动并变色的波形。 |
| `read-controls.nro` | 按下再释放 Switch A，移动摇杆 | 屏幕显示 A 的按下、保持、释放，以及摇杆坐标。 |
| `touch-screen.nro` | 在画面上按住鼠标并拖动 | 下方出现触点 X/Y，并随指针位置变化。 |
| `hbmenu.nro` | 启动后按 Switch Y，再按 B | Homebrew Menu 打开主题列表并回到主菜单。 |

Apple M2 Max 上的 Eden v0.2.1 ARM64 使用 MoltenVK。全新独立配置下，触屏样本报告的触点从 `(395, 137)` 随鼠标拖动到 `(905, 451)`。 [触点 1](../dist/Verification/Eden-Touch-Start.png) · [触点 2](../dist/Verification/Eden-Touch-Drag.png)

Deko3D 选单可打开，测得 59–60 FPS。用右方向键到 09，按上方向键到 08，按键盘 C 进入当前样本。08 和 09 分开执行时，Eden 均在 `Tegra::MacroEngine::Execute` 抛出 `std::length_error` 后退出，退出码 134。 [08 选单证据](../.build/switch-local-sdk/run.3fNzwc/deko-deferred-selection.png) · [09 选单证据](../.build/switch-local-sdk/run.3fNzwc/deko-compute-selection.png)

Eden 已改为先复制宏指令片段，再向可能重分配的容器中插入。2026 年 12 月 16 日的官方 ARM64 Nightly `3726c5790d` 包含这项更改。 [宏修复提交](https://git.eden-emu.dev/eden-emu/eden/commit/54046ac60ef5d8876b550be2546b89d48751de7e) · [官方 Nightly](https://git.eden-emu.dev/eden-ci/nightly/releases/tag/v1797395179.3726c5790d)

本机测试该 Nightly 时，Deko3D 和 2048 均在启动呈现画面阶段遇到 Metal 命令缓冲区错误及 Vulkan 设备丢失。两个样本均未产生可操作画面。 [Deko3D 启动日志](../.build/eden-nightly-test/deko.log) · [2048 全屏启动日志](../.build/eden-nightly-test/2048-fullscreen.log)

工作台 0.40.0 的可选 Eden 图形修复版以稳定版 0.2.1 为基础。实测绘出了原样 Switchbrew Deko3D 三角形、08 的旋转茶壶和 09 的移动波形，也完成了开源 2048 的按键回归。 [测试画面与复现](eden-macro.md)

同一份 Deko3D 程序也在独立配置的 Ryubing 1.3.3 和 1.4.0 启动。两版均进入选单，08 和 09 的观测截帧期间停在加载阶段。Ryubing 1.3.3 另用开源 2048 验证了画面和按键。 [Ryubing 2048 截图](../dist/Verification/Ryubing-input.png)

## Switch ExeFS 包

原创 libnx 样本使用固定的 devkitPro 工具链，把 `main` 和 `main.npdm` 构建为未加密的 ExeFS `.nsp`。运行下列命令会在 `.build/switch-local-sdk` 下创建独立工作目录，并打印生成的 `.nsp` 和日志路径。加 `--build-only` 可单独生成可在桌面打开的样本。 [libnx 打包规则](https://github.com/switchbrew/libnx/blob/master/nx/switch_rules) · [样本源码](switch-exefs-guest.c)

```sh
python3 Tests/check-switch-exefs.py
```

M2 Max 上的 Eden Local v0.2.1 使用空白系统目录和 Null 渲染器，将样本识别为 NSP，载入 `main`，以测试程序 ID `0100000012AB1000` 运行，并收到客体启动和首次更新文字控制台的两条回执。此样本覆盖 PFS0、NPDM、NSO 和客体启动。验证零售 NCA、系统固件依赖和商业游戏兼容性需要相应的本地备份。 [Eden 的 NSP 加载源码](https://git.eden-emu.dev/eden-emu/eden/src/tag/v0.2.1/src/core/loader/nsp.cpp)

在打包的 Handheld Studio 0.12.0 中导入命令生成的 `.nsp`。先用 Eden 0.2.1 运行空白资料目录下的样本并按 C，再退出并把同一条目的启动内核换成 Ryubing 1.3.3，启动后按 Z。两个 Vulkan 窗口的计数都从 0 变为 1。也可以把工作目录中 `exefs/main` 复制为 `.nso`，从游戏库用 Ryubing 单独运行。NSO 测试沿用同一个程序的文字界面，Ryubing 给它分配了自制程序 ID `010000000000100D`，按 Z 后计数同样变为 1。 [Eden NSP](../dist/Verification/Eden-ExeFS-Input.png) · [Ryubing NSP](../dist/Verification/Ryubing-ExeFS-Input.png) · [Ryubing NSO](../dist/Verification/Ryubing-NSO-Input.png)

## Switch 本地无线

Eden 的官方文档列出 macOS 客户端支持。模拟器通过房间转发 Switch 游戏的 LDN 本地无线数据。官方发行页单独提供 Linux 的 `eden-room`，同版本房间程序源码支持 `--bind-address`。 [Eden 联机文档](https://git.eden-emu.dev/eden-emu/eden/src/branch/master/docs/user/Multiplayer.md) · [Eden 发行文件](https://git.eden-emu.dev/eden-emu/eden/releases) · [Eden v0.2.1 房间参数](https://git.eden-emu.dev/eden-emu/eden/src/tag/v0.2.1/src/dedicated_room/yuzu_room.cpp)

已验证 macOS 自带的 Eden 可通过 `--room` 无窗口启动私有房间。v0.2.1 和 Nightly `3726c5790d` 均只监听指定的 `127.0.0.1` UDP 端口，并在输入 `q` 后正常退出。测试时在项目的 `.build` 下新建目录与 `user` 子目录作为独立配置。

```sh
engine="$PWD/dist/Engines/eden.app/Contents/MacOS/eden"
trial="$(mktemp -d "$PWD/.build/eden-room.XXXXXX")"
mkdir "$trial/user"
room_password="$(openssl rand -hex 16)"
(cd "$trial" && "$engine" --room --bind-address 127.0.0.1 \
  --port 24872 --room-name "Handheld Local" --preferred-game "LDN Example" \
  --max-members 2 --password "$room_password")
```

上游另有 `eden-cli`，支持通过 `--multiplayer '昵称:密码@127.0.0.1:端口'` 自动加入房间。它仍初始化 SDL 窗口，官方 macOS 应用包目前只带 `eden`。 [Eden v0.2.1 客户端命令行源码](https://git.eden-emu.dev/eden-emu/eden/src/tag/v0.2.1/src/yuzu_cmd/yuzu.cpp)

Switchbrew 的公开 `ldn.nro` 可以测试两个客体。预期两台客户端先加入同一 Eden 房间，主机按 Switch A，另一台按 B。接入后在任一端按方向键发送 UDP 广播，接收端应显示数据。这样可单独检查房间连接、LDN 发现、接入以及客体收包。 [LDN 样本源码](https://github.com/switchbrew/switch-examples/blob/669786898205b7beb25ff1731e72982e6d0397d3/network/ldn/source/main.c)

Eden v0.2.1 的 macOS 代码无法枚举网络接口。本机用原样本启动后，客体的 `ldnInitialize()` 返回 `0x2ecb`。2026 年 11 月 2 日的官方 ARM64 Nightly `7a6d055094` 包含 Darwin 网络接口枚举修复，两个独立客户端均能加入仅监听 `127.0.0.1` 的私有房间。 [v0.2.1 网络接口源码](https://git.eden-emu.dev/eden-emu/eden/src/tag/v0.2.1/src/core/internal_network/network_interface.cpp) · [Darwin 修复](https://git.eden-emu.dev/eden-emu/eden/commit/2c40328a23630353f4dd20778eb587e586cd83a5) · [官方 ARM64 Nightly](https://git.eden-emu.dev/eden-ci/nightly/releases/tag/v1793569440.7a6d055094) · [稳定版实测截图](../.build/switch-local-sdk/ldn-proof.pjWfIK/stock-guest.png)

验证时两端使用独立配置及不同的房间昵称。在 `Configure → System → Network` 选择本机可用网卡，本次为 `en0`，并关闭飞行模式。保持默认 Vulkan 渲染设置 `backend=1`、`use_vsync=2` 和 `async_presentation=false`。两端在空载时通过 `Multiplayer → Direct Connect to Room` 加入私有房间，再依次打开主机和客机 NRO。整个测试使用空白的游戏存储目录，未导入密钥、固件或商业游戏。

纯网络诊断版沿用 Switchbrew 样本的 LDN 和 UDP 逻辑，改用日志记录回执并自动触发主机、客机和方向键操作。实测主机成功建网，客机扫描发现一个网络并接入。主机收到客机的 `Button Up pressed.`，客机收到主机的 `Button Left pressed.`。 [两端回执](../.build/switch-local-sdk/ldn-november.zt7M48/ldn-guest-evidence.txt) · [两端在房间中](../.build/switch-local-sdk/ldn-november.zt7M48/alpha-room-with-guests.png)

原始有画面的样本在同一个 Nightly 上进入 LDN 服务后，Vulkan 呈现报 `VK_ERROR_DEVICE_LOST`。此 Nightly 的双向回执来自纯网络诊断版。 [原样本日志](../.build/switch-local-sdk/ldn-november.zt7M48/stock-nightly-guest-ldn.log)

### 打包版的图形与本地无线实测

`dist/Engines/Eden Local.app` 以 Eden v0.2.1 `58c1e20ee5` 为基础，包含 macOS 网络接口补丁，使用原版 v0.2.1 的 MoltenVK 1.4.1。原始 `ldn.nro` 由上面的 Switchbrew 源码构建，SHA-256 是 `9100302861b173f3fbca145bd0dad034457c39b6ad172c5a23f96a9a0998f254`。 [原生构建参数](eden-native-build.md) · [网络接口补丁](../Scripts/patches/eden-macos-network-v0.2.1.patch)

1. 在 Handheld Studio 导入 `.build/switch-local-sdk/fixtures/ldn.nro`，右键选择「Switch 本地无线联机」。可选同一游戏作为两位玩家的输入。
2. 在两个 Eden 窗口的 Network 设置里选择活动网卡并关闭飞行模式。以不同昵称加入 Studio 提供的 `127.0.0.1` 房间。连接时实验中确认了 Eden 的运行中提示。
3. 让主机按 Switch A 建网，客机按 Switch B 扫描并接入。当前构建的默认键盘映射是 C 和 X。
4. 在主机按左方向键，在客机按上方向键。主机显示收到 `Button Up pressed.`，客机显示收到 `Button Left pressed.`。采集回执时两端均在 Vulkan 下运行。 [主机回执](../dist/Verification/Switch-LDN-Host.png) · [客机回执](../dist/Verification/Switch-LDN-Client.png) · [房间](../dist/Verification/Switch-LDN-Room.png)

隔离的 SDL 测试用两份原创 NRO 再次验证了发现、接入和双向 UDP。关闭 Handheld Studio 的房间控制管道时，打包的 `EdenRoomHost` 让房间退出。 [SDL 双向日志](../dist/Verification/Switch-LDN-Headless.log) · [房间进程测试](eden-local-room.py)
