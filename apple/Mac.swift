#if os(macOS)
import SwiftUI

@main
struct CustosMac: App {
    var body: some Scene {
        WindowGroup {
            Launcher { try MacGames.shared.launch($0) }
                .frame(minWidth: 500, minHeight: 520)
        }
    }
}
#endif
