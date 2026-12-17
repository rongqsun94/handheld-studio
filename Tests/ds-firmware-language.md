# DS 系统语言复测

右键 DS 游戏，打开「DS 系统语言（下次启动）」。默认跟随当前工作固件，内置固件使用英语。可按游戏选日语、英语、法语、德语、意大利语或西班牙语。应用为手动指定的语言维护独立系统工作目录，原始导入固件与游戏内存档可继续使用。内置双窗向每一位玩家分别传入各款游戏选好的语言，独立 DSi 模式可在自己的设置里选择语言。

```sh
python3 Tests/ds-firmware-language-behavior.py 'dist/Handheld Studio.app/Contents/Resources/Cores/arm64'
swift test --no-parallel --filter 'InputReplayRuntimeTests|dsProfiles|dsNetworkProfiles'
```

原创 ARM9 卡带程序读取启动后实际传给游戏的固件语言字段。测试用原创 BIOS 诊断和人工构造的固件确认原始分辨率及 OpenGL 3× 下的内置英语、保留日语、指定日语及法语与自定义 DNS 共用。挂载公开 Varooom 3D 的双卡路径也读到指定的日语。下载游玩接收端的另一个原创程序直接从固件读到对应语言。Swift 复测使用公开 Quina，检查选项跨游戏库重开、同语言输入回放及切换语言后的回放拒绝。 [公开样本来源](../FIXTURES.md)
