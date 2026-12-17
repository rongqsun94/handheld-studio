# Switch 内部渲染分辨率复测

在 Apple M2 Max 上，对随包的 Eden 0.2.1 和 Ryubing 1.3.3 分别使用独立配置。Eden 运行项目已收录的开源 2048，Ryubing 使用 Switchbrew 的原版 Deko3D 三角形示例。 [2048 样本来源](../FIXTURES.md) · [Deko3D 示例源码](https://github.com/switchbrew/switch-examples/tree/669786898205b7beb25ff1731e72982e6d0397d3/graphics/deko3d/deko_basic)

| 模拟器 | 样本 | 1× 原生截图 | 3× 原生截图 | 两次窗口尺寸 |
| --- | --- | --- | --- | --- |
| Eden 0.2.1 | 开源 2048 | [1280×720](../dist/Verification/Switch-Graphics-Eden-1x.png) | [3840×2160](../dist/Verification/Switch-Graphics-Eden-3x.png) | 2293×988 |
| Ryubing 1.3.3 桌面版 | Deko3D 三角形 | [1280×720](../dist/Verification/Switch-Graphics-Ryubing-1x.png) | [3840×2160](../dist/Verification/Switch-Graphics-Ryubing-3x.png) | 1280×788 |

Eden 的每次运行读取各自游戏配置，运行日志分别记为 `Res1X` 和 `Res3X`。快捷键 ⌘P 使用模拟器自带的截图工具，截图高度设为自动。Ryubing 桌面版用 F8 保存内部帧缓冲图像。3× 的三角形斜边在 785 个原生像素单元内同时出现了精确背景色和三角形颜色。在对应原生第 300 行的三个 3× 像素行，左边缘分别位于第 1120、1119、1118 列。 [Eden 自动截图实现](https://github.com/eden-emulator/mirror/blob/58c1e20ee58efa3900ba616207d460886214480b/src/yuzu/bootmanager.cpp) · [Ryubing 截图实现](https://git.ryujinx.app/projects/Ryubing/src/tag/1.3.3/src/Ryujinx/Systems/AppHost.cs) · [实测记录](../dist/Verification/Switch-Graphics-Native.log)

签名版 Handheld Studio 从隔离游戏库里的 3× 偏好启动了 2048。Eden 运行日志记录了 `Res3X`，原生截图是 3840×2160。测试在原始全局和原始单游戏配置都设为 1× 时完成，两份配置在退出后逐字节一致。 [签名应用日志](../dist/Verification/Switch-Graphics-Studio-Eden.log) · [签名应用启动后的原生截图](../dist/Verification/Switch-Graphics-Studio-Eden-3x.png)

在 Ryubing 的 SDL 单游戏窗口模式中，再用相同的 Deko3D 程序分别传入 `--resolution-scale 1` 和 `--resolution-scale 3`，并在独立的 `Config.json` 中预先写入相反倍率。两个窗口都启动了同一个客体，启动前后的配置字节相同。原生截图和斜边像素测量来自桌面模式。 [Ryubing SDL 启动源码](https://git.ryujinx.app/projects/Ryubing/src/tag/1.3.3/src/Ryujinx/Headless/HeadlessRyujinx.cs)

签名版 Handheld Studio 0.39.0 从隔离游戏库里的 Ryubing 3× 偏好启动了这个 Deko3D 样本。观察到实际子进程收到 `--no-gui --use-main-config --resolution-scale 3`，显示完整三角形，原来设为 1× 的 `Config.json` 在退出后逐字节一致。 [签名应用日志](../dist/Verification/Switch-Graphics-Studio-Ryubing.log) · [SDL 窗口截图](../dist/Verification/Switch-Graphics-Studio-Ryubing-3x.png)

使用签名版游戏库的倍率菜单启动原创 XCI 时，Ryubing 桌面状态栏显示 `Docked (3x)`，程序从 RomFS 读出了原始文字。临时资料目录连到原来的密钥、存档及模组目录，并将两份临时配置的倍率设为 3×。这个文字诊断程序的帧缓冲固定为 1280×720。F8 截图保留在原资料目录，退出后临时目录被移除，原有全局配置和单游戏配置逐字节一致。 [游戏库倍率菜单](../dist/Verification/Handheld-Switch-Render-Scale-Library.png) · [XCI 运行画面](../dist/Verification/Handheld-Switch-Render-Scale-XCI.png) · [签名应用日志](../dist/Verification/Switch-Graphics-Studio-Ryubing-XCI.log)

## 构建三角形样本

从工作台项目根目录运行。以下命令复用 `Scripts/check-switch-homebrew.sh --examples` 准备的 `.build/ls` Lima 环境和固定版 Switchbrew 源码。命令把原始源码复制到单独的构建目录并生成 `.nro`。

```sh
workspace="$PWD/.build/switch-local-sdk"
example="$workspace/examples/graphics/deko3d/deko_basic"
mkdir -p "$workspace/deko-basic-graphics"
cp -R "$example/source" "$example/Makefile" "$workspace/deko-basic-graphics/"
export LIMA_HOME="$PWD/.build/ls"
limactl start --tty=false s
vm_uid="$(limactl shell s id -u)"
vm_gid="$(limactl shell s id -g)"
limactl shell s sudo nerdctl run --rm --pull=missing --network=none \
  --user "$vm_uid:$vm_gid" --volume "$workspace:/work" \
  --workdir /work/deko-basic-graphics \
  docker.io/devkitpro/devkita64@sha256:645416b7ca52cbeccec64423d8a536e7f856521eceb964d4e7feeff54c5001f4 \
  make -j4
```

随包的常规 Eden 0.2.1 运行原版 Deko3D 三角形时触发 `Tegra::MacroEngine::Execute` 异常。0.40.0 新增的「用图形修复版启动」已用同一份三角形验证实际画面。 [Deko3D 兼容性记录](eden-macro.md)
