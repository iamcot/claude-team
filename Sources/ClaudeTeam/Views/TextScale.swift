import SwiftUI
import AppKit

/// App-wide text size (View ▸ Bigger/Smaller Text, ⌘+ ⌘- ⌘0, or Settings). Views use `scaledFont(size:)` instead of
/// `.font(.system(size:))`; AppKit text views read `TextScale.current` and the `textScale` environment value so they
/// update when it changes. Monaco and the terminal keep their own font settings.
enum TextScale {
    static let key = "claudeteam.textScale"
    static let defaultValue = 1.2
    static let range = 0.8...2.0
    static let step = 0.1

    static var current: CGFloat {
        let v = UserDefaults.standard.object(forKey: key) as? Double ?? defaultValue
        return CGFloat(min(max(v, range.lowerBound), range.upperBound))
    }

    static func set(_ v: Double) {
        let r = (min(max(v, range.lowerBound), range.upperBound) * 100).rounded() / 100
        UserDefaults.standard.set(r, forKey: key)
    }

    static func bigger() { set(Double(current) + step) }
    static func smaller() { set(Double(current) - step) }
    static func reset() { set(defaultValue) }

    static func font(_ f: NSFont, _ scale: CGFloat) -> NSFont {
        NSFont(descriptor: f.fontDescriptor, size: (f.pointSize * scale).rounded()) ?? f
    }
}

private struct TextScaleKey: EnvironmentKey { static let defaultValue: CGFloat = 1 }

extension EnvironmentValues {
    var textScale: CGFloat {
        get { self[TextScaleKey.self] }
        set { self[TextScaleKey.self] = newValue }
    }
}

private struct ScaledFont: ViewModifier {
    @Environment(\.textScale) var scale
    let size: CGFloat
    let weight: Font.Weight
    let design: Font.Design

    func body(content: Content) -> some View {
        content.font(.system(size: (size * scale).rounded(), weight: weight, design: design))
    }
}

extension View {
    func scaledFont(size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> some View {
        modifier(ScaledFont(size: size, weight: weight, design: design))
    }

    /// Puts the stored text scale into the environment (main window and Settings).
    func appTextScale() -> some View { modifier(AppTextScale()) }
}

private struct AppTextScale: ViewModifier {
    @AppStorage(TextScale.key) var scale = TextScale.defaultValue
    func body(content: Content) -> some View {
        content.environment(\.textScale, CGFloat(min(max(scale, TextScale.range.lowerBound), TextScale.range.upperBound)))
    }
}
