import SwiftUI

@main
struct VeyoMobileApp: App {
    @UIApplicationDelegateAdaptor(VeyoAppDelegate.self) private var appDelegate
    @State private var showLaunchSplash = true

    var body: some Scene {
        WindowGroup {
            ZStack {
                DarkroomRootView()

                if showLaunchSplash {
                    LaunchSplashView {
                        showLaunchSplash = false
                    }
                    .zIndex(1)
                }
            }
            .preferredColorScheme(.dark)
            .tint(VeyoTheme.accent)
        }
    }
}
