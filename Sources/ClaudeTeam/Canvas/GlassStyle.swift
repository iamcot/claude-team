import SwiftUI
import AppKit

/// Liquid Glass look for the canvas view. Uses `glassEffect` on macOS 26 (when built with a new enough SDK),
/// and a blurred material on older systems. A faint dark layer sits behind the content so text stays easy to read.
enum Glass {
    static let backgroundTop = Color(red: 0.40, green: 0.31, blue: 0.13)
    static let backgroundBottom = Color(red: 0.24, green: 0.18, blue: 0.07)
    static let backgroundMid = Color(red: 0.33, green: 0.25, blue: 0.10)
    static let gold = Color(red: 0.98, green: 0.80, blue: 0.40)
    static let scrim = Color.black.opacity(0.06)
    static let sheen = LinearGradient(colors: [.white.opacity(0.16), .white.opacity(0.04)], startPoint: .topLeading, endPoint: .bottomTrailing)
}

private struct GlassPanel<S: InsettableShape>: ViewModifier {
    let shape: S
    var tint: Color?

    func body(content: Content) -> some View {
        let base = content.background(shape.fill(Glass.scrim)).background(shape.fill(Glass.sheen))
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
        v.background(.ultraThinMaterial.opacity(0.85), in: shape)
            .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.45), .white.opacity(0.08)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.9))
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
            LinearGradient(colors: [Glass.backgroundTop, Glass.backgroundBottom, Glass.backgroundMid], startPoint: .topLeading, endPoint: .bottomTrailing)
            Canvas { ctx, size in
                let step = max(14, 36 * scale)
                let ox = offset.width.truncatingRemainder(dividingBy: step)
                let oy = offset.height.truncatingRemainder(dividingBy: step)
                var y = oy - step
                while y < size.height + step {
                    var x = ox - step
                    while x < size.width + step {
                        ctx.fill(Path(ellipseIn: CGRect(x: x, y: y, width: 1.6, height: 1.6)), with: .color(.white.opacity(0.04)))
                        x += step
                    }
                    y += step
                }
            }
        }
    }
}
