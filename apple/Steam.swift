import SwiftUI
import Security
import CoreImage.CIFilterBuiltins

// The credential stays out of the library, game directories and observable state.
private actor SteamKeychain {
    struct Failure: Error { let status: OSStatus }

    // Ad-hoc Mac builds have no provisioning profile or entitlement for the
    // data protection keychain. Use the user's local login keychain there.
    private let protected: Bool = {
        #if os(macOS)
        guard let task = SecTaskCreateFromSelf(nil) else { return true }
        return SecTaskCopyValueForEntitlement(task, "com.apple.application-identifier" as CFString, nil) != nil
        #else
        return true
        #endif
    }()

    private var identity: [CFString: Any] {
        var query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: "com.bernic.custos.steam",
            kSecAttrAccount: "session",
            kSecAttrSynchronizable: false
        ]
        #if os(macOS)
        query[kSecUseDataProtectionKeychain] = protected
        #endif
        return query
    }

    func read() throws -> String? {
        var query = identity
        query[kSecMatchLimit] = kSecMatchLimitOne
        query[kSecReturnData] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw Failure(status: status) }
        guard let data = result as? Data, let value = String(data: data, encoding: .utf8), !value.isEmpty
        else { throw Failure(status: errSecDecode) }
        return value
    }

    func save(_ value: String) throws {
        var attributes: [CFString: Any] = [kSecValueData: Data(value.utf8)]
        if protected { attributes[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly }
        let item = identity.merging(attributes) { _, new in new }
        var status = SecItemAdd(item as CFDictionary, nil)
        if status == errSecDuplicateItem {
            status = SecItemUpdate(identity as CFDictionary, attributes as CFDictionary)
        }
        guard status == errSecSuccess else { throw Failure(status: status) }
    }

    func remove() throws {
        let status = SecItemDelete(identity as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure(status: status) }
    }
}

struct SteamState: Decodable, Equatable {
    enum Phase: String, Decodable {
        case signedOut = "signed_out"
        case connecting, qr, checking, ready, downloading, reconnecting, error
    }

    var phase: Phase = .signedOut
    var qr, account: String?
    var owned: Bool?
    var minutes: Int?
    var build: UInt32?
    var progress: Double?
    var error, game: String?
    var playing = false
    var blocked: Bool?
    fileprivate var credential: String?
}

@MainActor @Observable
final class SteamStore {
    static let shared = SteamStore()
    static let openLogin = ProcessInfo.processInfo.arguments.contains("-CustosSteamLogin")
    #if targetEnvironment(simulator)
    // simctl can start the SDL host without propagating argv to Foundation.
    private static let probe = ProcessInfo.processInfo.environment["CUSTOS_STEAM_PROBE"] == "1"
    #endif
    enum Action: String {
        case login, restore, refresh, download, cancel, logout, status
    }

    private(set) var state = SteamState()
    private(set) var saving = false
    private(set) var notice: String?
    private(set) var hasSavedLogin = false
    private(set) var needsRemoval = false
    @ObservationIgnored private var started = false
    @ObservationIgnored private var nextPoll: Task<Void, Never>?
    private let keychain = SteamKeychain()

    // One owner for all windows and for the lifetime of the iOS game process.
    // Leaving the tab must not interrupt a login or drop a one-shot credential.
    func start() {
        guard !started else { return }
        started = true
        restore(fromStartup: true)
    }

    func restore(fromStartup: Bool = false) {
        guard !saving else { return }
        saving = true
        Task {
            let saved: String?
            do {
                saved = try await keychain.read()
                hasSavedLogin = saved != nil
                notice = nil
            }
            catch {
                saved = nil
                notice = "暂时无法读取本机钥匙串。可以重新扫码登录。"
            }
            saving = false
            perform(.status)
            guard state.phase == .signedOut else { return }
            #if targetEnvironment(simulator)
            if fromStartup && Self.probe {
                let keychain = notice != nil ? "unavailable" : (saved == nil ? "empty" : "present")
                let status = "Steam probe keychain=\(keychain) arguments=\(Self.openLogin)\n"
                try? FileHandle.standardOutput.write(contentsOf: Data(status.utf8))
                // This opt-in probe exercises only the anonymous handshake.
                if saved == nil { perform(.login) }
                return
            }
            #endif
            if let saved { perform(.restore, credential: saved) }
            else if fromStartup && Self.openLogin && notice == nil { perform(.login) }
        }
    }

    func perform(_ action: Action, credential: String? = nil) {
        guard !saving else { return }
        nextPoll?.cancel()
        var command = ["op": "steam_" + action.rawValue]
        if let credential { command["credential"] = credential }
        do {
            var next = try Library.request(command, as: SteamState.self)
            let newCredential = next.credential
            next.credential = nil
            if next.phase != .qr { next.qr = nil }
            if state != next {
                #if os(macOS) || targetEnvironment(simulator)
                // Opt-in acceptance output. Never log a request, QR link or
                // account identifier, even on a failed authorization.
                #if targetEnvironment(simulator)
                let testing = Self.openLogin || Self.probe
                #else
                let testing = Self.openLogin
                #endif
                if testing && (state.phase != next.phase || state.playing != next.playing ||
                                      state.game != next.game || state.minutes != next.minutes) {
                    let increased = state.minutes != nil && (next.minutes ?? 0) > (state.minutes ?? 0)
                    let status = "Steam \(next.phase.rawValue) owned=\(next.owned == true) imported=\(next.game != nil) playing=\(next.playing) error=\(next.error != nil) increased=\(increased)\n"
                    try? FileHandle.standardOutput.write(contentsOf: Data(status.utf8))
                }
                #endif
                state = next
            }
            if action == .logout {
                updateKeychain(nil)
            } else if let newCredential {
                updateKeychain(newCredential)
            } else {
                schedulePoll()
            }
        } catch {
            // Never surface a serialized request or response in an alert.
            state = SteamState(phase: .error, account: state.account, error: "无法读取 Steam 状态，请重试。")
            if action == .logout { updateKeychain(nil) }
        }
    }

    private func updateKeychain(_ credential: String?) {
        saving = true
        Task {
            do {
                if let credential { try await keychain.save(credential) }
                else { try await keychain.remove() }
                hasSavedLogin = credential != nil
                notice = nil
                needsRemoval = false
            } catch {
                needsRemoval = credential == nil
                notice = needsRemoval
                    ? "本机钥匙串中的登录信息未清除，请解锁设备后重试。"
                    : "无法保存到本机钥匙串，下次打开可能需要重新扫码。"
            }
            saving = false
            schedulePoll()
        }
    }

    private func schedulePoll() {
        guard state.phase != .signedOut else { return }
        // Each call reads an in-memory snapshot. Rust owns the network session.
        let delay: Duration
        switch state.phase {
        case .downloading: delay = .milliseconds(350)
        case .qr, .connecting, .checking, .reconnecting: delay = .milliseconds(650)
        default: delay = .seconds(4)
        }
        nextPoll = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            self?.perform(.status)
        }
    }
}

struct SteamSection: View {
    let games: [Game]
    private let store = SteamStore.shared
    private var state: SteamState { store.state }

    var body: some View {
        Section("Steam") {
            if let account = state.account, !account.isEmpty {
                LabeledContent("账号") { Text(verbatim: account).privacySensitive() }
                    .accessibilityIdentifier("steamAccount")
            }
            switch state.phase {
            case .signedOut:
                Text("登录后可下载已购买的 Balatro，并在游玩时向 Steam 同步运行状态。")
                    .font(.callout).foregroundStyle(.secondary)
                if store.hasSavedLogin && !store.needsRemoval {
                    Button("恢复上次登录") { store.restore() }
                }
                loginButton
            case .connecting:
                waiting("正在连接 Steam…")
            case .qr:
                if let qr = state.qr { SteamQRCode(challenge: qr) }
                else { ProgressView("正在获取二维码…") }
                cancelButton
            case .checking:
                waiting("正在验证 Balatro 游戏许可…")
            case .ready:
                library
            case .downloading:
                if let value = state.progress {
                    let fraction = min(1, max(0, value))
                    ProgressView(value: fraction) {
                        Text(fraction >= 0.98 ? "正在校验并导入…" : "正在下载 Balatro…")
                    } currentValueLabel: {
                        Text(fraction, format: .percent.precision(.fractionLength(0))).monospacedDigit()
                    }
                    .accessibilityIdentifier("steamProgress")
                } else { ProgressView("正在准备下载…") }
                cancelButton
            case .reconnecting:
                waiting("正在重新连接 Steam…")
            case .error:
                if state.account == nil { loginButton }
                else { refreshButton }
            }
            if let message = state.error, !message.isEmpty {
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.secondary).accessibilityIdentifier("steamError")
            }
            if let notice = store.notice {
                Text(notice).font(.caption).foregroundStyle(.secondary)
            }
            if store.needsRemoval {
                Button("重试清除登录信息") { store.perform(.logout) }
            } else if state.phase == .ready || (state.phase == .error && state.account != nil) {
                Button("退出 Steam 登录", role: .destructive) { store.perform(.logout) }
                    .accessibilityIdentifier("steamLogout")
            } else if store.hasSavedLogin && (state.phase == .signedOut || state.phase == .error) {
                Button("清除本机登录信息", role: .destructive) { store.perform(.logout) }
                    .accessibilityIdentifier("steamLogout")
            }
        }
        .disabled(store.saving)
    }

    @ViewBuilder private var library: some View {
        if state.owned == true {
            Label("已拥有 Balatro", systemImage: "checkmark.seal.fill")
                .accessibilityIdentifier("steamOwned")
            if let minutes = state.minutes, minutes >= 0 {
                LabeledContent("Steam 总时长", value: minutes < 60 ? "\(minutes) 分钟" : "\(minutes / 60) 小时 \(minutes % 60) 分钟")
                    .accessibilityIdentifier("steamMinutes")
            }
            if state.blocked == true {
                Text("另一台设备正在游玩，已暂停本机上报。").font(.caption).foregroundStyle(.secondary)
            } else if state.playing {
                Label("已向 Steam 上报正在游玩", systemImage: "gamecontroller")
                    .accessibilityIdentifier("steamPlaying")
            }
            if let build = state.build, build > 0 {
                LabeledContent("Steam 构建版本", value: String(build))
            }
            if let game = games.first(where: { $0.id == state.game }) {
                Label("已导入 \(game.version)", systemImage: "checkmark.circle")
                    .accessibilityIdentifier("steamImported")
            }
            Button("从 Steam 下载 Balatro", systemImage: "arrow.down.circle") { store.perform(.download) }
                .accessibilityIdentifier("steamDownload")
        } else if state.owned == false {
            Text("当前 Steam 账号未拥有 Balatro。购买后可重新验证。")
                .accessibilityIdentifier("steamNotOwned")
        }
        refreshButton
    }

    private var loginButton: some View {
        Button("扫码登录 Steam", systemImage: "qrcode") { store.perform(.login) }
            .accessibilityIdentifier("steamLogin")
    }
    private var refreshButton: some View {
        Button(state.phase == .error ? "重试" : "刷新游戏许可和时长", systemImage: "arrow.clockwise") { store.perform(.refresh) }
            .accessibilityIdentifier("steamRefresh")
    }
    private var cancelButton: some View {
        Button("取消", role: .cancel) { store.perform(.cancel) }
            .accessibilityIdentifier("steamCancel")
    }
    @ViewBuilder private func waiting(_ title: String) -> some View {
        HStack { ProgressView().controlSize(.small); Text(title) }
        cancelButton
    }
}

private struct SteamQRCode: View {
    let challenge: String
    #if os(iOS)
    @State private var unableToOpen = false
    // SDL owns UIApplication and presents a UIHostingController manually.
    // Its SwiftUI scenePhase can remain .background in a visible window.
    @State private var showCode = false
    #else
    @Environment(\.scenePhase) private var scenePhase
    private var showCode: Bool { scenePhase != .background }
    #endif

    private var link: URL? {
        guard let url = URL(string: challenge), url.scheme == "https", url.host == "s.team",
              url.path.hasPrefix("/q/"), url.user == nil, url.password == nil, url.port == nil else { return nil }
        return url
    }

    private var image: CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(challenge.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        return CIContext().createCGImage(output, from: output.extent)
    }

    var body: some View {
        if let link, let image {
            VStack(spacing: 12) {
                if !showCode {
                    Color.clear.frame(width: 240, height: 240)
                } else {
                    Image(decorative: image, scale: 1).interpolation(.none).resizable().scaledToFit()
                        .frame(width: 192, height: 192)
                        .padding(24).background(.white, in: RoundedRectangle(cornerRadius: 12))
                        .privacySensitive()
                        .accessibilityElement().accessibilityLabel("Steam 登录二维码")
                        .accessibilityIdentifier("steamQR")
                }
                Text("用另一台设备打开 Steam 令牌，扫描二维码并确认登录。")
                    .multilineTextAlignment(.center).font(.callout)
            }
            .frame(maxWidth: .infinity)
            #if os(iOS)
            .onAppear { showCode = UIApplication.shared.applicationState == .active }
            .onReceive(NotificationCenter.default.publisher(for: UIScene.didActivateNotification)) { _ in
                showCode = true
            }
            .onReceive(NotificationCenter.default.publisher(for: UIScene.willDeactivateNotification)) { _ in
                showCode = false
            }
            #endif
            #if os(iOS)
            Button("在本机 Steam 中确认", systemImage: "arrow.up.forward.app") {
                UIApplication.shared.open(link, options: [.universalLinksOnly: true]) { opened in
                    unableToOpen = !opened
                }
            }.accessibilityIdentifier("steamOpenApp")
            if unableToOpen {
                Text("未能打开 Steam，请用另一台设备扫码。").font(.caption)
            }
            #endif
        } else {
            Text("无法显示 Steam 登录二维码，请取消后重试。")
        }
    }
}
