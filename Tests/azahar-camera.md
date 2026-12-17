# 3DS 相机与二维码输入测试

```bash
Tests/build-azahar-camera-fixture.sh --verify
```

脚本用 devkitPro 和 libctru 构建原创 3DS 程序，生成两张含不同测试文本的二维码，并通过已打包的 Azahar 内核将像素送入相机服务。3DS 程序直接读取相机帧并在客体内解码二维码，同时把预览绘制到下屏。测试核对两种图像格式、三个镜头、画面翻转、停止与继续、清除、重启后的输入和新会话隔离。[libctru 相机接口](https://github.com/devkitPro/libctru/blob/master/libctru/include/3ds/services/cam.h) · [quirc v1.2](https://github.com/dlbeer/quirc/tree/542848dd6b9b0eaa9587bbf25b9bc67bd8a71fca) · [原生测试](azahar-camera-behavior.c)

相机测试卡带保存在 `.build/azahar-camera-fixture/camera.3dsx`。可在应用中打开测试卡带，分别选用 `.build/camera-reference/Camera-QR-A.png` 和 `Camera-QR-B.png`。上屏会显示解码文本 `HHSCAM-A` 或 `HHSCAM-B`。清除图片后，上屏显示 `No QR code`。测试截图保存在 `.build/azahar-camera-fixture/frames`。[二维码生成脚本](build-camera-qr-fixtures.py)

实时输入测试把带行尾填充的 BGRA 像素缓冲提交给应用的相机接口，测试两张不同画面、宽屏裁切、停止后清空、切换到本地图片及退出后清空。相机源中断和启动期间关闭游戏也有独立用例。测试用公开工具链构建的诊断程序接收内存中的合成画面。

```sh
HANDHELD_CORES="$PWD/dist/Handheld Studio.app/Contents/Resources/Cores/$(uname -m)" \
  swift test --filter threeDSLiveCamera
```

在签名应用中，使用内置模式打开诊断程序，再从「相机」开启 Mac 相机。经系统授权后，可在关闭面板后观察下屏的实时画面。重新打开面板并关闭相机，或选择一个本地图片，即可停止设备输入。 [macOS 相机授权说明](https://developer.apple.com/documentation/avfoundation/requesting-authorization-to-capture-and-save-media)

另从 devkitPro 下载固定提交的相机示例，以原始 Makefile 构建。软件和 Vulkan 3× 内核均通过两次拍摄、保持上一张照片、清空相机后的第三次拍摄。 [官方示例源码](https://github.com/devkitPro/3ds-examples/tree/be2001fee08cf8ec7d3366e095e83f6f75da8942/camera/image) · [原始像素验证](../dist/Verification/3DS-Camera-Public-Guest.log)
