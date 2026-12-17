import SwiftUI

/// Seamless cold-launch splash screen following the VEYO darkroom design system.
struct LaunchSplashView: View {
    let onFinished: () -> Void

    @State private var hasStarted = false
    @State private var haloRevealed = false
    @State private var logoRevealed = false
    @State private var wordmarkRevealed = false
    @State private var progress: CGFloat = 0
    @State private var isDismissing = false

    private let progressBarWidth: CGFloat = 176
    private let progressBarHeight: CGFloat = 3

    var body: some View {
        ZStack {
            VeyoTheme.canvas
                .ignoresSafeArea()

            // Subtle ambient glow behind the central logo
            RadialGradient(
                colors: [
                    VeyoTheme.activePill.opacity(0.11),
                    VeyoTheme.accent.opacity(0.08),
                    VeyoTheme.canvas.opacity(0.0)
                ],
                center: .center,
                startRadius: 8,
                endRadius: 210
            )
            .frame(width: 420, height: 420)
            .offset(y: -36)
            .scaleEffect(haloRevealed ? 1.0 : 0.88)
            .opacity(haloRevealed ? 1.0 : 0.25)

            VStack {
                Spacer()

                VStack(spacing: 22) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 26, style: .continuous)
                            .fill(VeyoTheme.surface)
                            .frame(width: 104, height: 104)
                            .overlay(
                                RoundedRectangle(cornerRadius: 26, style: .continuous)
                                    .stroke(VeyoTheme.border, lineWidth: 1)
                            )
                            .shadow(color: VeyoTheme.accent.opacity(0.22), radius: 24, x: 0, y: 0)
                            .shadow(color: Color.black.opacity(0.45), radius: 18, x: 0, y: 10)

                        Image("VeyoLogo")
                            .resizable()
                            .interpolation(.high)
                            .scaledToFit()
                            .frame(width: 70, height: 70)
                    }
                    .scaleEffect(logoRevealed ? 1.0 : 0.92)
                    .opacity(logoRevealed ? 1.0 : 0.0)

                    VStack(spacing: 8) {
                        Text("VEYO")
                            .font(.system(size: 24, weight: .semibold))
                            .kerning(11)
                            .foregroundStyle(VeyoTheme.textPrimary)

                        Text("微影")
                            .font(.system(size: 13, weight: .regular))
                            .kerning(6)
                            .foregroundStyle(VeyoTheme.activePill.opacity(0.92))
                    }
                    .offset(y: wordmarkRevealed ? 0 : 6)
                    .opacity(wordmarkRevealed ? 1.0 : 0.0)
                }

                Spacer()

                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(VeyoTheme.controlSurface)
                        .frame(width: progressBarWidth, height: progressBarHeight)

                    Capsule()
                        .fill(VeyoTheme.accent)
                        .frame(width: max(progressBarHeight, progressBarWidth * progress), height: progressBarHeight)
                        .shadow(color: VeyoTheme.accent.opacity(0.65), radius: 6, x: 0, y: 0)
                        .shadow(color: VeyoTheme.activePill.opacity(0.35), radius: 12, x: 0, y: 0)
                }
                .opacity(logoRevealed ? 1.0 : 0.0)
                .padding(.bottom, 36)
            }
        }
        .scaleEffect(isDismissing ? 1.04 : 1.0)
        .opacity(isDismissing ? 0.0 : 1.0)
        .allowsHitTesting(!isDismissing)
        .task {
            await runLaunchSequence()
        }
    }

    @MainActor
    private func runLaunchSequence() async {
        guard !hasStarted else { return }
        hasStarted = true

        // Allow frame 0 to commit so SwiftUI runs cold-launch animations reliably.
        try? await Task.sleep(for: .milliseconds(30))

        withAnimation(.easeOut(duration: 0.65)) {
            haloRevealed = true
        }
        withAnimation(.spring(duration: 0.42, bounce: 0.14)) {
            logoRevealed = true
        }
        withAnimation(.timingCurve(0.22, 0.85, 0.36, 1.0, duration: 0.85)) {
            progress = 1.0
        }

        try? await Task.sleep(for: .milliseconds(80))
        withAnimation(.easeOut(duration: 0.34)) {
            wordmarkRevealed = true
        }

        try? await Task.sleep(for: .milliseconds(810))
        withAnimation(.easeOut(duration: 0.28)) {
            isDismissing = true
        }

        try? await Task.sleep(for: .milliseconds(300))
        onFinished()
    }
}
