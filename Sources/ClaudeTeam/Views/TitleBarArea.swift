import AppKit
import SwiftUI

/// Background of our headers, which replace the hidden title bar: drag moves the window and a double click
/// zooms it (fills the screen width/height, not full screen) or restores it, following the user's
/// "Double-click a window's title bar to…" setting.
struct TitleBarArea: NSViewRepresentable {
    final class AreaView: NSView {
        override var mouseDownCanMoveWindow: Bool { false }

        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            if event.clickCount == 2 {
                switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
                case "Minimize": window.performMiniaturize(nil)
                case "None": break
                default: window.performZoom(nil)
                }
            } else {
                window.performDrag(with: event)
            }
        }
    }

    func makeNSView(context: Context) -> NSView { AreaView() }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

extension View {
    /// Title-bar behaviour (drag, double-click to zoom) for a header.
    func titleBarArea() -> some View { background(TitleBarArea()) }
}
