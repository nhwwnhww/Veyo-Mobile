import UIKit

/// Controls dynamic interface orientation locking for portrait editing vs. auto-rotating fullscreen preview.
@MainActor
public final class OrientationManager {
    public static let shared = OrientationManager()

    public private(set) var allowedOrientations: UIInterfaceOrientationMask = .portrait

    private init() {}

    public func setAllowLandscape(_ allow: Bool) {
        let nextMask: UIInterfaceOrientationMask = allow ? .allButUpsideDown : .portrait
        guard allowedOrientations != nextMask else { return }
        allowedOrientations = nextMask

        DispatchQueue.main.async { [weak self] in
            guard let self, self.allowedOrientations == nextMask else { return }
            for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
                for window in scene.windows {
                    self.notifySupportedOrientationsUpdated(from: window.rootViewController)
                }
                if !allow {
                    scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait)) { _ in }
                }
            }
        }
    }

    /// Manually flips between landscape and portrait even when iOS Control Center Rotation Lock is active.
    public func toggleManualLandscape(currentlyLandscape: Bool) {
        if !currentlyLandscape && allowedOrientations == .portrait {
            allowedOrientations = .allButUpsideDown
        }
        let target: UIInterfaceOrientationMask = currentlyLandscape ? .portrait : .landscapeRight
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
                for window in scene.windows {
                    self.notifySupportedOrientationsUpdated(from: window.rootViewController)
                }
                scene.requestGeometryUpdate(.iOS(interfaceOrientations: target)) { _ in }
            }
        }
    }

    private func notifySupportedOrientationsUpdated(from root: UIViewController?) {
        var current = root
        while let vc = current {
            vc.setNeedsUpdateOfSupportedInterfaceOrientations()
            current = vc.presentedViewController
        }
    }
}

@MainActor
final class VeyoAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        OrientationManager.shared.allowedOrientations
    }
}
