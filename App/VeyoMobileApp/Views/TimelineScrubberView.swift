import SwiftUI
import VeyoMobileCore

struct TimelineScrubberView: View {
    let isPlaying: Bool
    let canPlay: Bool
    let currentTime: Double
    let duration: Double
    let fps: Double
    let onTogglePlay: () -> Void
    let onScrubStart: () -> Void
    let onScrubChange: (Double) -> Void
    let onScrubEnd: (Double) -> Void

    @State private var localValue: Double = 0
    @State private var isDragging = false

    private var sliderMax: Double {
        max(0.01, duration)
    }

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 12) {
                Button {
                    onTogglePlay()
                } label: {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(canPlay ? VeyoTheme.textPrimary : VeyoTheme.textMuted)
                        .frame(width: 36, height: 36)
                        .background(VeyoTheme.controlSurface, in: Circle())
                }
                .disabled(!canPlay)

                VeyoPrecisionSlider(
                    value: Binding(
                        get: { isDragging ? localValue : min(currentTime, sliderMax) },
                        set: { newVal in
                            localValue = newVal
                            onScrubChange(newVal)
                        }
                    ),
                    range: 0...sliderMax,
                    showsTicks: false,
                    onEditingChanged: { editing in
                        if editing {
                            isDragging = true
                            localValue = min(currentTime, sliderMax)
                            onScrubStart()
                        } else {
                            isDragging = false
                            onScrubEnd(localValue)
                        }
                    }
                )
                .disabled(!canPlay || duration <= 0)

                VStack(alignment: .trailing, spacing: 1) {
                    Text(VideoClipMetadata.formatTimecode(
                        seconds: isDragging ? localValue : currentTime,
                        fps: fps
                    ))
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(VeyoTheme.textPrimary)

                    Text(VideoClipMetadata.formatDuration(duration))
                        .font(.system(size: 10, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(VeyoTheme.textSecondary.opacity(0.75))
                }
                .frame(minWidth: 74, alignment: .trailing)
            }
        }
        .padding(.vertical, 4)
    }
}
