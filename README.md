<p align="center"><img src="Assets/Custos.png" width="104" height="104" alt="Custos"></p>

# Custos

Custos 是 Balatro 的多实例启动器。每个实例固定一个游戏版本，分别保存模组、设置、牌局和运行日志。四端共用 [Rust 内核](core/src)，界面各自使用平台原生框架。

[下载 0.5.0](https://github.com/BuronicAcid/Custos/releases/tag/v0.5.0) · [验收记录](VALIDATION.md) · [构建与测试](BUILDING.md) · [第三方软件与许可](Notices/README.md)

| 平台 | 安装包 | 界面与安装 |
| --- | --- | --- |
| Windows 10 2004 及以上，x64 | [Custos-Windows-x64.zip](https://github.com/BuronicAcid/Custos/releases/download/v0.5.0/Custos-Windows-x64.zip) | WinUI 3。完整解压后运行 `Custos.exe`，保留同目录下的资源和运行库。已包含 .NET 10 与 Windows App SDK，程序未做发布者签名。 |
| Android 8 及以上，arm64-v8a | [Custos-Android-arm64.apk](https://github.com/BuronicAcid/Custos/releases/download/v0.5.0/Custos-Android-arm64.apk) | Kotlin、Jetpack Compose 和 Material 3。安装签名 APK。手机使用底部导航，宽屏切换到侧栏和双栏布局。 |
| macOS 14 及以上，Apple Silicon | [Custos-macOS-arm64.zip](https://github.com/BuronicAcid/Custos/releases/download/v0.5.0/Custos-macOS-arm64.zip) | SwiftUI。解压后将 Custos 放进「应用程序」。使用本地签名，未做 Apple 公证。 |
| iPhone / iPad，iOS 或 iPadOS 18 及以上 | [Custos-iOS.ipa](https://github.com/BuronicAcid/Custos/releases/download/v0.5.0/Custos-iOS.ipa) | SwiftUI。公开 IPA 未签名，需要用自己的证书与描述文件签名安装。iPhone 启动器竖屏，游戏横屏。 |

可用 [SHA256SUMS.txt](https://github.com/BuronicAcid/Custos/releases/download/v0.5.0/SHA256SUMS.txt) 核对下载。更新前请备份自己的存档。更换移动端签名或卸载应用可能影响本机数据。

## 开始游玩

1. 打开「游戏库」，使用下方的 Steam 流程下载，或导入自己拥有的 `Balatro.love` 或含游戏归档的 `Balatro.exe`。Mac 的文件位于 `Balatro.app/Contents/Resources/Balatro.love`。
2. 选中游戏版本，填写名称，创建实例。默认提供 Steamodded 和平台适配。下载新版本后，原有实例仍使用创建时的版本。
3. 在「模组」选择目标实例，通过在线目录、ZIP 或文件夹安装。可先复制实例，在副本里试新组合。
4. 回到「实例」启动。要导入原有档位，选择带 `profile.jkr` 的 `1`、`2` 或 `3` 文件夹。目标档位须为空。遇到模组报错时查看该实例的运行日志，停用相关模组后再开。

安装包不含 Balatro 游戏、账号或用户存档。Windows 和 Android 的 `custos.love` 只包含 Custos 的两个启动脚本。游戏和第三方模组会执行代码，请只导入可信文件。

## Steam

在「游戏库」点「扫码登录 Steam」，用另一台已登录的设备扫描自己刚发起的二维码，在 Steam 中核对请求并确认。看到「已验证」后，点「从 Steam 下载 Balatro」。iPhone 上尝试「在本机 Steam 中确认」时，如果 Steam 要求重新扫码，请改用另一台设备。Custos 保留 Steam 的安全确认流程。

- 四端各自登录。Apple 使用钥匙串，Windows 使用当前用户的 DPAPI，Android 使用 Keystore 保护的密钥加密本机会话。正常关闭应用会保留登录记录，「退出登录」清除本机凭据。
- 通过 [steamwire](Notices/steamwire.txt) 核对本人游戏库、授权票据及公开分支清单，再下载 Steam 的 Mac 内容库中可跨平台使用的 `Balatro.love`。不支持家庭共享许可。下载会校验分块、完整文件和游戏归档，按 SHA-256 入库。
- 在启动前完成登录与验证，使用从 Steam 下载的版本。手动导入且与已核验的 Steam Mac 版 1.0.1o-FULL 字节完全一致的文件也可识别。离线时仍能玩已经导入的版本。
- 进入游戏运行循环后才上报游玩状态。桌面端请保持启动器运行，同时开启多个实例只上报一份。移动端离开前台暂停，回来后恢复。Steam 提示其他设备占用时暂停。
- 退出后刷新许可与时长，查看 Steam 返回的累计分钟数。服务器可能延迟更新。目前不补报离线时长，也没有接入 Steam 云存档或成就。

## 模组与整合包

「已安装」与「在线目录」每页最多显示 20 项。搜索会查找所有页中的名称、作者、模组 ID、仓库和类别，切换来源或筛选会回到第一页。点卡片查看说明、来源、版本、依赖和可用操作。图标优先使用可读取的模组图片或目录缩略图，缺图时用名称缩写。依赖需要另行安装。

| 在线来源 | 内容 |
| --- | --- |
| [Balatro Mod Index 精简索引](https://github.com/frostice482/balatro-mod-index-tiny) | 使用索引指定的下载地址及 [BMI 缩略图](https://github.com/kasimeka/balatro-mod-index)。 |
| [Thunderstore](https://thunderstore.io/c/balatro/) | 使用 Balatro 分区的包版本、图标和依赖信息。 |
| [Balatro Mod Ledger](https://github.com/Cheesy-Brik/BaltroModsLedger) | 从社区清单收录 GitHub 项目，下载仓库默认分支，可能包含开发中的内容。 |

「全部来源」合并可确认来自同一仓库的条目，单独选择来源可查看各自的版本。目录先显示缓存，超过 12 小时会尝试刷新，也可以手动刷新。一个来源暂时不可用时，其他来源及上次有效数据仍可浏览。

- Mac 支持拖放导入、详情检查器、`⌘F` 搜索、`⌘R` 刷新和 `⌘⌥← / →` 翻页。Windows 支持拖放、`Ctrl+F` 搜索和打开实例存档目录。
- iPhone 和 Android 默认保留点选操作。按实例开启 Silk Touch 可切换为拖放购买。触感同时受实例开关与游戏设置控制。iPhone 可长按模组或下拉刷新，Android 使用系统文件选择器和系统返回操作。
- `.custospack` 保存模组内容、版本与启停状态。导入时先准备相同版本的游戏，再创建新实例或确认替换现有实例的普通模组。现有存档保留，平台适配使用目标设备的版本。Apple 端还可以将组合保存在本机整合包列表。IMM 的 `export.tar.gz` 采用另一种格式。
