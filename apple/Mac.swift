#if os(macOS)
import SwiftUI

@main
struct CustosMac: App {
    @State private var children: [String: Process] = [:]
    var body: some Scene {
        WindowGroup {
            Launcher { plan in
                children = children.filter { $0.value.isRunning }
                guard children[plan.save] == nil else {
                    throw NSError(domain: "Custos", code: 1, userInfo: [NSLocalizedDescriptionKey:"此实例已在运行。"])
                }
                let runtime = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/Runtime.app")
                let process = Process()
                process.executableURL = Bundle(url: runtime)?.executableURL
                guard process.executableURL != nil else { throw CocoaError(.executableNotLoadable) }
                process.environment = ProcessInfo.processInfo.environment.merging([
                    "CUSTOS_GAME":plan.game, "CUSTOS_SAVE":plan.save,
                    "LOVELY_MOD_DIR":plan.mods, "DYLD_INSERT_LIBRARIES":runtime.appendingPathComponent("Contents/Frameworks/liblovely.dylib").path
                ]) { _, new in new }
                FileManager.default.createFile(atPath: plan.log, contents: nil)
                let file = try FileHandle(forWritingTo: URL(fileURLWithPath: plan.log))
                process.standardOutput = file
                process.standardError = file
                try process.run()
                children[plan.save] = process
            }
            .frame(minWidth: 500, minHeight: 520)
        }
    }
}
#endif
