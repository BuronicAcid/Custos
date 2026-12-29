# Custos 0.4.0 (6) Steam 验收

2026-12-29，Apple Silicon Mac 和 iOS 共用 Rust 会话、持有权验证、内容下载和在线游玩状态。账号、二维码和授权凭据不写入验收记录。

| 项目 | 结果 |
|---|---|
| macOS 在线登录与持有权 | 手机 Steam 令牌确认登录，核对本人游戏库、Balatro 授权票据、当前公开分支和 Mac 下载清单，进入已拥有状态。 |
| macOS 在线下载 | 从 Steam 下载并导入 1.0.1o-FULL，AppID `2379780`，Depot `2379782`，Build `17459173`，Manifest `1898957422191678575`。入库文件 55,986,487 字节，SHA-256 为 `48c7a0791796a969d2cd0891ebdc9922b2988eb5aaad8ad7a72775a02772e24e`，与本机 Steam 原件一致。 |
| macOS 在线游玩 | 实际游戏启动后进入上报状态，退出后清空并刷新。用户核对 Steam 总时长从 74 小时 7 分钟变为 74 小时 10 分钟，增加 3 分钟。 |
| iOS 模拟器登录与下载 | iPhone 18 Pro 的游戏库入口测试通过。Xcode 链接时写入模拟器钥匙串权限，首次访问返回空记录。改用 UIKit 生命周期判断二维码可见性后，用户完成扫码。本人持有权验证和 Steam 下载通过，两端 Build、Manifest、字节数和完整 SHA-256 均一致。使用 `cmp` 确认两端入库文件与桌面 Steam 原件逐字节一致。 |
| iOS 模拟器在线游玩 | 实际实例运行约 4 分钟后返回启动器。状态依次为开始上报、停止上报、Steam 总分钟数增加。此构建只记录变化方向，未记录增加的具体分钟数。实例运行锁已释放。 |
| iOS 模拟器登录恢复 | 退出游戏后重启应用，钥匙串恢复登录，无需再次扫码，Steam 再次确认账号持有 Balatro。 |
| iPhone Air 真机 | iOS 27.3，Steam 3.10.14。开发签名校验通过。Custos 从 0.3.2 (5) 原位升级到 0.4.0 (6) 并启动，应用数据目录中有 5 个实例目录。用户确认同机按钮能打开 Steam，但客户端要求重新扫码，未完成授权。真机跨设备扫码、下载和计时仍待验证。 |
| 离线回归 | 14 项 Rust 测试通过，覆盖授权异常、家庭共享、下载重试、重复文件损坏、登录切换与多实例。游戏导入、管理和两端生命周期回归通过。Mac 使用真实 Runtime 与合成游戏复测正常进入、初始化失败及游戏报错。 |

Mac 账号实测使用本轮首个构建。随后补充了空授权响应检查、CDN 授权重试、重复文件完整性校验与短暂时长查询失败的处理，重新构建两端并复核签名、版本与资源。模拟器账号实测使用修订后的内核。两个安装包均不含游戏归档。当前仅验收在线时长，未做离线补报、Steam 云存档或成就同步。

### iPhone 同机确认

核对 Madeira 提交 `10e871fc` 的[登录模型](https://github.com/willfaust/Madeira/blob/10e871fc0c24883b57fa4607d3e74d281c38d4d3/app/Madeira/SwiftSteam/SteamSignIn.swift#L186-L198)、[同机按钮](https://github.com/willfaust/Madeira/blob/10e871fc0c24883b57fa4607d3e74d281c38d4d3/app/Madeira/SwiftSteam/SteamSignInView.swift#L173-L190)和[测试范围](https://github.com/willfaust/Madeira/blob/10e871fc0c24883b57fa4607d3e74d281c38d4d3/docs/STEAM_SIGNIN.md#L173-L179)。两边都将 Steam 返回的二维码原始链接交给系统打开。Custos 额外限定为 Universal Link。iPhone Air 上已经跳进 Steam，客户端要求重新扫码。没有证据表明放宽链接打开方式可以解决。Madeira 另有账号密码配合 Steam Guard 的流程，同机二维码跳转没有成功实测记录。Custos 保留现有扫码和钥匙串恢复方式。

### 重复验证

在项目根目录执行 README 的测试命令。以下检查需要联网。Rust 握手测试收到 Steam 登录码后断开。模拟器检查需要在指定的测试设备上安装模拟器构建，并保持应用关闭。探测模式发现已保存的登录信息时跳过恢复，避免使用真实账号。

```sh
cargo test --locked --lib steam_qr_handshake -- --ignored
SIMCTL_CHILD_CUSTOS_STEAM_PROBE=1 xcrun simctl launch --console "$UDID" com.bernic.custos -CustosSteamLogin
```

在空钥匙串的测试设备上，确认出现 `keychain=empty` 和 `Steam qr` 后终止探测。手动验收时正常打开应用，从游戏库扫码，下载完成后运行实例，退出并刷新，比较 Steam 返回的总分钟数。单独看到 `playing=true` 只确认客户端发出了游玩状态。

# Custos iOS 0.3.2 验收

2026-12-09 22:11 的 iPhone Air Jetsam 记录显示，Custos 进程 57090 达到单进程内存上限，记录为 216064 个 16 KiB 页。同一进程的运行日志显示，启动时注入了 327 个图集，切换语言时又进入了资源初始化。

模拟器测试使用与真机实例内容摘要一致的七个包和独立存档。通过游戏语言菜单回调从英文切到简体中文，再切回英文。三次进入主菜单均记录了对应语言，整个往返只有一份启动记录，最终正常退出到启动器。使用 `tests/fixtures.py --with-language` 可创建语言回归实例。

# Custos iOS 0.3.1 验收

iPhone Air 的 0.3 日志记录了退出后再次启动时的 `Failed to initialize filesystem: already initialized`。0.3.1 在返回启动器之前结束游戏的存档、音频及已启动的 HTTP 工作线程。

iOS 模拟器在同一进程中依次启动 A、A、B。每次从游戏主菜单执行退出回调后都回到启动器，三次运行日志均记录了对应实例进入主菜单。退出前排入存档请求，解压后 A、B 分别为预期的 MarkerA、MarkerB。B 安装了 All in Jest 0.7.2a，游戏报告一个 GLSL ES 着色器回退。真机已安装 0.3.1 (4)，本轮交互验收在模拟器完成。

# Custos 0.3 验收

- macOS 使用独立测试实例加载 Steam 游戏和 All in Jest 0.7.2a，经过主菜单、开局和写入可读存档。测试日志记录了 Lovely 0.10.0。
- iOS 模拟器在同一进程先后创建两个 LuaJIT 状态。两次均通过 `require("lovely")` 取得 0.10.0，各自使用指定的 Mod 和日志目录。第二次读取第一次设置的 Lovely 变量为空。
- 游戏导入、实例隔离、日志恢复和本地整合包测试通过。iCloud 同步和快照导入导出已移除。
- iPhone 游戏内点击退出、返回竖屏启动器、再次启动实例以及隐藏退出按钮的交互等待手动验收。

# Custos 0.2 验收

2026-12-09，Apple Silicon Mac 和 iPhone Air 均安装了 0.2 构建。两端的应用图标由 Custos.icon 编译。

| 项目 | 已验证的范围 |
|---|---|
| 游戏仓库 | 从公开仓库重新下载 1.0.1o-FULL 游戏归档，SHA-256 与原件一致。该 Mac 的 URLSession 检索完整清单时遇到一次 TLS 错误，随后原生 HTTPS 请求收到了清单数据。 |
| Mod 浏览与导入 | 原生索引读取代码解析了 438 个条目。通过索引下载的 Fickle Fox 归档在内核识别为 fickleFox 0.5.0，提供的中文 IMM ZIP 识别为 balatro_imm 2.6.2。 |
| 整合包与快照 | 在两个独立库间导出、应用与恢复，检查固定版本、禁用状态、平台适配保留、存档字节及损坏快照拒绝。重命名、移除 Mod、删除实例和清理缓存通过回归测试。 |
| iPhone 启动和操作 | 真机切换五个标签页，关闭移动拖放后启动游戏。竖屏启动器转为横屏游戏，冷启动回到竖屏。运行日志确认 Steamodded 和 UIKit 触感生成器初始化。触感强弱由持机者体验确认。 |
| Mac 游戏运行 | 双实例开局、保存、续局、Mod 报错恢复测试通过。 |
| iCloud | Mac 通过文件协调器向 iCloud 云盘写入完整快照。测试时 macOS 文件提供方报告账号服务不可达（4355），手机文件选择器报告同步已暂停。跨设备实际送达、手机恢复和回传等待手动验收。 |

运行方法见 [README](README.md)。历史验证如下。

# Custos 0.1 首期验收

2026-12-08，在 Apple Silicon Mac 和一台 iPhone Air 上使用 Steam 游戏包 `1.0.1o-FULL` 完成验证。两端游戏内容 SHA-256 均为 `48c7a0791796a969d2cd0891ebdc9922b2988eb5aaad8ad7a72775a02772e24e`。

| 场景 | 得到的结果 |
|---|---|
| 导入与版本固定 | 对同一归档重复导入返回同一内容标识。内容不同、显示版本相同的归档可并存。损坏归档、缺少入口和不安全路径的输入被拒绝。融合 EXE 测试使用合成可执行前缀。 |
| iPhone 文件导入 | 在空游戏库中用系统文件选择器选取本机的 Balatro.love，导入后出现版本和创建实例入口。由设备取回的游戏内容标识与 Mac 相同。 |
| macOS 实例 | A、B 在独立游戏进程同时运行，各自只加载自己的测试标记。游戏生成两个存档，重启各自的进程后从原存档恢复。 |
| iPhone 实例 | 原生启动器分别启动 A 和 B。手机回收的运行清单与游戏打印的存档路径、Mod 路径相符。两个实例分别写出非空的 `1/save.jkr`。A 重开读到 `Z1739WCP`，B 重开读到 `TUTORIAL`，各自保留专属测试标记。 |
| Mod 故障 | 在 B 的 Mod 初始化中抛出 Lua 异常。Mac 的日志返回异常和堆栈。iPhone 冷启动后通过原生界面打开日志，找到该错误并关闭对应开关。两端均再次成功续玩 A 和 B。 |
| iPhone 游戏操作 | XCTest 发出一次选牌、一次点击出牌、一次从商店向持有区拖动的系统触摸。游戏记录 1 张选中、1 次出牌，并确认购入 The Empress 后金额从 100 降为 97。 |
| 安装包 | 从发布 ZIP 和 IPA 分别解包并通过签名核验，两个归档均不含 Balatro 游戏包。Mac 使用本地签名，IPA 使用设备开发签名。 |

开局、存盘和读档测试由专用 Mod 调用游戏函数。触摸测试由专用 Mod 准备场景、记录结果，输入由 XCTest 产生。测试 Mod 未随安装包分发。震动手感需要持机体验确认。
