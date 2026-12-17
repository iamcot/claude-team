import SwiftUI
import AppKit

/// Liquid Glass look for the canvas view. Uses `glassEffect` on macOS 26 (when built with a new enough SDK),
/// and a blurred material on older systems. A faint dark layer sits behind the content so text stays easy to read.
enum Glass {
    static let backgroundTop = Color(red: 0.07, green: 0.08, blue: 0.11)
    static let backgroundBottom = Color(red: 0.03, green: 0.03, blue: 0.05)
    static let scrim = Color.black.opacity(0.28)
}

private struct GlassPanel<S: InsettableShape>: ViewModifier {
    let shape: S
    var tint: Color?

    func body(content: Content) -> some View {
        let base = content.background(shape.fill(Glass.scrim))
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            base.glassEffect(tint.map { .regular.tint($0.opacity(0.25)) } ?? .regular, in: shape)
        } else {
            fallback(base)
        }
        #else
        fallback(base)
        #endif
    }

    private func fallback<V: View>(_ v: V) -> some View {
        v.background(.ultraThinMaterial, in: shape)
            .overlay(shape.strokeBorder(Color.white.opacity(0.14), lineWidth: 0.8))
            .shadow(color: .black.opacity(0.35), radius: 14, y: 6)
    }
}

extension View {
    /// Rounded glass panel (cards, floating chat).
    func glassPanel(cornerRadius: CGFloat = 22, tint: Color? = nil) -> some View {
        modifier(GlassPanel(shape: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous), tint: tint))
    }

    /// Pill-shaped glass (toolbar, command bar, small buttons).
    func glassPill(tint: Color? = nil) -> some View {
        modifier(GlassPanel(shape: Capsule(), tint: tint))
    }
}

/// Dark backdrop with a soft dot grid that moves with the canvas.
struct CanvasBackdrop: View {
    var offset: CGSize
    var scale: CGFloat

    var body: some View {
        ZStack {
            LinearGradient(colors: [Glass.backgroundTop, Glass.backgroundBottom], startPoint: .top, endPoint: .bottom)
            Canvas { ctx, size in
                let step = max(14, 36 * scale)
                let ox = offset.width.truncatingRemainder(dividingBy: step)
                let oy = offset.height.truncatingRemainder(dividingBy: step)
                var y = oy - step
                while y < size.height + step {
                    var x = ox - step
                    while x < size.width + step {
                        ctx.fill(Path(ellipseIn: CGRect(x: x, y: y, width: 1.6, height: 1.6)), with: .color(.white.opacity(0.07)))
                        x += step
                    }
                    y += step
                }
            }
        }
    }
}

/// Catches trackpad / mouse-wheel scrolling over the canvas: plain scroll moves it, ⌘ or ⌃ + scroll zooms.
struct ScrollCatcher: NSViewRepresentable {
    var onScroll: (CGSize, Bool) -> Void

    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        context.coordinator.view = v
        context.coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak v] e in
            guard let v, let w = v.window, e.window === w else { return e }
            let p = v.convert(e.locationInWindow, from: nil)
            guard v.bounds.contains(p) else { return e }
            let zoom = e.modifierFlags.contains(.command) || e.modifierFlags.contains(.control)
            context.coordinator.handler?(CGSize(width: e.scrollingDeltaX, height: e.scrollingDeltaY), zoom)
            return nil
        }
        return v
    }

    func updateNSView(_ nsView: NSView, context: Context) { context.coordinator.handler = onScroll }
    func makeCoordinator() -> Coordinator { Coordinator() }
    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        if let m = coordinator.monitor { NSEvent.removeMonitor(m) }
    }

    final class Coordinator {
        weak var view: NSView?
        var monitor: Any?
        var handler: ((CGSize, Bool) -> Void)?
    }
}
