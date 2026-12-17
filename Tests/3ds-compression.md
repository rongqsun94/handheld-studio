# 3DS 压缩备份复测

Azahar 的 Z3DS 容器按独立的 Zstandard 帧压缩。游戏库直接交给 Azahar 读取游戏资源，文件检查只读取识别所需的范围。更换备份时会对解压后的全部内容计算 SHA-256。更新安装逐段检查 CIA 内容哈希。 [Azahar 压缩支持](https://github.com/azahar-emu/azahar/pull/1208) · [Zstandard 格式](https://github.com/meta/zstd/blob/dev/contrib/seekable_format/zstd_seekable_compression_format.md)

在独立 Azahar 的 Tools 菜单选择 Compress ROM File，压缩公开的 2048 或 Minesweeper 卡带。将压缩文件拖入 Handheld Studio，打开「检查 3DS 游戏文件」核对 Z3DS 和 Title ID，再分别以原始分辨率及 Vulkan 3× 启动。用方向键确认画面随操作变化。 [2048 作者发行版](https://github.com/0rientd/2048-port-3ds/releases/tag/v1.1.1) · [Minesweeper 作者发行版](https://github.com/Cam-2002/Minesweeper-3DS/releases/tag/11)

如果已把未压缩备份加入游戏库，先在游戏内保存并退出。右键原先的条目，选择「切换压缩或原始备份」，选中内容相同的压缩文件。重新启动后核对游戏内进度。0.70.0 起，可在「即时存档」选择「读取另一格式的栏位」。两种格式各自保存栏位。用过 0.69.0 切换功能时，先在新版核对一次备份。游戏文件旁附有 RomFS、ExeFS 或 ExHeader 覆盖文件时，即时存档仍用对应格式读取。

ZCIA 本体和试玩版支持内置安装。ZCIA 更新可以从「管理 3DS 游戏更新」安装到选定的 Azahar 资料目录。

```sh
swift test --no-parallel --filter 'compressedThreeDSInspection|switchingThreeDSCompression|threeDSGameInspection|threeDSUpdateArchive'
```

### RomFS 即时读档

运行 `./Tests/build-azahar-save-fixture.sh --romfs` 生成原创的 `counter.3dsx`、`counter.cxi` 和 `counter.cci`。用 Azahar 压缩相应文件，把两种格式都放在 `.build/azahar-romfs-state-fixture`。在同一份临时游戏资料中，诊断程序把计数 1 写入即时档、把计数 2 写入普通存档。换格式后，读档会恢复计数 1。接着按 A 会先从保存的文件位置读取一个字节，再读取下一帧中的资产并存档。冷启动必须读回计数 3。

```sh
fixture="$PWD/.build/azahar-romfs-state-fixture"
core="$PWD/dist/Handheld Studio.app/Contents/Resources/Cores/arm64/azahar_states_libretro.dylib"
work="$(mktemp -d)"
mkdir "$work/system" "$work/save"
xcrun clang -std=c11 -O2 -ISources/RetroBridge/include Sources/RetroBridge/RetroBridge.c \
  Tests/azahar-save-behavior.c -o "$work/check"
"$work/check" --cross-restore "$core" "$fixture/counter.cci" "$fixture/counter.zcci" \
  "$work/system" "$work/save"
```

### CIA 本体安装

运行 `python3 Scripts/fetch-fixtures.py` 获取作者发布的 Minesweeper 11。把 `.build/fixtures/minesweeper.cia` 拖入游戏库并点击卡片。首次启动会在该游戏的虚拟 SD 卡安装内容。原始软件包保留在导入位置。退出游戏并移动原文件后，仍可从原卡片启动，原有游戏进度和即时存档沿用。用独立 Azahar 的 **Compress ROM File** 将同一发行文件压缩到 `.build/azahar-compressed-fixture/minesweeper.zcia` 后，可以复测压缩输入。 [作者发行版](https://github.com/Cam-2002/Minesweeper-3DS/releases/tag/11)

```sh
HANDHELD_CORES="$PWD/dist/Handheld Studio.app/Contents/Resources/Cores/arm64" \
  swift test --no-parallel --filter 'threeDSApplicationArchive|installedThreeDSApplications'
```
