<p align="center"><img src="Assets/Custos.png" width="104" height="104" alt="Custos"></p>

# Custos

Custos 是 Balatro 的 macOS 与 iOS 启动器。每个实例固定一个游戏版本和一套 Mod，独立保存配置、牌局和运行日志。Apple Silicon Mac 使用侧栏，可以同时运行不同实例。iPhone 的启动器使用竖屏标签页，进入游戏后切换到横屏。

## 开始游玩

1. 打开「游戏库」，点「扫码登录 Steam」，用 Steam 令牌扫码并确认。验证通过后点「从 Steam 下载 Balatro」。也可以手动导入自己的游戏文件，Mac 版位于 Balatro.app 的 `Contents/Resources/Balatro.love`，Windows 版支持带附加游戏归档的 `Balatro.exe`。
2. 选择本地游戏版本，填写名称，创建实例。在「模组」中选择实例，从在线目录、ZIP 或文件夹安装 Mod。
3. 在「实例」中启动游戏。这里也可以复制、重命名或删除实例，导入原 Steam 档位，查看最近五次运行的清单与日志。导入档位时选择含有 `profile.jkr` 的 `1`、`2` 或 `3` 文件夹，目标档位须为空。
4. iPhone 新建实例默认使用 Steam 点击操作。在「操作与触感」打开移动拖放即可切换到 Silk Touch。触感遵循实例和游戏内的两个开关，选牌有轻反馈，游戏反馈按强度分三档。

安装包不含 Balatro 游戏文件，构建启动器也不需要原版 IPA。项目图使用 Custos.png，两个 Apple 应用图标都由 [Custos.icon](Assets/Custos.icon) 编译。

## Steam

Mac 和 iPhone 共用 [Rust 内核](core/src/steam/mod.rs)，通过 [steamwire](Notices/steamwire.txt) 连接 Steam。两端各自登录。首次登录成功后，本机钥匙串会保存凭据，后续可以自动恢复登录。在「游戏库」退出登录可以清除凭据。

iPhone 首次登录建议用另一台已登录 Steam 的设备，扫描自己在 Custos 中刚发起的登录码，并核对设备名称。「在本机 Steam 中确认」可以打开本机 Steam，但客户端可能要求重新扫描。遇到此提示请改用另一台设备扫码。仅安装 Steam 客户端无法保证同机授权成功。

- 下载需要本人账号持有 Balatro，暂不支持家庭共享许可。Custos 核对游戏库和授权票据，查询公开分支的当前版本，从 Steam 下载 Mac 内容库中的 `Balatro.love`。校验分块、归档与本机重复文件后按 SHA-256 入库。下载新版本后已有实例仍固定原版本。
- 先登录并完成验证，再启动从 Steam 下载的版本。手动导入且与已核验的 Steam Mac 原件完全匹配的 1.0.1o-FULL 也可同步。登录和下载失败时，已导入的游戏仍可以在本机运行。
- 游戏进入运行循环后开始上报。Mac 请保持 Custos 进程运行，多实例同时运行只上报一份。iPhone 失去前台时停止上报，回到游戏后恢复。Steam 提示其他设备占用时暂停。退出后可点「刷新游戏许可和时长」查看 Steam 返回的累计分钟数，服务器更新可能有延迟。
- 当前只同步在线游玩状态，离线时间不补传。未接入 Steam 云存档和成就。

## Mod 与整合包

「模组 → 在线浏览」读取 IMM 使用的 Balatro Mod Index，支持按名称、作者或仓库搜索，安装目录指定的归档。Steamodded 在游戏启动时处理 Mod 的依赖和加载顺序。可以在启动器查看实际安装版本与内容摘要、停用或移除单个 Mod。通过「游戏库 → 本机存储」清理无引用的包及过期运行目录。

「整合包」将当前实例的 Mod 文件、固定版本和启停状态保存为一个 `.custospack`。可以导入、导出、删除整合包，创建独立实例，或将整套组合应用到游戏版本相同的现有实例。应用前会要求确认，原存档保留。跨平台恢复时，Custos 使用目标设备的移动或桌面适配。整合包采用 Custos 格式；IMM 的 `export.tar.gz` 使用另一套清单。

iPhone 可在「实例 → 操作与触感」切换游戏主菜单的退出按钮。退出游戏会回到启动器。

## 构建与验证

Apple Silicon Mac 需要 Xcode、Python 3 和 Rust，构建目标为 macOS 14+ 和 iOS 18+。脚本下载固定版本的引擎、依赖和默认 Mod。iOS 从源码构建 Lovely 0.10.0，链接固定版本的 LuaJIT。

```sh
rustup target add aarch64-apple-ios aarch64-apple-ios-sim
python3 scripts/build.py mac
python3 scripts/build.py ios --team "$CUSTOS_TEAM"
python3 scripts/build.py sim
cargo build --locked
cargo test --locked --lib
python3 tests/core.py target/debug/custos-core
python3 tests/management.py target/debug/custos-core
python3 tests/steam_lifecycle.py
```

设备签名需要本机开发证书和包含目标设备的描述文件。构建产物写入 `Dist/`。`.build/` 和 `target/` 属于本机构建及验证目录，均排除在 Git 之外。Rust 内核的 [C ABI](core/custos.h) 供原生宿主使用。运行验证见 [验收记录](VALIDATION.md)。

上游项目包括 [LMM LÖVE](https://github.com/WilsontheWolf/lmm-love)、[LMM Apple Dependencies](https://github.com/WilsontheWolf/lmm-love-apple-dependencies)、[Lovely](https://github.com/ethangreen-dev/lovely-injector)、[Steamodded](https://github.com/Steamodded/smods)、[Silk Touch](https://github.com/HuyTheKiller/SilkTouch) 和 [BMI 精简索引](https://github.com/frostice482/balatro-mod-index-tiny)。

完成验证后可运行 `python3 scripts/clean-build.py` 查看可清理的编译目录，加 `--apply` 执行。保留 Dist 安装包、源码、运行日志和测试结果。
