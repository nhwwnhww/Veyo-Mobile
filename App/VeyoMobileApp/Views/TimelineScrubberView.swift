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
                        .foregroundStyle(canPlay ? .white : .white.opacity(0.3))
                        .frame(width: 36, height: 36)
                        .background(Color.white.opacity(0.1), in: Circle())
                }
                .disabled(!canPlay)

                Slider(
                    value: Binding(
                        get: { isDragging ? localValue : min(currentTime, sliderMax) },
                        set: { newVal in
                            localValue = newVal
                            onScrubChange(newVal)
                        }
                    ),
                    in: 0...sliderMax,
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
                .tint(Color(red: 0.96, green: 0.56, blue: 0.22))
                .disabled(!canPlay || duration <= 0)

                VStack(alignment: .trailing, spacing: 1) {
                    Text(VideoClipMetadata.formatTimecode(
                        seconds: isDragging ? localValue : currentTime,
                        fps: fps
                    ))
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white)

                    Text(VideoClipMetadata.formatDuration(duration))
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.45))
                }
                .frame(minWidth: 74, alignment: .trailing)
            }
        }
        .padding(.vertical, 4)
    }
}
