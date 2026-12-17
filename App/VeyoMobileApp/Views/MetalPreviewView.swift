import MetalKit
import SwiftUI
import UIKit
import VeyoVideoEngine

struct MetalPreviewView: View {
    let renderer: MobileVideoMetalRenderer
    let isBeforeAfterHeld: Bool
    var showsBeforeAfterHint: Bool = true
    let onBeforeAfterChanged: (Bool) -> Void

    var body: some View {
        ZStack(alignment: .topTrailing) {
            MetalViewportRepresentable(renderer: renderer)
                .contentShape(Rectangle())
                .onLongPressGesture(
                    minimumDuration: 0.14,
                    maximumDistance: 24,
                    pressing: { pressing in
                        if pressing != isBeforeAfterHeld {
                            let generator = UIImpactFeedbackGenerator(style: .light)
                            generator.impactOccurred()
                            onBeforeAfterChanged(pressing)
                        }
                    },
                    perform: {}
                )

            if isBeforeAfterHeld {
                Text("原片对比 (Before)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.black.opacity(0.75), in: Capsule())
                    .overlay(Capsule().stroke(Color.orange.opacity(0.8), lineWidth: 1))
                    .padding(12)
            } else if showsBeforeAfterHint {
                Text("长按对比原片")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.45))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.black.opacity(0.35), in: Capsule())
                    .padding(10)
                    .allowsHitTesting(false)
            }
        }
    }
}

private struct MetalViewportRepresentable: UIViewRepresentable {
    let renderer: MobileVideoMetalRenderer

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: renderer.device)
        view.backgroundColor = .black
        view.autoResizeDrawable = true
        view.contentScaleFactor = UIScreen.main.scale
        renderer.attach(to: view)
        return view
    }

    func updateUIView(_ uiView: MTKView, context: Context) {
        if uiView.delegate !== renderer {
            renderer.attach(to: uiView)
        }
    }
}
