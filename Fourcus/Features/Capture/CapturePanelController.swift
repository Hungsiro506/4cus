import AppKit
import SwiftUI

/** A borderless-feeling floating window that can take keyboard focus. */
final class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/** Owns the global quick-capture panel that opens above any app. */
@MainActor
final class CapturePanelController {
    private var panel: FloatingPanel?
    private var resignObserver: NSObjectProtocol?

    /** Opens a fresh capture panel and gives it keyboard focus. */
    func show(model: AppModel) {
        hide()
        let panel = FloatingPanel(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 230),
            styleMask: [.titled, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = NSHostingView(rootView: CaptureView(model: model, onFinish: { [weak self] in self?.hide() }))
        panel.center()
        if let screen = NSScreen.main {
            let frame = panel.frame
            let origin = NSPoint(x: screen.frame.midX - frame.width / 2, y: screen.frame.maxY - frame.height - screen.frame.height * 0.22)
            panel.setFrameOrigin(origin)
        }
        self.panel = panel
        resignObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: panel, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.hide() }
        }
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    /** Closes the panel if it is open. */
    func hide() {
        if let resignObserver {
            NotificationCenter.default.removeObserver(resignObserver)
            self.resignObserver = nil
        }
        panel?.orderOut(nil)
        panel = nil
    }
}
