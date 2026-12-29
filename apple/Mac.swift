#if os(macOS)
import SwiftUI

@main
struct CustosMac: App {
    var body: some Scene {
        WindowGroup {
            Launcher { try MacGames.shared.launch($0) }
                .frame(minWidth: 600, minHeight: 520)
        }
        .defaultSize(width: 1100, height: 760)
    }
}
#endif
