# 3DS 同机无线通信测试

本机使用两份 Azahar 2127.1.1 ARM64 会话和只监听 `127.0.0.1` 的 Handheld Studio 房间服务。两个 3DS 客体通过 `nwm::UDS` 发现、连接并交换数据。客户端读取了主机 beacon 中的 `Test appdata.`。 [Azahar 2127.1.1](https://github.com/azahar-emu/azahar/releases/tag/2127.1.1)

## 测试程序

使用 devkitPro 的 `network/uds` 示例，固定源代码版本为 `be2001fee08cf8ec7d3366e095e83f6f75da8942`。本次在工作区内构建，生成的样本为 `.build/3ds-local-sdk/uds.3dsx`。原版在关联成功后收到 `udsGetApplicationData` 长度 `0x25814` 并退出。测试版在已验证 beacon 负载后进入收发循环，保留 `udsSendTo`、`udsPullPacket` 和发送内容。 [devkitPro UDS 示例源码](https://github.com/devkitPro/3ds-examples/blob/be2001fee08cf8ec7d3366e095e83f6f75da8942/network/uds/source/uds.c)

以下命令可在已有 devkitPro 3DS 工具链的环境中重建样本。

```sh
test_source="$(mktemp -d)/3ds-examples"
git clone https://github.com/devkitPro/3ds-examples.git "$test_source"
git -C "$test_source" checkout be2001fee08cf8ec7d3366e095e83f6f75da8942
python3 - "$test_source/network/uds/source/uds.c" <<'PY'
from pathlib import Path
import sys

path = Path(sys.argv[1])
source = path.read_text()
start = source.index("\t\t//You can load the appdata with this once connected")
end = source.index("\t\tcon_type = 1;", start)
source = source[:start] + source[end:]
source = source.replace("u32 transfer_data, prev_transfer_data = 0;",
                        "u32 transfer_data = 0, prev_transfer_data = 0;")
path.write_text(source)
PY
make -C "$test_source/network/uds"
```

## 启动和验证

1. 执行 `Scripts/build-azahar.sh --local-room` 构建房间服务。选择空闲 UDP 端口，在终端保持服务运行。测试时省略公共房间令牌，并设置会话专用密码。

   ```sh
   port=24872
   room_password="$(openssl rand -hex 16)"
   Cores/arm64/azahar-local-room --room-name "Handheld Studio Loopback" \
       --preferred-app "UDS Diagnostic" --port "$port" \
       --max_members 2 --password "$room_password"
   ```

2. 从项目根目录为两台客体建立各自的配置，然后经 Launch Services 启动两个实例。示例使用本次构建的 ROM，可将 `rom` 改为上一步重建的文件。

   ```sh
   trial="$(mktemp -d)"
   app="$PWD/dist/Engines/Azahar.app"
   rom="$PWD/.build/3ds-local-sdk/uds.3dsx"
   for player in player1 player2; do
       profile="$trial/$player"
       mkdir -p "$profile"/{data,config,cache}/azahar-emu \
           "$profile/data/azahar-emu/sysdata"
       cat > "$profile/config/azahar-emu/qt-config.ini" <<'EOF'
   [UI]
   pause_when_in_background=false

   [Renderer]
   graphics_api=0
   EOF
       open -n -a "$app" \
           --env "XDG_DATA_HOME=$profile/data" \
           --env "XDG_CONFIG_HOME=$profile/config" \
           --env "XDG_CACHE_HOME=$profile/cache" \
           --args "$rom"
   done
   ```

   Azahar 会优先使用应用同级已存在的 `user/`，所以测试使用同级没有该目录的应用。已初始化的本次测试配置在 `.build/3ds-local-sdk/trial/player1` 和 `player2`。其中各自的 `data/azahar-emu` 保存 NAND、日志和 MAC，彼此独立。

3. 在 Azahar 设置的 **System → Username** 中，给两个实例设不同名字。测试使用 `AZAHAR` 和 `StudioTwo`。分别打开 **Multiplayer → Direct Connect to Room**，输入 `127.0.0.1`、端口和同一密码，等待房间显示 2/2。
4. 关闭房间状态窗口并留在房间里。先在主机选择 **Emulation → Restart**，看到 `Creating the network` 后，再在客户端选择 **Emulation → Restart**。客户端应显示主机名和 beacon 负载，然后显示 `Connected`。
5. 在客户端按键盘 `T`，主机应显示来自节点 `0x2` 的 4 字节值 `0x00000040`。在主机按键盘 `H`，客户端应显示来自节点 `0x1` 的 4 字节值 `0x00000010`。

本次验证的私有房间与两个客体截图保存在发行目录。测试覆盖自制程序的 3DS 本地无线数据，宝可梦版本的游戏内交换和对战仍待逐款验证。 [私有房间](../dist/Verification/3DS-Wireless-Room.png) · [主机收包](../dist/Verification/3DS-Wireless-Host.png) · [客户端收包](../dist/Verification/3DS-Wireless-Client.png)
