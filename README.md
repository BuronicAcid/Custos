<p align="center"><img src="Assets/Custos.png" width="104" height="104" alt="Custos"></p>

# Custos

Custos 是 Balatro 的 macOS 与 iOS 启动器。每个实例固定一个游戏版本和一套 Mod，独立保存配置、牌局和运行日志。Apple Silicon Mac 使用侧栏，可以同时运行不同实例。iPhone 的启动器使用竖屏标签页，进入游戏后切换到横屏，完全退出 App 即可回到启动器。

## 开始游玩

1. 打开「游戏库」。点「检索 GitHub 版本」，下载所需版本。启动器会校验 SHA-256。也可以从文件选择器导入自己的 Steam 游戏。Mac 版位于 Balatro.app 的 `Contents/Resources/Balatro.love`，Windows 版支持带附加游戏归档的 `Balatro.exe`。
2. 选择本地游戏版本，填写名称，创建实例。在「模组」中选择实例，从在线目录、ZIP 或文件夹安装 Mod。
3. 在「实例」中启动游戏。这里也可以复制、重命名或删除实例，导入原 Steam 档位，查看最近五次运行的清单与日志。导入档位时选择含有 `profile.jkr` 的 `1`、`2` 或 `3` 文件夹，目标档位须为空。
4. iPhone 新建实例默认使用 Steam 点击操作。在「操作与触感」打开移动拖放即可切换到 Silk Touch。触感遵循实例和游戏内的两个开关，选牌有轻反馈，游戏反馈按强度分三档。

公开版本清单与游戏文件在 [GameLibrary](GameLibrary) 中。游戏在运行时取得，构建启动器不需要原版 IPA。项目图使用 Custos.png，两个 Apple 应用图标都由 [Custos.icon](Assets/Custos.icon) 编译。

## Mod 与整合包

「模组 → 在线浏览」读取 IMM 使用的 Balatro Mod Index，支持按名称、作者或仓库搜索，安装目录指定的归档。Steamodded 在游戏启动时处理 Mod 的依赖和加载顺序。可以在启动器查看实际安装版本与内容摘要、停用或移除单个 Mod。通过「游戏库 → 本机存储」清理无引用的包及过期运行目录。

「整合包」将当前实例的 Mod 文件、固定版本和启停状态保存为一个 `.custospack`。可以导入、导出、删除整合包，创建独立实例，或将整套组合应用到游戏版本相同的现有实例。应用前会要求确认，原存档保留。跨平台恢复时，Custos 使用目标设备的移动或桌面适配。整合包采用 Custos 格式；IMM 的 `export.tar.gz` 使用另一套清单。

## iCloud 云盘

Mac 和 iPhone 都在「同步」里选择**同一个 iCloud 云盘文件夹**。在一端上传当前实例，在另一端刷新并选择快照恢复。目标设备须已导入内容哈希相同的游戏。快照包含存档和固定版本的 Mod 包，游戏本体由游戏库单独管理。

每次发布产生独立的 `.custossave` 文件，同时在两端离线游玩也能保留两份进度。恢复会创建新实例。同步页显示文件提供方报告的上传状态或错误。断开文件夹仅撤销启动器保存的目录选择。也可以通过「从文件恢复快照」进行手动传输。

## 构建与验证

Apple Silicon Mac 需要 Xcode、Python 3 和 Rust，构建目标为 macOS 14+ 和 iOS 18+。脚本下载固定版本的引擎、依赖和默认 Mod。iOS 链接上游 Apple 依赖中的 Lovely 和 Lua 运行库。

```sh
rustup target add aarch64-apple-ios aarch64-apple-ios-sim
python3 scripts/build.py mac
python3 scripts/build.py ios --team "$CUSTOS_TEAM"
python3 scripts/build.py sim
cargo build --locked
python3 tests/core.py target/debug/custos-core
python3 tests/management.py target/debug/custos-core
```

设备签名需要本机开发证书和包含目标设备的描述文件。构建产物写入 `Dist/`。`.build/` 和 `target/` 属于本机构建及验证目录，均排除在 Git 之外。Rust 内核的 [C ABI](core/custos.h) 供原生宿主使用。运行验证见 [验收记录](VALIDATION.md)。

上游项目包括 [LMM LÖVE](https://github.com/WilsontheWolf/lmm-love)、[LMM Apple Dependencies](https://github.com/WilsontheWolf/lmm-love-apple-dependencies)、[Lovely](https://github.com/ethangreen-dev/lovely-injector)、[Steamodded](https://github.com/Steamodded/smods)、[Silk Touch](https://github.com/HuyTheKiller/SilkTouch) 和 [BMI 精简索引](https://github.com/frostice482/balatro-mod-index-tiny)。

完成验证后可运行 `python3 scripts/clean-build.py` 查看可清理的编译目录，加 `--apply` 执行。保留 Dist 安装包、源码、运行日志和测试结果。
