import SwiftUI
import AppKit

/// Liquid Glass look for the canvas view. Uses `glassEffect` on macOS 26 (when built with a new enough SDK),
/// and a blurred material on older systems. A faint dark layer sits behind the content so text stays easy to read.
enum Glass {
    /// "dark" (warm graphite), "slate" (blue-grey) or "light" (mist grey). Picked in Settings → Theme or from the canvas toolbar.
    static let toneKey = "claudeteam.glassTone"

    static func isLight(_ tone: String) -> Bool { tone == "light" }

    /// Next tone for the canvas toolbar button.
    static func next(_ tone: String) -> String {
        switch tone {
        case "dark": return "slate"
        case "slate": return "light"
        default: return "dark"
        }
    }

    static func background(_ tone: String) -> [Color] {
        if tone == "slate" { return [Color(red: 0.165, green: 0.192, blue: 0.251), Color(red: 0.106, green: 0.125, blue: 0.165)] }
        return isLight(tone)
            ? [Color(red: 0.894, green: 0.886, blue: 0.871), Color(red: 0.812, green: 0.800, blue: 0.776)]
            : [Color(red: 0.176, green: 0.169, blue: 0.161), Color(red: 0.122, green: 0.118, blue: 0.110)]
    }

    /// Two very soft colour patches so the glass has something to blur.
    static func patches(_ tone: String) -> [Color] {
        if tone == "slate" { return [Color(red: 0.25, green: 0.34, blue: 0.45), Color(red: 0.29, green: 0.25, blue: 0.38)] }
        return isLight(tone)
            ? [Color(red: 0.85, green: 0.79, blue: 0.68), Color(red: 0.73, green: 0.77, blue: 0.81)]
            : [Color(red: 0.42, green: 0.35, blue: 0.27), Color(red: 0.24, green: 0.29, blue: 0.33)]
    }

    static func accent(_ tone: String) -> Color {
        if tone == "slate" { return Color(red: 0.55, green: 0.73, blue: 0.95) }
        return isLight(tone) ? Color(red: 0.62, green: 0.42, blue: 0.12) : Color(red: 0.95, green: 0.78, blue: 0.50)
    }

    /// Faint layer behind the content so text stays easy to read.
    static func scrim(_ tone: String) -> Color { isLight(tone) ? .white.opacity(0.25) : .black.opacity(0.05) }

    static func sheen(_ tone: String) -> LinearGradient {
        LinearGradient(colors: isLight(tone) ? [.white.opacity(0.45), .white.opacity(0.2)] : [.white.opacity(0.08), .white.opacity(0.03)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    static func edge(_ tone: String) -> LinearGradient {
        LinearGradient(colors: isLight(tone) ? [.white.opacity(0.9), .white.opacity(0.4)] : [.white.opacity(0.22), .white.opacity(0.06)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

private struct GlassPanel<S: InsettableShape>: ViewModifier {
    let shape: S
    var tint: Color?
    @AppStorage(Glass.toneKey) private var tone = "dark"

    func body(content: Content) -> some View {
        let base = content.background(shape.fill(Glass.scrim(tone))).background(shape.fill(Glass.sheen(tone)))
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
            .overlay(shape.strokeBorder(Glass.edge(tone), lineWidth: 0.9))
            .shadow(color: .black.opacity(Glass.isLight(tone) ? 0.12 : 0.35), radius: 14, y: 6)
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
    @AppStorage(Glass.toneKey) private var tone = "dark"

    var body: some View {
        let p = Glass.patches(tone)
        ZStack {
            LinearGradient(colors: Glass.background(tone), startPoint: .top, endPoint: .bottom)
            GeometryReader { g in
                Circle().fill(p[0]).frame(width: 520, height: 520).blur(radius: 120).opacity(0.7)
                    .position(x: g.size.width * 0.15, y: g.size.height * 0.1)
                Circle().fill(p[1]).frame(width: 600, height: 600).blur(radius: 140).opacity(0.65)
                    .position(x: g.size.width * 0.9, y: g.size.height * 0.95)
            }
            Canvas { ctx, size in
                let step = max(14, 36 * scale)
                let ox = offset.width.truncatingRemainder(dividingBy: step)
                let oy = offset.height.truncatingRemainder(dividingBy: step)
                var y = oy - step
                while y < size.height + step {
                    var x = ox - step
                    while x < size.width + step {
                        ctx.fill(Path(ellipseIn: CGRect(x: x, y: y, width: 1.6, height: 1.6)), with: .color((Glass.isLight(tone) ? Color.black : .white).opacity(0.04)))
                        x += step
                    }
                    y += step
                }
            }
        }
    }
}

/// True inside the glass canvas: views that normally paint an opaque background use a see-through one there.
private struct InGlassKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    var inGlass: Bool {
        get { self[InGlassKey.self] }
        set { self[InGlassKey.self] = newValue }
    }
}
