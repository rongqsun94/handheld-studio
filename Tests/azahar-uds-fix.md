# Azahar UDS 应用数据长度回归

devkitPro UDS 示例在第二台 Azahar 2127.1.1 连接后向 `nwm::UDS` 发送 `GetApplicationData`。服务通过 IPC 的一个 32 位字传回长度，libctru 读取完整的 `cmdbuf[2]`。原实现把长度作为 `u8` 写入，只覆盖最低字节。本机原版样本将 20 字节显示为 `0x25814` 并退出。补丁把这个单独的输出值作为 `u32` 写入。 [Azahar 2127.1.1 服务实现](https://github.com/azahar-emu/azahar/blob/2127.1.1/src/core/hle/service/nwm/nwm_uds.cpp) · [libctru 读取长度](https://github.com/devkitPro/libctru/blob/v2.7.0/libctru/source/services/uds.c)

## 构建和运行回归

`Scripts/build-azahar-uds.sh` 构建并校验独立应用，输出在 `.build/azahar-uds-fix/output/Azahar UDS.app`。需要跑无窗口回归时，可用下方命令构建单独的检查程序。

从 Handheld Studio 项目根目录执行以下命令。Azahar 在构建目录中下载所需的 Qt 6.10.3。本地验证构建使用软件渲染并保留私有房间连接功能。

```sh
session_dir="$(mktemp -d)"
source_dir="$session_dir/source"
build_dir="$session_dir/build"
archive="$session_dir/azahar-2127.1.1.tar.xz"
mkdir -p "$source_dir"
curl -fLSs https://github.com/azahar-emu/azahar/releases/download/2127.1.1/azahar-unified-source-2127.1.1.tar.xz -o "$archive"
printf '%s  %s\n' ec69549178fe097c26f9a9146f57585ae0134e57f9f3d7ccb2309168d2d6659e "$archive" | shasum -a 256 -c -
tar -xf "$archive" --strip-components 1 -C "$source_dir"
patch -d "$source_dir" -p1 < Scripts/patches/azahar-uds-appdata.patch
cp Tests/azahar-uds-ipc.cpp "$source_dir/src/azahar_uds_appdata_test.cpp"
cat >> "$source_dir/src/CMakeLists.txt" <<'CMAKE'

add_executable(azahar_uds_appdata_test EXCLUDE_FROM_ALL azahar_uds_appdata_test.cpp)
target_include_directories(azahar_uds_appdata_test PRIVATE .)
target_link_libraries(azahar_uds_appdata_test PRIVATE citra_common citra_core video_core audio_core)
CMAKE
cmake -S "$source_dir" -B "$build_dir" \
    -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 \
    '-DCMAKE_EXE_LINKER_FLAGS=-framework QuartzCore -framework AppKit -framework Foundation' \
    -DENABLE_QT=ON -DENABLE_QT_TRANSLATION=OFF -DENABLE_FFMPEG=OFF \
    -DENABLE_LIBRETRO=OFF -DENABLE_SDL2=OFF -DENABLE_TESTS=OFF -DENABLE_SCRIPTING=OFF \
    -DENABLE_ROOM=ON -DENABLE_ROOM_STANDALONE=OFF -DENABLE_VULKAN=OFF \
    -DENABLE_BUILTIN_KEYBLOB=OFF -DENABLE_DISCORD_RPC=OFF -DENABLE_LTO=OFF
cmake --build "$build_dir" --target azahar_uds_appdata_test --parallel 8
"$build_dir/bin/Release/azahar_uds_appdata_test" /path/to/uds-upstream.3dsx "$session_dir/profile"
```

回归程序加载公开的 3DS 样本以初始化核心，通过真实服务设置并读回三种长度的数据。它预先给响应槽写入高位值 `0x000258ff`，随后验证服务返回的完整字和负载。本机 ARM64 对照构建显示，原版把 20 字节读为 `0x25814`。修补版的 0、20 和 200 字节均正确。 [原版对照](../.build/azahar-uds-fix/unpatched-ipc.log) · [修补版结果](../.build/azahar-uds-fix/fixed-ipc.log)

## 原样示例联机

在 Handheld Studio 的 Azahar 模拟器设置中选择 `Azahar UDS.app`。两台客体均通过该 Qt 应用启动。联机步骤参照 [3DS 同机通信测试](azahar-local-wireless.md)，这次使用固定版本的原样示例，保留关联后对 `udsGetApplicationData` 的调用。

在只监听 `127.0.0.1` 的房间中，原样客户端显示关联后的 `String from appdata: Test appdata.`。这行日志出现在原样程序验证长度等于 `0x14` 并检查内容之后。主机节点 `0x1` 收到来自节点 `0x2` 的 `0x00000040`，客户端节点 `0x2` 收到来自节点 `0x1` 的 `0x00000010`。两次传输的负载均为 4 字节。 [原样客户端](../.build/azahar-uds-fix/trial-original/original-client-received.png) · [原样主机](../.build/azahar-uds-fix/trial-original/original-host-received.png) · [房间状态](../.build/azahar-uds-fix/trial-original/room-connected.png) · [监听地址](../.build/azahar-uds-fix/trial-original/loopback-port.log)
