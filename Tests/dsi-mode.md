# DSi 模式复测

随附的 `melonDS DSi.app` 基于 melonDS `068ef390`。它使用每款游戏自己的配置、常规存档和即时存档目录。游戏库将当前卡带原子安装到该游戏的 DSi `Cartridge` 目录，优先使用 APFS 克隆，跨卷或克隆失败时使用文件复制。测试运行在 Apple 芯片 Mac 的 macOS 27.2.1，随附 DSi 模拟器要求 macOS 27.2 或更新版本。 [源码](https://github.com/melonDS-emu/melonDS/tree/068ef39083b4983819ee4ee25c748ff4be59f049) · [构建脚本](../Scripts/build-melonds-dsi.sh)

```sh
python3 Tests/build-dsi-camera-public-fixtures.py
python3 Tests/build-dsi-save-fixture.py .build/dsi-mode-qa/fixtures
swift test --filter 'dsiCartridge|dsiProfile'
```

## 相机

1. 将作者发行的 `.build/dsi-camera-public/dsi-camera.nds` 导入游戏库。从「DSi 模式…」进入「打开设置…」。
2. 在 Config → Camera settings 分别给外侧和内侧镜头选择 `Outer.bmp` 与 `Inner.bmp`。两份图片均由测试脚本生成。内置 BIOS 与固件可启动这个自制程序。
3. 退出设置窗口，从同一条游戏记录选择「在 DSi 模式打开」。核对初始画面的外侧镜头颜色。按模拟器的 DS A 键切换到内侧镜头，再核对另一组颜色和镜像方向。 [作者发行版](https://github.com/Epicpkmn11/dsi-camera/releases/tag/v1.0.0) · [开源 BIOS](https://github.com/melonDS-emu/melonDS/pull/2523)

## DS 和 DSi 存档

1. 在隔离游戏库导入 `DSi Save Diagnostic.nds`。把 `Seed.sav` 作为普通 DS 的 `Game.sav`。首次打开 DSi 后，原创诊断会检查 TWL 模式标志和原存档字节 `0x7E`，再提交字节 `0x5E`。绿色画面表示两项均通过。
2. 关闭独立窗口前尝试采用 DSi 存档。活动会话应阻止复制。退出后采用，核对普通 DS 存档写入 `0x5E`，原始 `0x7E` 另有备份。
3. 以普通 DS 启动同一条游戏记录，核对诊断读到带回的存档。可用播放器的存档导入功能重新载入第一份备份。

## 正式版验收

对《黑》《白》《黑 2》《白 2》，使用包含 ARM9i 和 ARM7i 程序的完整卡带备份。需要原生主机资料时，从独立窗口的 Config → Emu settings → DSi-mode 配置 DSi BIOS、固件和 NAND 工作副本。分别验证普通 DS 和 DSi 启动、游戏内存档往返，以及两款游戏之间的实况转播器。还需确认两端能收到不同的画面和语音。 [《白》操作手册](https://csassets.nintendo.com/noaext/image/private/t_KA_PDF/DS_Pokemon_White#page=18) · [《白 2》操作手册](https://csassets.nintendo.com/noaext/image/private/t_KA_PDF/DS_pokemon_white_2#page=8)
