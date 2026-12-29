# 构建和测试 Custos 0.5.0

所有命令从仓库根目录执行。四个宿主都通过 [C ABI](core/custos.h) 调用 Rust。引擎、Lovely 和预设的版本在 [Apple 构建脚本](scripts/build.py) 和 [Windows / Android 构建脚本](scripts/portable.py) 中固定。首次构建需要联网，不需要游戏文件或 Steam 账号。

## Rust

使用稳定版 Rust、Git 和 Python 3.10 或更新版本。原生库及命令行工具由同一工作区生成。

```sh
cargo fmt --all --check
cargo clippy --all-targets --locked -- -D warnings
cargo test --locked --all-targets
cargo build --locked
python3 tests/core.py target/debug/custos-core
python3 tests/management.py target/debug/custos-core
```

以下两项需要联网。目录测试会在临时库中下载三份模组与缩略图，不执行模组。Steam 测试仅建立匿名连接，收到登录挑战后即断开。

```sh
python3 tests/catalog_live.py target/debug/custos-core
cargo test --locked --lib steam_qr_handshake -- --ignored
```

Windows 下使用 `python` 和 `target\debug\custos-core.exe`。依赖变化后，在包含两个锁文件对应依赖的环境里运行 `python3 scripts/rust_notices.py --help` 查看许可清单生成方式。

## Windows 构建机

Windows 和 Android 均可直接在 Windows 主机上独立构建。下面列出本次验证的工具版本。建议用短路径放置工作目录与缓存，以免旧工具达到路径长度上限。

- 使用 PowerShell 7、Git、Python 3、Rust stable、Visual Studio 2022 的 C++ 桌面开发组件和 Windows SDK 10.0.26100。使用包含 x64 MSVC、Windows SDK、`LIB`、`INCLUDE` 的开发者终端。
- WinUI 使用 .NET SDK 10.0.405。项目固定 Windows App SDK 1.8.260921001，目标为 `win-x64`，应用自带 .NET 和 Windows App SDK。
- Android 使用 JDK 17、Gradle 8.13、SDK Platform 36、Build Tools 36.0.0 和 NDK r29（29.0.14206865）。配置 `JAVA_HOME`、`ANDROID_HOME` 和 `ANDROID_NDK_HOME`。将 JDK、Gradle 和 SDK 的 `platform-tools` 加入 PATH。
- 从源码构建 Android OpenSSL 时，需要 MSYS2 的 Perl 和 GNU Make。在 Windows 工具路径之后追加 MSYS2 的 `usr\bin`。以下命令以默认 MSYS2 路径为例。

### WinUI 3

```powershell
rustup target add x86_64-pc-windows-msvc
.\scripts\build-windows.ps1
```

脚本先执行隔离的 LÖVE 运行测试，再构建和发布 WinUI，运行 `--custos-self-test`。桌面测试会打开一个使用临时库的窗口。输出为 `Dist\Custos-0.5.0\Custos-Windows-x64.zip`。重新打包前请避免直接在输出目录运行用户副本。

### Android

```powershell
$env:MSYSTEM = 'MSYS'
$env:OPENSSL_SRC_PERL = 'C:\msys64\usr\bin\perl.exe'
$env:PATH += ';C:\msys64\usr\bin'
rustup target add aarch64-linux-android
cargo install cargo-ndk --version 4.1.2 --locked
.\scripts\build-android.ps1 -UnsignedOnly
```

默认构建从固定源码编译 LÖVE，并检查 arm64 ELF 的 16 KB 对齐。`-UnsignedOnly` 会产生已对齐、尚未签名的 APK。也可用 `-Build` 指定独立的构建和缓存目录。向 Gradle 手动传入 `-PcustosRuntime` 时使用该目录下的 `android` 子目录。

**签名**　首次发布自己的发行版，使用 `.\scripts\build-android.ps1 -InitializeSigning`。后续构建只运行 `.\scripts\build-android.ps1`，使用原密钥。脚本以当前 Windows 用户身份保护 `%LOCALAPPDATA%\Custos\Signing` 中的 PKCS#12 密钥和 DPAPI 加密口令。请用受控的离线方式备份密钥和可恢复的口令。仅复制 DPAPI 密文到另一台机器无法保证恢复。丢失原密钥后不能用新密钥覆盖安装旧版。

**模拟器测试**　执行上述原生构建后，在专用的 arm64 模拟器或支持 arm64 转译的 x86_64 模拟器运行。选择测试设备序列号，避免影响其他设备。测试应用包名以 `.debug` 结尾。

```powershell
gradle -p android assembleDebug assembleDebugAndroidTest
$app = @(Get-ChildItem android\build\outputs\apk\debug\*.apk)
$test = @(Get-ChildItem android\build\outputs\apk\androidTest\debug\*.apk)
if ($app.Count -ne 1 -or $test.Count -ne 1) { throw 'Expected a debug APK and its instrumentation APK' }
adb -s $Serial install -r ($app[0].FullName)
adb -s $Serial install -r ($test[0].FullName)
adb -s $Serial shell am instrument -w -e custosOnline 1 -e custosSteam 1 com.bernic.custos.debug.test/androidx.test.runner.AndroidJUnitRunner
```

`custosOnline` 和 `custosSteam` 分别启用联网目录和匿名握手。省略两项可只跑离线测试。签名脚本也会执行 `apksigner verify` 与 `zipalign -c -P 16 4`。

## macOS 和 iOS

需要 Apple Silicon Mac、含 iOS SDK 和图标编译工具的 Xcode，以及命令行工具。各平台依次构建，脚本会重用固定版本的引擎源码。可用 `CUSTOS_BUILD_DIR` 指定独立缓存。

```sh
rustup target add aarch64-apple-ios aarch64-apple-ios-sim
python3 scripts/build.py mac --dist Dist/Custos-0.5.0
python3 scripts/build.py ios --dist Dist/Custos-0.5.0
python3 scripts/build.py sim
python3 tests/steam_lifecycle.py
```

设备开发签名需要本机证书和适用于 `com.bernic.custos` 的开发描述文件。开发包用 `python3 scripts/build.py ios --team "$CUSTOS_TEAM" --dist Dist/device` 单独生成，不要公开分发开发描述文件。

### iOS TestFlight

使用已登录 Apple 开发者账号的 Xcode，将 `CUSTOS_TEAM` 设置为对应团队 ID。App Store Connect 中的应用记录需对应 `com.bernic.custos`。下列命令直接从源码归档，Xcode 在签名前编译图标并打包启动画面、预设、许可和隐私清单。输出目录与 GitHub 的未签名 IPA 分开。请为每次归档选择一个尚不存在的路径。

```sh
archive=Dist/TestFlight/Custos-0.5.0-7.xcarchive
python3 scripts/build.py ios --archive "$archive" --team "$CUSTOS_TEAM" --allow-provisioning-updates
python3 scripts/testflight.py "$archive"
```

第一条构建命令允许 Xcode 管理签名资源。已有可用开发描述文件时可省略 `--allow-provisioning-updates`。本地检查会核对签名、应用标识、版本、设备、符号、隐私清单、图标、预设和归档内容。保留原始归档及 dSYM 供崩溃分析。

以下两条命令单独执行。先运行 `--validate`，Apple 完成在线验证后再按需执行 `--upload`。两个操作都使用 Xcode 自动管理发行签名，保持构建号不变。

```sh
python3 scripts/testflight.py "$archive" --validate
python3 scripts/testflight.py "$archive" --upload
```

上传前检查现有测试组的自动分发设置。上传后在 App Store Connect 的 TestFlight 页面查看「构建版本上传」的处理结果和具体构建状态。脚本不会创建测试组、邀请测试员或提交审核。若有出口合规提示，按应用实际使用的加密方式和发行范围填写。Steam 内容处理使用 Rust 加密库，不能只根据 HTTPS 使用系统接口作答。

### 模拟器模组回归

先安装 XcodeGen，启动指定的测试模拟器并设置 `UDID`。联网测试需要一个全新的测试库目录，若已有同名测试库可移走留存。不要覆盖正常的 `Custos` 数据目录。

```sh
xcrun simctl install "$UDID" .build/products/iphonesimulator/Custos.app
data=$(xcrun simctl get_app_container "$UDID" com.bernic.custos data)
mods="$data/Library/Application Support/Custos-ModTests"
python3 tests/catalog_live.py target/debug/custos-core --root "$mods"
xcodegen generate --spec tests/ios/project.yml
xcodebuild test -project tests/ios/CustosAcceptance.xcodeproj -scheme CustosAcceptance \
  -destination "platform=iOS Simulator,id=$UDID" -only-testing:CustosUITests/ModTests \
  -parallel-testing-enabled NO CODE_SIGNING_ALLOWED=NO
```

单独运行 `ModTests/testCatalogScrolling` 后，使用 `python3 tests/scroll_report.py "$mods/scroll-intervals.json"` 读取五次滑动期间的显示链路回调间隔。`testPageDuringDeceleration` 另测在滚动期间翻页，会生成自己的采样文件。探针只编入模拟器版本，只有隔离目录测试能开启。

### 真实游戏回归

下列测试自行指定本人拥有的游戏文件 `GAME`。用 `tests/mac_runtime.py` 在隔离库中运行双实例、存档和故障恢复。模拟器在单独的 `Custos-RuntimeTests` 目录建立测试实例，退出时立即排入写盘操作，然后再次启动并核对两份存档。

```sh
python3 tests/mac_runtime.py .build/products/macosx/Custos.app "$GAME" --save-and-quit
runs="$data/Library/Application Support/Custos-RuntimeTests"
python3 tests/fixtures.py "$runs" "$GAME" .build/products/iphonesimulator/Custos.app/Presets
xcodebuild test -project tests/ios/CustosAcceptance.xcodeproj -scheme CustosAcceptance \
  -destination "platform=iOS Simulator,id=$UDID" -only-testing:CustosUITests/RuntimeTests/testSaveAndQuit \
  -parallel-testing-enabled NO CODE_SIGNING_ALLOWED=NO
python3 tests/verify_runs.py "$runs/instances"
```

## 发布校验

把四个发行文件放进 `Dist/Custos-0.5.0`，在 Mac 上运行 `python3 scripts/verify_release.py`。校验覆盖归档完整性、启动脚本、预设、第三方声明、架构、Apple 签名状态和 Android ELF 对齐。全部通过后生成 `SHA256SUMS.txt`。APK 的签名有效性以 Windows 构建机的 `apksigner verify` 结果为准。
