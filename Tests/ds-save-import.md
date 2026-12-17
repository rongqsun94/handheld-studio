# DS 游戏内存档导入复测

本轮测试用原创 ARM9 程序读写 512 KiB DS 卡带闪存。程序只写入地址 `0x065432` 的单个字节 `0x5E`。测试卡带使用 `ADAJ` 头部编号以选中对应的芯片配置，卡带程序是项目内的原创诊断。 [诊断源码](ds-cartridge-behavior.py)

## 从 DeSmuME 生成 DSV

在 Mac 的项目目录里运行以下命令生成卡带。常规写入和只读诊断保持 melonDS 使用的原有时序。额外的写入诊断会为 DeSmuME 0.9.11 显式产生一次片选电平变化，再发送最后一个字节。 [上游片选处理](https://github.com/TASEmulators/desmume/blob/release_0_9_11/desmume/src/MMU.cpp#L2476-L2500) · [卡带生成器](build-ds-save-fixture.py)

```sh
python3 -B Tests/build-ds-save-fixture.py .build/ds-save-import/roms --desmume-writer
```

把生成的 `DeSmuME Save Probe.nds` 复制到装有 `desmume-cli` 的 Debian 12 测试目录。本轮使用 Debian 的 arm64 `desmume` 0.9.11-4.1 软件包，在 Mac 上的独立 Lima 环境运行。指定 4 Mbit 闪存类型，再用无显示和音频输出的 SDL 驱动运行几秒。超时命令会结束持续运行的诊断程序。 [Debian 软件包](https://packages.debian.org/bookworm/desmume) · [上游存档读写源码](https://github.com/TASEmulators/desmume/blob/release_0_9_11/desmume/src/mc.cpp)

```sh
cp 'DeSmuME Save Probe.nds' Probe.nds
mkdir -p config
XDG_CONFIG_HOME="$PWD/config" SDL_VIDEODRIVER=dummy SDL_AUDIODRIVER=dummy \
  timeout 3s desmume-cli --save-type=6 --disable-sound --disable-limiter --3d-engine=0 Probe.nds
sha256sum config/desmume/Probe.dsv
```

DeSmuME 生成的 `Probe.dsv` 共 524,410 字节，文件内容无需更改。前 524,288 字节中只有 `0x065432` 处的 `0x5E` 和擦除值 `0xFF` 不同。尾部 6 个 32 位小端字段依次为 `524288, 524288, 6, 0, 524288, 0`。本轮生成的 DSV SHA-256 是 `bf542f77f4119cc34ba473fc1e2e6dd94592a21ffd414bef7014fd6f10346aad`，原始闪存 SHA-256 是 `156a75663177c2e500a8580d1c9d50518a39123c6918b1dbce8b6ad9a2129f62`。

独立内核测试把这份 DSV 的原始有效载荷送入签名版 melonDS，再冷启动只读诊断。ARM9 通过 SPI 读到 `0x5E`，退出后 524,288 字节全部一致。Swift 导入解析器也从同一份 DSV 解出了上述闪存哈希。

签名版 0.34.0 通过「更多 → 导入游戏内存档」直接选择了同一个 DSV。应用保留了原来的 512 KiB 存档，重启当前游戏后 ARM9 立即读回 `0x5E`。退出并重新打开应用后，卡带仍读到同一个值，保存的原始字节也一致。自动化测试在原始和 3× 模式下覆盖了导入、重启及损坏文件拒绝。 [应用实测](../dist/Verification/Handheld-DS-DeSmuME-Import.png) · [自动化测试](HandheldStudioTests/DSSaveImportTests.swift)

## NO$GBA 格式交叉检查

按格式构造的未压缩和 RLE 容器都包含同一份 512 KiB 闪存。Swift 解码器和 DeSmuME 0.9.11 的转换器都恢复了相同的闪存哈希。这个旧版 DeSmuME 在写完正确的 DSV 后退出异常，重新启动后成功加载了转换得到的 DSV。 [上游 NO$GBA 转换源码](https://github.com/TASEmulators/desmume/blob/release_0_9_11/desmume/src/mc.cpp#L1090-L1215)

两份构造样本也分别通过签名版文件选择器导入，验证了旧档备份、游戏重启和冷启动后的 SPI 读回。另行尝试的官方 NO$GBA 3.06 DOS 版在装入诊断卡带时提示 `Cartridge not found`，该模拟器直接生成的存档仍待实测。 [签名版和自动化实测日志](../dist/Verification/DS-Save-Import.log)
