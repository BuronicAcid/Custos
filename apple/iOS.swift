#if os(iOS)
import SwiftUI
import UIKit

// SDL 2 creates its game window through the legacy UIWindow initializer.
@objc(CustosSceneDelegate)
final class CustosSceneDelegate: UIResponder, UIWindowSceneDelegate {
    weak var scene: UIWindowScene?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        self.scene = scene as? UIWindowScene
        NotificationCenter.default.addObserver(self, selector: #selector(attachWindow(_:)),
            name: UIWindow.didBecomeVisibleNotification, object: nil)
    }

    @objc private func attachWindow(_ note: Notification) {
        guard let window = note.object as? UIWindow, window.windowScene == nil else { return }
        window.windowScene = scene
    }
}

private final class LauncherController: UIHostingController<Launcher> {
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .portrait }
    override var preferredInterfaceOrientationForPresentation: UIInterfaceOrientation { .portrait }
}

@_cdecl("custos_select_instance")
public func custosSelectInstance() {
    MainActor.assumeIsolated {
        var ready = false
        let controller = LauncherController(rootView: Launcher { plan in
            guard let log = fopen(plan.log, "a") else { throw CocoaError(.fileWriteUnknown) }
            defer { fclose(log) }
            fflush(nil)
            guard dup2(fileno(log), STDOUT_FILENO) >= 0, dup2(fileno(log), STDERR_FILENO) >= 0 else {
                throw CocoaError(.fileWriteUnknown)
            }
            setvbuf(stdout,nil,_IONBF,0)
            setenv("CUSTOS_HAPTICS", plan.instance.haptics == false ? "0" : "1", 1)
            setenv("SDL_IOS_ORIENTATIONS", "LandscapeLeft LandscapeRight", 1)
            setenv("CUSTOS_GAME",plan.game,1)
            setenv("LOVELY_MOD_DIR",plan.mods,1)
            setenv("CUSTOS_SAVE",plan.save,1)
            ready = true
        })
        let window: UIWindow
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            window = UIWindow(windowScene: scene)
        } else {
            window = UIWindow(frame: UIScreen.main.bounds)
        }
        let previous = window.windowScene?.windows.first(where: { $0.isKeyWindow })
        window.rootViewController = controller
        window.makeKeyAndVisible()
        window.windowScene?.requestGeometryUpdate(.iOS(interfaceOrientations:.portrait))
        while !ready {
            RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.02))
        }
        window.isHidden = true
        previous?.makeKeyAndVisible()
        previous?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        window.windowScene?.requestGeometryUpdate(.iOS(interfaceOrientations:.landscape))
    }
}
#endif
