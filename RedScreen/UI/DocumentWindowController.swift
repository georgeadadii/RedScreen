import AppKit
import QuartzCore
import SwiftUI

/// Hosts the document view in an AppKit window created on demand.
///
/// Using AppKit here keeps the menu bar app window-free at launch and lets the window opt out of
/// state restoration, so no screenshot-bearing window state is written by the system. Closing the
/// window closes the document and clears its session.
///
/// While the window is open RedScreen becomes a regular app, so its menu bar (including the
/// Capture menu and Settings) is available from the keyboard; it returns to a menu bar utility
/// when the window closes.
@MainActor
final class DocumentWindowController: NSObject, NSWindowDelegate {
    let window: NSWindow
    private weak var model: AppModel?

    init(model: AppModel) {
        self.model = model
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 620),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: true
        )
        super.init()

        window.title = "RedScreen"
        window.identifier = NSUserInterfaceItemIdentifier("redscreen-document-window")
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.contentMinSize = NSSize(width: 720, height: 420)
        window.setContentSize(NSSize(width: 900, height: 620))
        window.center()
        window.delegate = self
    }

    func present() {
        installContent()
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        model?.closeDocument()
        removeContent()
        NSApplication.shared.setActivationPolicy(.accessory)
    }

    private func installContent() {
        guard window.contentViewController == nil, let model else { return }
        let frame = window.frame
        window.contentViewController = NSHostingController(rootView: DocumentView(model: model))
        window.setFrame(frame, display: false)
    }

    /// A closed window is only hidden: SwiftUI stops updating its view, and the window server keeps
    /// the last surface it was given. Erase the shown pixels, then commit an empty window while it
    /// is still on screen.
    private func removeContent() {
        if let content = window.contentView { ScreenshotLayerView.eraseAll(in: content) }
        window.contentViewController = nil
        window.contentView = NSView()
        window.displayIfNeeded()
        CATransaction.flush()
    }
}
