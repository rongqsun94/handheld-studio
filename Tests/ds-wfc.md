# DS 基础网络复测

原创 BlocksDS 诊断程序通过 DS 固件设置连接 melonDS 的虚拟接入点，用 DHCP 得到 `10.64.0.16`。它向虚拟路由器发 UDP 请求，macOS 在 `127.0.0.1` 接收。诊断先忽略回环服务发来的错误数据，再发送一次请求并核对正确返回值。 [诊断源码](ds-wfc-guest.c) · [melonDS DS 网络选项](https://docs.libretro.com/library/melonds_ds/#wi-fi)

在项目根目录用现有 Lima 开发环境构建，再使用签名应用的常规 DS 内核运行诊断。

```sh
bash Tests/build-ds-wfc-fixture.sh
python3 Tests/ds-wfc-behavior.py
```

复测覆盖实际 DS 客体的接入点关联、动态地址和双向 UDP。测试通过本机回环完成，无需零售游戏、原机系统文件或外部服务器。游戏目录中的 WFC 登录、神秘礼物和交换仍待对应游戏测试。 [运行记录](../dist/Verification/DS-WFC-Loopback.log)

## 自定义 DNS 复测

```sh
bash Tests/build-ds-wfc-fixture.sh
python3 Tests/ds-wfc-behavior.py --dns
python3 Tests/ds-wfc-behavior.py --dns --opengl
```

诊断卡带先关联虚拟接入点，再从 DS 固件读取第一组连接的两个 DNS 字段。客体用 BlocksDS 的解析器查询 `handheld-wfc.test`，并核对返回地址 `192.0.2.41`。测试版卡带把 DNS 端口映射到本机非特权端口 46786，查询地址仍由客体从固件读取。两端通信仅经过本机回环。 [DS 诊断源码](ds-wfc-guest.c) · [本机应答器](ds-wfc-behavior.py)

也可以运行 `python3 -u Tests/ds-wfc-behavior.py --serve-dns`，再在打包应用的「DS 系统资料」保存 `10.64.0.1`。从游戏库启动 `.build/ds-wfc-fixture/wfc-dns.nds`，看到 `WFC DNS PASS` 即通过。复测完成后可清空测试地址，保存以恢复内核默认 DNS。

签名版 0.46.0 通过地址校验、重开后从游戏库启动、解析器回包和恢复默认 DNS 的复测。 [设置画面](../dist/Verification/Handheld-DS-DNS-Setup.png) · [客体解析画面](../dist/Verification/Handheld-DS-DNS-Guest.png) · [本机记录](../dist/Verification/DS-Custom-DNS-Studio.log)
