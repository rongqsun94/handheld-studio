# Eden 的 Switch 图形宏复测

在 Apple M2 Max 上，使用独立配置对比官方 Eden 0.2.1 ARM64 和基于同一稳定版的回移植构建。两者都使用 MoltenVK 1.4.1、Vulkan 和掌机 1×。回移植保留稳定版渲染路径，并在查找结果可能因宏表插入而失效之前复制宏指令。 [Eden 上游修复](https://git.eden-emu.dev/eden-emu/eden/commit/54046ac60ef5d8876b550be2546b89d48751de7e) · [Switchbrew 实测源码](https://github.com/switchbrew/switch-examples/tree/669786898205b7beb25ff1731e72982e6d0397d3/graphics/deko3d)

| Switch 样本 | 官方 0.2.1 | 回移植构建 |
| --- | --- | --- |
| 原样 Deko3D 三角形 | 宏执行时触发 `std::length_error` 并退出 | 实际绘出三角形和完整的颜色渐变。 [原生画面](../dist/Verification/Eden-Macro-Triangle.png) |
| 原样 Deko3D 08 延迟着色 | 选中 08 后触发相同异常 | 实际绘出转动的茶壶，两张原生截图的抽样点中有 11,258 个明显变化。 [画面 A](../dist/Verification/Eden-Macro-Deferred-A.png) · [画面 B](../dist/Verification/Eden-Macro-Deferred-B.png) |
| 原样 Deko3D 09 计算着色器 | 选中 09 后触发相同异常 | 实际绘出随时间移动的波形，两张原生截图有 1,470 个抽样点明显变化。 [画面 A](../dist/Verification/Eden-Macro-Compute-A.png) · [画面 B](../dist/Verification/Eden-Macro-Compute-B.png) |
| 开源 2048 | 实际显示游戏并响应键盘移动 | 实际显示游戏并响应向右移动，两张原生截图有 2,875 个抽样点明显变化。 [输入后的画面](../dist/Verification/Eden-Macro-2048-Input.png) |

画面来自 Eden 自带的截图工具，尺寸为 1280×720。比较时在画面中央区域每隔四个像素取样，共取 33,428 点。任一 RGB 通道的差达到 16 算作明显变化。08 的一次试跑在窗口从虚拟屏幕切换到主屏幕时报告了 Vulkan 设备丢失，等窗口稳定后重跑得到了上表的动画。 [Eden 的窗口切换问题](https://git.eden-emu.dev/eden-emu/eden/pulls/4660) · [运行记录](../dist/Verification/Eden-Macro-Compatibility.log)

签名的 Handheld Studio 0.40.0 在 Apple M2 Max 和 macOS 27.2.1 上从游戏库启动修补版，加载了该游戏的 3× 设置并绘出完整渐变。两份原始 Eden 配置逐字节一致。之后点击 2048 卡片，游戏库启动了预先选择的官方构建。修补版面向 Apple 芯片，最低系统版本为 macOS 27.2。 [打包版画面](../dist/Verification/Handheld-Eden-Graphics-Triangle.png) · [启动与签名复测](../dist/Verification/Eden-Macro-Studio.log)

0.45.0 从「Eden 应用」为三角形样本启用图形修复版。完全退出并重新打开应用后，点击卡片即可使用修复版。测试核对了实际启动的二进制哈希、3× 设置和画面颜色。清除游戏的设置也经过验证，2048 始终按自己的选择在标准构建中运行。 [持久化复测](../dist/Verification/Eden-Graphics-Preference.log) · [修复版画面](../dist/Verification/Handheld-Eden-Preference-Triangle.png) · [标准版画面](../dist/Verification/Handheld-Eden-Preference-Standard-2048.png)

0.62.0 的签名包在 macOS 27.2.1 上从普通游戏卡片启动默认 Eden。0.61.0 默认构建触发宏异常的原样三角形和 09 在 0.62.0 都绘出了原生画面，且保留了 2048 的键盘输入和三份样本的正常退出。09 首轮停留在已选中条目的菜单，确认输入送达后复测得到移动波形。 [签名包对照](../dist/Verification/Eden-Default-Macro-Studio.log)

0.62.0 的默认 Eden 在 1× 与 2× 缩放显示器间移动同一个公开三角形样本时，三轮都触发了 Metal 设备丢失。0.63.0 对换链前的 GPU 资源做同步，并先提交已经成功取得的画面。四轮共 96 次跨屏移动后均有完整画面，进程也均正常退出。另有一轮实测跳过了已解除映射的 GPU 查询写入。 [跨屏验证](../dist/Verification/Eden-Mac-Swapchain.log) · [移动后的画面](../dist/Verification/Eden-Cross-Display-After.png)

## 复现方法

1. 用项目的公开样本构建流程生成 `deko_examples.nro` 和原样三角形。项目也已收录作者发布的 2048。 [样本构建和下载](new-switch-homebrew.md) · [三角形构建命令](switch-graphics.md#构建三角形样本) · [2048 来源](../FIXTURES.md)
2. 用独立配置在两种构建中运行同一份样本。对 `deko_examples.nro`，等窗口稳定并显示选单后按右方向键到 09。要试跑 08，再按上方向键。确认星号在目标行后按 Switch A，默认键盘按键为 C。
3. 用 Eden 的 ⌘P 截取原生画面，并参照同一次运行的日志确认程序和 GPU 状态。退出或停止模拟器后再运行下一份材料。
