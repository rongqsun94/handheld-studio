# Mac 应用移动复测

本机 0.56.0 的 Apple 芯片构建约 1 GB，包含八个配套模拟器。它们以各自原有的签名存放在 `Contents/Helpers`，外层工作台最后签名。记录逐项对比了包内外引擎的可执行文件和签名清单。 [签名核对](../dist/Verification/Relocated-App-Companions.log) · [Apple 应用包规范](https://developer.apple.com/documentation/bundleresources/placing-content-in-a-bundle)

同一台 Mac 上移动 `.app` 后，工作台仍从应用数据目录读取自己的游戏库和存档。已导入的随包样本在旧文件找不到时，会匹配当前位置的同名、同平台样本并继续使用原游戏记录。玩家自己导入的 ROM 使用原有文件路径。包内 Ryubing 的应用更新由工作台版本提供，应用中的游戏更新仍可单独管理。

自动查找按现有设置、用户资料中的 `Engines`、应用旁的 `Engines`、包内引擎与常用 Applications 目录查找。Eden Local 和 Eden Graphics 还检查自己的最低 macOS 版本。本机验证的两个定制 Eden 版本均需要 macOS 27.2 或更新版本。 [平台设置](../ModernPlatforms.md)

## 在干净目录复测

以下命令在单独目录启动签名应用，并使用临时的游戏库、家目录和 XDG 资料。游玩结束后可退出该测试应用。

```sh
proof_root="$(mktemp -d)"
mkdir -p "$proof_root/home" "$proof_root/config" "$proof_root/data" "$proof_root/cache"
ditto 'dist/Handheld Studio.app' "$proof_root/Handheld Studio.app"
codesign --verify --deep --strict "$proof_root/Handheld Studio.app"
cd "$proof_root"
HOME="$proof_root/home" CFFIXED_USER_HOME="$proof_root/home" \
  XDG_CONFIG_HOME="$proof_root/config" XDG_DATA_HOME="$proof_root/data" XDG_CACHE_HOME="$proof_root/cache" \
  HANDHELD_DATA="$proof_root/library" "$proof_root/Handheld Studio.app/Contents/MacOS/HandheldStudio"
```

从「文件 → 导入测试游戏」加入随包样本。Switch 的 2048 可分别用 Eden 和 Ryubing 启动，按方向键移动棋盘。3DS 的 2048 还可以选用内附的 Azahar 2126.2 兼容版。再次移动测试应用并沿用同一份测试库，可以核对工作台能否继续启动旧条目。

Ryubing 在全新资料中会先要求初始化。复测使用 `python3 Tests/check-ryubing-romfs.py --build-only --gui-profile` 对应的原创测试系统资料，将测试生成的密钥和版本记录放进该测试库下的 `System/Ryubing Homebrew`，然后重试 2048。Eden 的公开样本在全新资料中启动。 [原创测试系统复现](ryubing-ldn-guest.md#复现)

签名版只复制应用到临时目录，包内审计工具为 GB、GBC、GBA、DS 和 3DS 的公开样本产出了画面。Eden、Ryubing 和 Azahar 2126.2 的实际进程都与内附引擎的签名和可执行文件匹配，三个 2048 窗口都在按键后改变了棋盘。再次移动应用后从原来的游戏库重开了 Switch 样本，样本文件指向新位置，并沿用了原游戏 ID 和内核偏好。 [签名版运行记录](../dist/Verification/Relocated-Engine-Studio.log)
