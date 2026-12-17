# GB、GBC、GBA 和 DS 的上游运行记录

查询日期为 2026-12-16，覆盖截图中的 21 款游戏。表中的用户报告只支持所写的设备、模拟器构建和游戏场景。日版卡带编号和哈希来自项目识别目录。39 款游戏在本机仍待逐款使用零售备份验收。 [卡带识别目录](Resources/PokemonCatalog.json) · [本机验收](Compatibility.md) · [3DS 与 Switch 上游记录](UpstreamCompatibility.md)

## GB 和 GBC

SameBoy #720 是一份覆盖七个日版的 Apple 芯片用户报告。该报告使用 M1 MacBook Air 和 M4 MacBook Pro，未注明各次所用的 SameBoy 构建。Handheld Studio 单机使用 mGBA，双人联机线使用 SameBoy 1.0.5。原创样本已验证双端收发和 MBC3 时钟数据跨会话恢复。 [SameBoy 报告 #720](https://github.com/LIJI32/SameBoy/issues/720) · [SameBoy 1.0.5](https://sameboy.github.io/downloads/) · [联机线测试](Tests/gb-link-behavior.py)

| 日版 | 上游实证与验收重点 |
|---|---|
| 红 | SameBoy 的多款长时间游玩报告未记录此作随机重启。mGBA 多窗口曾报告与《蓝》连接失败，也有一次交换已完成、关闭后存档变空的报告。应验证交换后两边都能重新读档。 [SameBoy #720](https://github.com/LIJI32/SameBoy/issues/720) · [mGBA #3051](https://github.com/mgba-emu/mgba/issues/3051) · [mGBA #3176](https://github.com/mgba-emu/mgba/issues/3176) |
| 绿 | SameBoy 的多款长时间游玩报告未记录此作随机重启。日版《绿》的交换、对战和持久存档缺少独立的上游记录。 [SameBoy #720](https://github.com/LIJI32/SameBoy/issues/720) |
| 蓝 | SameBoy 的多款长时间游玩报告未记录此作随机重启。mGBA 的《红／蓝》互连和关闭后存档报告同时涉及《蓝》，应纳入备份验收。 [SameBoy #720](https://github.com/LIJI32/SameBoy/issues/720) · [mGBA #3051](https://github.com/mgba-emu/mgba/issues/3051) · [mGBA #3176](https://github.com/mgba-emu/mgba/issues/3176) |
| 皮卡丘（黄版） | SameBoy 的多款长时间游玩报告未记录此作随机重启。另有 Windows 11 Libretro 报告在强制 GBC 模式时部分精灵图层消失，用户在原版 GB 与 SGB 模式未见同样问题。维护者在当时的独立版也未复现。 [SameBoy #720](https://github.com/LIJI32/SameBoy/issues/720) · [SameBoy #566](https://github.com/LIJI32/SameBoy/issues/566) |
| 金 | SameBoy 日版报告在取得 16 枚徽章后遇到随机重启。mGBA 0.10.5 的《金／银》双窗口交换另有冻结报告。应验证长时间游玩、城都进度、时钟和双端存档。 [SameBoy #720](https://github.com/LIJI32/SameBoy/issues/720) · [mGBA #3443](https://github.com/mgba-emu/mgba/issues/3443) |
| 银 | SameBoy 日版报告已玩到约 4 枚徽章，并在交替游玩《金／银／水晶》时遇到随机重启。应独立测试《银》的电池存档、时钟以及《金／银》两端交换。 [SameBoy #720](https://github.com/LIJI32/SameBoy/issues/720) · [mGBA #3443](https://github.com/mgba-emu/mgba/issues/3443) |
| 水晶 | SameBoy 同一日版报告已玩到约 4 枚徽章。mGBA 另有战斗放出精灵时卡顿及意版小皮丘叫声杂音报告。时钟、长时间游玩和战斗音频仍需要当前构建复测。 [SameBoy #720](https://github.com/LIJI32/SameBoy/issues/720) · [mGBA #2866](https://github.com/mgba-emu/mgba/issues/2866) · [mGBA #1178](https://github.com/mgba-emu/mgba/issues/1178) |

## GBA

mGBA 固定版本的卡带覆盖表为这五个日版编号指定 128 KiB Flash。红宝石、蓝宝石和绿宝石另启用 GPIO 实时时钟。本机诊断使用这些编号验证了两个 Flash 存储区的写入与重新打开后的读取。运行 `python3 Tests/gba-flash-behavior.py --check-local-rtc`，还会用签名应用包里的 mGBA 核心检查三个 RTC 配置在上海和洛杉矶两个进程时区的本地日期和时间，包括每个存档重新打开后。两次测试读取到了各自时区的正确日期和时间。 [固定版本的覆盖表](https://github.com/libretro/mgba/blob/0756cfb071bf1031b60777cfa02efa360a015c32/src/gba/overrides.c#L101-L148) · [Flash 和 RTC 诊断](Tests/gba-flash-behavior.py)

| 日版 | 编号 | 上游实证与验收重点 |
|---|---|---|
| 红宝石 | `AXVJ` | macOS mGBA 0.8 beta 1 有用户完成《红宝石》到《绿宝石》的交换。Windows mGBA 0.10.5 和一个 0.11 开发版的报告记录游戏时钟与本地时区存在偏差。 [mGBA #1591](https://github.com/mgba-emu/mgba/issues/1591) · [mGBA #3570](https://github.com/mgba-emu/mgba/issues/3570) |
| 蓝宝石 | `AXPJ` | 同一份 Windows 报告也覆盖该作的时区偏差。mGBA 0.6.1 另有与《绿宝石》进入交换房间时通讯中断的历史报告。 [mGBA #3570](https://github.com/mgba-emu/mgba/issues/3570) · [mGBA #1031](https://github.com/mgba-emu/mgba/issues/1031) |
| 火红 | `BPRJ` | 上游有游玩一段时间后菜单音效失真的报告，刚启动时正常。可分别在新启动和连续游玩之后检查音频。 [mGBA #3103](https://github.com/mgba-emu/mgba/issues/3103) |
| 叶绿 | `BPGJ` | 上游有调快游戏文字速度后对话无法完整显示的报告。应验证三档文字速度以及关闭进程后读档。 [mGBA #2806](https://github.com/mgba-emu/mgba/issues/2806) |
| 绿宝石 | `BPEJ` | macOS 0.8 beta 1 同一用户报告与《红宝石》可以交换，两份《绿宝石》彼此连接失败。维护者在后续联机代码重写后关闭该报告，未附该配对的复测。Pop!_OS 的旧版 RTC 启动提示问题有明确修复提交。 [mGBA #1591](https://github.com/mgba-emu/mgba/issues/1591) · [mGBA #2276](https://github.com/mgba-emu/mgba/issues/2276) |

## Nintendo DS

本机的九组日版编号诊断完成了 512 KiB 存档写入及重开读取。其中六组验证了 `IR` 卡带识别和存档命令转发，四组以第 5 世代双模式卡带头进入 DS 模式。专用联机内核在两个独立进程中验证了红外命令 `0x01`、`0x02`、184 字节收发和游戏内存档恢复。CC0 无线样本验证了本地无线的主机发现、连接和双向数据帧。原版 C-Gear 操作仍待验收。 [DS 卡带测试](Tests/ds-cartridge-behavior.py) · [红外测试](Tests/ds-infrared-behavior.py) · [无线测试](Tests/ds-local-wireless.md) · [固定版本卡带源码](https://github.com/melonDS-emu/melonDS/blob/16f127dbb587a73371827ce79689c5d237c4b59b/src/NDSCart/CartRetailIR.cpp)

| 日版 | 编号 | 上游实证与验收重点 |
|---|---|---|
| 钻石 | `ADAJ` | melonDS 早期桌面 OpenGL 报告从此作开始记录地图黑线，报告使用软件渲染时未复现。melonDS DS 用户在 `#213` 也报告该作的探险套装问题已修复。 [melonDS #458](https://github.com/melonDS-emu/melonDS/issues/458) · [melonDS DS #213](https://github.com/JesseTG/melonds-ds/issues/213) |
| 珍珠 | `APAJ` | Windows 10 上的 melonDS DS 1.1.1 有使用探险套装进入地下时卡死的报告。验收需要从主界面进入地下，走动并返回地面。 [melonDS DS #213](https://github.com/JesseTG/melonds-ds/issues/213) |
| 白金 | `CPUJ` | 有 Steam Deck 独立版运行时地形接缝出现黑色像素的报告。另有 melonDS 1.0 RC 与 Nightly `fd279be` 中聒噪鸟录音无法播放的记录，维护者之后复测的是另一款软件的麦克风。 [melonDS #1684](https://github.com/melonDS-emu/melonDS/issues/1684) · [melonDS #2360](https://github.com/melonDS-emu/melonDS/issues/2360) |
| 心金 | `IPKJ` | Windows 11、melonDS 1.1 用户报告可启动，切换到 DSi 模式时走出卧室黑屏。意版在另一个 Windows 11 Libretro 报告中读档出现通讯错误，内核版本未提供。 [melonDS #2691](https://github.com/melonDS-emu/melonDS/issues/2691) · [melonDS DS #254](https://github.com/JesseTG/melonds-ds/issues/254) |
| 魂银 | `IPGJ` | melonDS 用户报告 DSi 模式读档时可能停机或崩溃，DS 模式未遇到该崩溃。旧版内核 1.0.2 也记录了《心金／魂银》对话框放大时的显示问题。 [melonDS #2359](https://github.com/melonDS-emu/melonDS/issues/2359) · [melonDS DS #153](https://github.com/JesseTG/melonds-ds/issues/153) |
| 黑 | `IRBJ` | iPhone 12 的 Delta 用户已进行到摩天轮剧情，并报告存档失效和切换 C-Gear 时冻结。该记录缺少与当前 Mac 内核构建的对照。 [melonDS #2016](https://github.com/melonDS-emu/melonDS/issues/2016) |
| 白 | `IRAJ` | 2026 年 10 月的用户报告已进行到摩天轮，但进入场景时黑屏且音乐继续。关闭 C-Gear 时另见崩溃，报告未提供平台和核心版本。 [melonDS #2786](https://github.com/melonDS-emu/melonDS/issues/2786) |
| 黑 2 | `IREJ` | 有 Android 分支的美欧版在 DS 模式崩溃的报告，原作者注明使用了不同项目。另有覆盖《黑／白／黑 2／白 2》流程的桌面用户报告了部分场景的渲染问题。 [Android 分支报告 #2651](https://github.com/melonDS-emu/melonDS/issues/2651) · [melonDS #1530](https://github.com/melonDS-emu/melonDS/issues/1530) |
| 白 2 | `IRDJ` | Windows 开发版曾在与 NPC 交换后黑屏。后续多位用户在第 4 号道路复现，其中包括带 melonDS DS 的 RetroArch 1.21.0。关闭 JIT 并重开游戏后，有用户完成了交换。 [melonDS #1719](https://github.com/melonDS-emu/melonDS/issues/1719) |

内核的默认模式实际运行 JIT。现在可以为单款 DS 游戏选择解释器，重开后会关闭 JIT。验收《白 2》时，应核对两种模式下第 4 号道路的 NPC 交换。另有 melonDS 1.1 的《巡护员》到第 4 世代礼物传输失败报告。 [JIT 交换报告](https://github.com/melonDS-emu/melonDS/issues/1719) · [melonDS #2793](https://github.com/melonDS-emu/melonDS/issues/2793)
