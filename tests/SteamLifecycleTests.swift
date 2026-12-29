// Built by steam_lifecycle.py with Library.swift and SteamLifecycle.swift.
// Only the Rust boundary is substituted. No credentials or game files are used.
import AppKit

private var attempts: [String] = []
private var accepted: [String] = []
private var pids: [String: Int32] = [:]

func custos_request(_ root: String, _ request: String) -> UnsafeMutablePointer<CChar>? {
    let value = try! JSONSerialization.jsonObject(with: Data(request.utf8)) as! [String: Any]
    precondition(value["op"] as? String == "steam_play")
    let id = value["id"] as! String
    precondition(value["game"] as? String == "archive-" + id)
    precondition(value["pid"] as? Int32 == pids[id])
    let event = id + ((value["active"] as! Bool) ? "+" : "-")
    attempts.append(event)
    if id == "denied" { return strdup(#"{"value":false}"#) }
    accepted.append(event)
    return strdup(#"{"value":true}"#)
}

func custos_free(_ result: UnsafeMutablePointer<CChar>) { free(result) }

private func plan(_ id: String) throws -> Launch {
    let folder = Bundle.main.bundleURL.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    let instance = Instance(id: id, name: id, game: "archive-" + id, haptics: nil, mods: [:])
    return Launch(instance: instance, game: id, save: folder.path, mods: folder.path,
                  log: folder.appendingPathComponent("run.log").path)
}

private func allow(_ game: Launch, _ step: String) throws {
    try Data().write(to: URL(fileURLWithPath: game.save).appendingPathComponent(step))
}

@MainActor
private func waitFor(_ condition: () -> Bool, line: UInt = #line) {
    let end = Date(timeIntervalSinceNow: 4)
    while !condition() && Date() < end {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
    }
    precondition(condition(), "Timeout at line \(line), events \(attempts)")
}

@main
struct SteamLifecycleTests {
    @MainActor
    static func main() throws {
        var suspended = 0
        MobileGame.setForeground(true)
        MobileGame.select(try plan("denied").instance)
        MobileGame.setRunning(true)
        MobileGame.setForeground(false) { suspended += 1 }
        MobileGame.setRunning(false)
        precondition(attempts == ["denied+"] && accepted.isEmpty && suspended == 0)

        MobileGame.setForeground(true)
        MobileGame.select(try plan("phone").instance)
        MobileGame.setRunning(false) // failed initialization
        precondition(accepted.isEmpty)
        MobileGame.setRunning(true)
        MobileGame.setRunning(true) // language reload
        MobileGame.setForeground(false) { suspended += 1 } // lock
        MobileGame.setForeground(false) { suspended += 1 } // background
        MobileGame.setForeground(true)
        MobileGame.setRunning(false)
        MobileGame.setForeground(false) { suspended += 1 }
        MobileGame.setForeground(true) // back at the launcher
        precondition(suspended == 1 && accepted == ["phone+", "phone-", "phone+", "phone-"])
        print("PASS iOS state machine: denial, failed init, language reload, lock, resume, exit")
        accepted.removeAll()
        attempts.removeAll()

        let host = MacGames.shared
        let failed = try host.launch(plan("failed"))
        failed.waitUntilExit()
        precondition(failed.terminationStatus == 8 && attempts.isEmpty)
        let a = try plan("A")
        let first = try host.launch(a)
        pids["A"] = first.processIdentifier
        waitFor { (try? String(contentsOfFile: a.log, encoding: .utf8)) == "loading\n" }
        precondition(first.isRunning && attempts.isEmpty)
        do {
            try host.launch(a)
            fatalError("duplicate launch")
        } catch {
            precondition((error as NSError).domain == "Custos")
        }
        try allow(a, "start")
        waitFor { accepted == ["A+"] }
        host.systemChanged(Notification(name: NSWorkspace.willSleepNotification))
        host.systemChanged(Notification(name: NSWorkspace.sessionDidResignActiveNotification))
        host.systemChanged(Notification(name: NSWorkspace.didWakeNotification))
        precondition(accepted == ["A+", "A-"])
        host.systemChanged(Notification(name: NSWorkspace.sessionDidBecomeActiveNotification))
        precondition(accepted == ["A+", "A-", "A+"])
        let b = try plan("B")
        let second = try host.launch(b)
        pids["B"] = second.processIdentifier
        try allow(b, "start")
        waitFor { accepted.last == "B+" }
        precondition(first.isRunning && second.isRunning)
        precondition(kill(first.processIdentifier, SIGKILL) == 0)
        first.waitUntilExit()
        precondition(first.terminationReason == .uncaughtSignal)
        let again = try plan("A")
        let replacement = try host.launch(again)
        pids["A"] = replacement.processIdentifier
        try allow(again, "start")
        waitFor { accepted.suffix(2) == ["A-", "A+"] }
        try allow(b, "error")
        waitFor { accepted.last == "B-" }
        precondition(second.isRunning && replacement.isRunning)
        try allow(b, "exit")
        try allow(again, "exit")
        waitFor { !second.isRunning && !replacement.isRunning && accepted.last == "A-" }
        precondition(second.terminationStatus == 0 && replacement.terminationStatus == 0)
        precondition(accepted == ["A+", "A-", "A+", "B+", "A-", "A+", "B-", "A-"])
        print("PASS macOS processes: loading, failure, readiness, sleep, overlap, crash, relaunch, error, exit")
    }
}
