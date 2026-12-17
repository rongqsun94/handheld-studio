# 3DS 游戏更新测试

构建脚本从同一份原创程序编译三个版本。CCI 本体的 Title ID 是 `000400000F57A200`，两个未加密的 CIA 使用更新编号 `0004000E0F57A200`。1.0.2 的第二项内容放入了 1.0.1 程序，用来确认内核启动的是第 0 项。上屏显示实际执行的版本，下屏颜色区分三个版本。 [游戏源码](azahar-update-guest.c) · [Azahar 更新加载器](https://github.com/azahar-emu/azahar/blob/2127.1.1/src/core/loader/ncch.cpp)

```sh
python3 Tests/build-azahar-update-fixture.py --verify \
  --native dist/Engines/Azahar.app \
  --native 'dist/Engines/Azahar 2126.2.app'
```

脚本使用项目的 Lima `s` 虚拟机、锁定版本的 devkitPro 工具链和 3dstools。它生成原创 CCI、CIA 和包含一份更新的 BCCI，输出默认保存在 `.build/azahar-update-fixture`。测试使用打包版的内置 Azahar 和独立的临时系统目录。 [构建脚本](build-azahar-update-fixture.py) · [3dstools](https://github.com/devkitPro/3dstools/tree/26a73b75d37db9c5be2e6ea172ddfc0c6f278bea)

| 测试文件 | SHA-256 |
|---|---|
| `Handheld 3DS Update Probe.cci` | `e0a2a4ef2ed66702b43dc449b1126b432b8ca76f1e39786a172bd7dbb8717711` |
| `Handheld 3DS Update Probe 1.0.1.cia` | `d63b092c506c7b86fca2df23858a28cd0c034aa84e119f4cdddbb33070cdf942` |
| `Handheld 3DS Update Probe 1.0.2.cia` | `dfddb17acc7afa172147b79b50ce741ce8f404464c445eda6e794aec91039aa4` |

内置 Azahar 2127.1.1 经过 RetroBridge 依次启动本体、两个 BCCI 和本体，读到 1.0.0、1.0.1、1.0.2 和 1.0.0 的下屏像素。独立 Azahar 2127.1.1 和 2126.2 分别在同一个临时 SDMC 中安装 1.0.1 → 1.0.2 → 1.0.1。每次安装都核对内容文件，再把这份 SDMC 交给内置内核，确认屏幕像素与该次安装版本一致。 [内置内核验证](azahar-update-behavior.c) · [Azahar CIA 安装实现](https://github.com/azahar-emu/azahar/blob/2127.1.1/src/core/hle/service/am/am.cpp)

打包版 Handheld Studio 0.18.0 使用同一个游戏库条目，在内置 Azahar 中依次实际运行本体 → 1.0.1 → 1.0.2 → 1.0.1 → 本体。三个程序都在栏位 1 写入了各自的即时存档。回退到 1.0.1 和切回本体后，工作台分别读回了对应的栏位。运行画面用上屏的程序版本和下屏的原始颜色核对。 [更新管理界面](../dist/Verification/Handheld-3DS-Update-Manager.png) · [1.0.1](../dist/Verification/Handheld-3DS-Update-1.0.1.png) · [1.0.2](../dist/Verification/Handheld-3DS-Update-1.0.2.png) · [回退到 1.0.1 并读档](../dist/Verification/Handheld-3DS-Update-Restored.png) · [切回本体并读档](../dist/Verification/Handheld-3DS-Update-Base-Restored.png)

同一个 1.0.2 CIA 也从工作台装入了兼容版的独立 SDMC。游戏库随后启动 Azahar 2126.2，原生窗口显示实际运行的是 1.0.2。 [独立 Azahar 2126.2 画面](../dist/Verification/Azahar-3DS-Update-1.0.2.png)
