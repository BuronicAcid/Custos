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

    func sceneDidBecomeActive(_ scene: UIScene) {
        StopDelivery.end()
        MobileGame.setForeground(true)
    }
    func sceneWillResignActive(_ scene: UIScene) { MobileGame.setForeground(false, beforeSuspend: StopDelivery.begin) }
    func sceneDidEnterBackground(_ scene: UIScene) { MobileGame.setForeground(false, beforeSuspend: StopDelivery.begin) }
    func sceneDidDisconnect(_ scene: UIScene) { MobileGame.setForeground(false, beforeSuspend: StopDelivery.begin) }

    @objc private func attachWindow(_ note: Notification) {
        guard let window = note.object as? UIWindow, window.windowScene == nil else { return }
        window.windowScene = scene
    }
}

@MainActor
private enum StopDelivery {
    private static var delivery: UIBackgroundTaskIdentifier = .invalid

    static func begin() {
        // Rust sends asynchronously. Give the stop notification a short,
        // bounded opportunity to leave the device before suspension.
        end()
        delivery = UIApplication.shared.beginBackgroundTask(withName: "Steam play session") { end() }
        let task = delivery
        if task != .invalid {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                if delivery == task { end() }
            }
        }
    }

    static func end() {
        guard delivery != .invalid else { return }
        UIApplication.shared.endBackgroundTask(delivery)
        delivery = .invalid
    }
}

// Called on SDL's main thread after love.run has produced the game loop,
// on a game error, and after runlove exits back to the launcher.
@_cdecl("custos_game_playing")
public func custosGamePlaying(_ active: Int32) {
    MainActor.assumeIsolated { MobileGame.setRunning(active != 0) }
}

private final class LauncherController: UIHostingController<Launcher> {
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        UIDevice.current.userInterfaceIdiom == .pad ? .allButUpsideDown : .portrait
    }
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
            setenv("CUSTOS_SHOW_EXIT", UserDefaults.standard.object(forKey:"CustosShowExit") as? Bool == false ? "0" : "1", 1)
            setenv("CUSTOS_HAPTICS", plan.instance.haptics == false ? "0" : "1", 1)
            setenv("SDL_IOS_ORIENTATIONS", "LandscapeLeft LandscapeRight", 1)
            setenv("CUSTOS_RUN_LOG",plan.log,1)
            setenv("CUSTOS_GAME",plan.game,1)
            setenv("LOVELY_MOD_DIR",plan.mods,1)
            setenv("CUSTOS_SAVE",plan.save,1)
            MobileGame.select(plan.instance)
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
