import SwiftUI

@main
struct VeyoMobileApp: App {
    @UIApplicationDelegateAdaptor(VeyoAppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            DarkroomRootView()
                .preferredColorScheme(.dark)
        }
    }
}
