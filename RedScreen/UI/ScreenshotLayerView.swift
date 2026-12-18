import AppKit
import IOSurface
import QuartzCore
import RedScreenCore
import SwiftUI

/// Shows screenshot pixels from a surface RedScreen owns, and lets go of them when the image
/// changes or the view is removed. See `DecodedPixels.makeDisplaySurface()` for why this is not
/// a SwiftUI `Image`.
struct ScreenshotLayerView: NSViewRepresentable {
    let surface: IOSurface

    func makeNSView(context: Context) -> LayerView { LayerView() }

    func updateNSView(_ view: LayerView, context: Context) { view.show(surface) }

    static func dismantleNSView(_ view: LayerView, coordinator: ()) { view.show(nil) }

    /// Erases every screenshot shown in `view` or its subviews.
    @MainActor
    static func eraseAll(in view: NSView) {
        (view as? LayerView)?.erase()
        view.subviews.forEach(eraseAll)
    }

    final class LayerView: NSView {
        private let imageLayer = CALayer()
        private var shown: IOSurface?

        init() {
            super.init(frame: .zero)
            wantsLayer = true
            imageLayer.contentsGravity = .resize
            imageLayer.minificationFilter = .trilinear
            imageLayer.magnificationFilter = .linear
            layer?.addSublayer(imageLayer)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        /// The canvas around this view handles every click and drag.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func layout() {
            super.layout()
            withoutAnimation { imageLayer.frame = bounds }
        }

        func show(_ surface: IOSurface?) {
            guard shown !== surface else { return }
            shown = surface
            withoutAnimation { imageLayer.contents = surface }
        }

        /// Erases the shown pixels. Only for a closing window: the surface can't be shown again.
        func erase() {
            shown?.erasePixels()
            show(nil)
        }

        private func withoutAnimation(_ change: () -> Void) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            change()
            CATransaction.commit()
        }
    }
}
