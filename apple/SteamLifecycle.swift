import Foundation

// Rust owns the Steam connection and combines overlapping instances. The host
// only knows which instance has a live game and when the OS suspends it.
@MainActor
final class SteamPlaySession {
    private let id: String
    private let game: String
    private let pid: Int32?
    private(set) var active = false

    init(_ instance: Instance, pid: Int32? = nil) {
        id = instance.id
        game = instance.game
        self.pid = pid
    }

    func setActive(_ value: Bool) {
        guard active != value else { return }
        var event: [String: Any] = [
            "op": "steam_play", "id": id, "game": game, "active": value
        ]
        if let pid { event["pid"] = pid }
        // Enqueue only. A Steam outage must not prevent a local launch or exit.
        let accepted = (try? Library.request(event, as: Bool.self)) ?? false
        active = value && accepted
    }
}

@MainActor
enum MobileGame {
    private static var session: SteamPlaySession?
    private static var foreground = false
    private static var running = false

    static func select(_ instance: Instance) {
        setRunning(false)
        session = SteamPlaySession(instance)
    }

    static func setRunning(_ value: Bool) {
        running = value
        session?.setActive(running && foreground)
    }

    static func setForeground(_ value: Bool, beforeSuspend: () -> Void = {}) {
        foreground = value
        if !value && session?.active == true { beforeSuspend() }
        session?.setActive(running && foreground)
    }
}

#if os(macOS)
import AppKit

// The processes belong to the app, even when the launcher window is closed.
@MainActor
final class MacGames: NSObject {
    static let shared = MacGames()
    private struct Child {
        let process: Process
        let session: SteamPlaySession
        let events: FileHandle
        var ready = false
    }
    private var children: [String: Child] = [:]
    private var sleeping = false
    private var away = false

    private override init() {
        super.init()
        let events = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification,
                     NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            events.addObserver(self, selector: #selector(systemChanged(_:)), name: name, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(systemChanged(_:)),
                                               name: NSApplication.willTerminateNotification, object: nil)
    }

    @objc func systemChanged(_ note: Notification) {
        switch note.name {
        case NSWorkspace.willSleepNotification: sleeping = true
        case NSWorkspace.didWakeNotification: sleeping = false
        case NSWorkspace.sessionDidResignActiveNotification: away = true
        case NSWorkspace.sessionDidBecomeActiveNotification: away = false
        case NSApplication.willTerminateNotification: away = true
        default: return
        }
        for child in children.values { update(child) }
    }

    private func update(_ child: Child) {
        child.session.setActive(child.ready && !sleeping && !away && child.process.isRunning)
    }

    private func reported(_ ready: Bool, from process: Process, id: String) {
        guard var child = children[id], child.process === process else { return }
        child.ready = ready
        children[id] = child
        update(child)
    }

    private func finished(_ process: Process, id: String) {
        // An earlier launch may have exited just before a fast relaunch.
        guard let old = children[id], old.process === process else { return }
        children[id] = nil
        old.events.readabilityHandler = nil
        old.session.setActive(false)
    }

    @discardableResult
    func launch(_ plan: Launch) throws -> Process {
        let id = plan.instance.id
        if let old = children[id] {
            guard !old.process.isRunning else {
                throw NSError(domain: "Custos", code: 1, userInfo: [NSLocalizedDescriptionKey:"此实例已在运行。"])
            }
            finished(old.process, id: id)
        }
        let runtime = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/Runtime.app")
        let process = Process()
        process.executableURL = Bundle(url: runtime)?.executableURL
        guard process.executableURL != nil else { throw CocoaError(.executableNotLoadable) }
        process.environment = ProcessInfo.processInfo.environment.merging([
            "CUSTOS_GAME_EVENTS":"1", "CUSTOS_GAME":plan.game, "CUSTOS_SAVE":plan.save,
            "LOVELY_MOD_DIR":plan.mods, "DYLD_INSERT_LIBRARIES":runtime.appendingPathComponent("Contents/Frameworks/liblovely.dylib").path
        ]) { _, new in new }
        FileManager.default.createFile(atPath: plan.log, contents: nil)
        let file = try FileHandle(forWritingTo: URL(fileURLWithPath: plan.log))
        process.standardOutput = file
        process.standardError = file
        // The GUI runtime uses stdin as its status pipe. Steam credentials
        // and network state stay in this launcher process.
        let pipe = Pipe()
        process.standardInput = pipe.fileHandleForWriting
        defer { try? pipe.fileHandleForWriting.close() }
        process.terminationHandler = { child in
            DispatchQueue.main.async { MacGames.shared.finished(child, id: id) }
        }
        try process.run()
        guard process.isRunning else { return process }
        let session = SteamPlaySession(plan.instance, pid: process.processIdentifier)
        let events = pipe.fileHandleForReading
        children[id] = Child(process: process, session: session, events: events)
        events.readabilityHandler = { reader in
            let status = reader.availableData.last
            if status == nil { reader.readabilityHandler = nil }
            DispatchQueue.main.async {
                MacGames.shared.reported(status == UInt8(ascii: "1"), from: process, id: id)
            }
        }
        return process
    }
}
#endif
