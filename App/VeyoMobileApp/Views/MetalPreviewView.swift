import MetalKit
import SwiftUI
import UIKit
import VeyoVideoEngine

struct MetalPreviewView: View {
    let renderer: MobileVideoMetalRenderer

    var body: some View {
        MetalViewportRepresentable(renderer: renderer)
            .transaction { $0.animation = nil }
            .contentShape(Rectangle())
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
