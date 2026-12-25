import AppKit
import SwiftUI
import ClaudeTeamCore

/// Chữ chọn được để copy, dùng NSTextView chỉ đọc thay cho SwiftUI `.textSelection`
/// (bài học deskbuddy: `.textSelection` trong ScrollView chat làm chữ nhấp nháy, có lúc mất chữ).
struct SelectableText: NSViewRepresentable {
    let text: String
    var font: NSFont = .systemFont(ofSize: 13)
    /// Markdown inline (đậm, nghiêng, `code`, link); giữ nguyên xuống dòng.
    var markdown: Bool = false
    /// true: always take the full proposed width (assistant messages, cards). false: shrink to the text (user bubbles).
    var fillWidth: Bool = false
    /// Text colour (default: the primary label colour).
    var color: NSColor = .labelColor
    @Environment(\.textScale) var scale
    /// Bumped when the view was placed narrower than it was measured for and its text no longer fits: SwiftUI then
    /// measures again (with the width it really got).
    @State private var remeasure = 0

    /// A click anywhere outside a text view clears its selection (otherwise the dark "inactive" selection stays until
    /// another text is clicked). One monitor for all texts; each view checks whether the click was outside of it.
    static let clickOutside = Notification.Name("claudeteam.selectableText.clickOutside")
    private static var monitor: Any?
    static func installClickMonitor() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
            NotificationCenter.default.post(name: clickOutside, object: event)
            return event
        }
    }

    final class WrappingTextView: NSTextView {
        var onFrame: ((NSSize) -> Void)?
        private var observer: NSObjectProtocol?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let observer { NotificationCenter.default.removeObserver(observer); self.observer = nil }
            guard window != nil else { return }
            observer = NotificationCenter.default.addObserver(forName: SelectableText.clickOutside, object: nil, queue: .main) { [weak self] note in
                guard let self, let event = note.object as? NSEvent, self.selectedRange().length > 0,
                      event.window === self.window else { return }
                let point = self.convert(event.locationInWindow, from: nil)
                if !self.bounds.contains(point) { self.setSelectedRange(NSRange(location: 0, length: 0)) }
            }
        }

        deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

        /// Documents and images open in a tab of the app; other links as usual.
        override func clicked(onLink link: Any, at charIndex: Int) {
            if let url = link as? URL, url.isFileURL, FilePreview.handles(url.path), let app = AppModel.current {
                app.showFile(url)
            } else if let url = link as? URL, let site = WikiConfig.current.siteHost, url.host == site, let app = AppModel.current {
                app.openWebPage(url)
            } else {
                super.clicked(onLink: link, at: charIndex)
            }
        }

        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            textContainer?.containerSize = NSSize(width: newSize.width, height: .greatestFiniteMagnitude)
            onFrame?(newSize)
        }
    }

    func makeNSView(context: Context) -> NSTextView {
        let tv = WrappingTextView()
        Self.installClickMonitor()
        // Inline `code` gets a rounded tint behind it instead of a plain rectangle.
        tv.textContainer?.replaceLayoutManager(CodeBackgroundLayoutManager())
        tv.isEditable = false
        tv.isSelectable = true
        tv.isRichText = true
        tv.drawsBackground = false
        tv.textContainerInset = .zero
        tv.textContainer?.lineFragmentPadding = 0
        tv.textContainer?.widthTracksTextView = false
        tv.textContainer?.lineBreakMode = .byWordWrapping
        tv.isVerticallyResizable = false
        tv.isHorizontallyResizable = false
        tv.setContentHuggingPriority(.required, for: .vertical)
        apply(tv)
        context.coordinator.lastText = text
        context.coordinator.lastScale = scale
        let coordinator = context.coordinator
        let remeasure = $remeasure
        tv.onFrame = { [weak tv] size in
            guard let tv, let lm = tv.layoutManager, let tc = tv.textContainer, size.width > 0 else { return }
            coordinator.frameWidth = size.width
            lm.ensureLayout(for: tc)
            let need = ceil(max(lm.usedRect(for: tc).maxY, lm.extraLineFragmentRect.maxY))
            // Text taller than the frame (it would draw over what is below): measure again, once per width.
            guard need > size.height + 1, coordinator.fixedWidth != size.width else { return }
            coordinator.fixedWidth = size.width
            DispatchQueue.main.async { remeasure.wrappedValue += 1 }
        }
        return tv
    }

    func updateNSView(_ tv: NSTextView, context: Context) {
        _ = remeasure
        if context.coordinator.lastText != text || context.coordinator.lastScale != scale || context.coordinator.lastColor != color {
            context.coordinator.lastColor = color
            apply(tv)
            context.coordinator.lastText = text
            context.coordinator.lastScale = scale
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    final class Coordinator {
        var lastText: String?
        var lastScale: CGFloat = 0
        var lastColor: NSColor?
        /// Width the view was last placed at, and the width a re-measure was already asked for.
        var frameWidth: CGFloat = 0
        var fixedWidth: CGFloat = 0
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView tv: NSTextView, context: Context) -> CGSize? {
        guard let lm = tv.layoutManager, let tc = tv.textContainer else { return nil }
        var maxW = proposal.width ?? 480
        if !maxW.isFinite || maxW > 4000 { maxW = 480 }
        // Lay out 2pt narrower than the width we report. SwiftUI can place the view a fraction of a point
        // narrower than asked (pixel rounding); measured at exactly that width, the last word then wrapped to
        // a line the height did not count, and the last line sat on (or under) the bubble's edge.
        let slack: CGFloat = 2
        let limit = max(floor(maxW) - slack, 40)
        tc.containerSize = NSSize(width: limit, height: .greatestFiniteMagnitude)
        lm.ensureLayout(for: tc)
        let used = lm.usedRect(for: tc)
        let textW = fillWidth ? limit : min(limit, ceil(used.width))
        tc.containerSize = NSSize(width: textW, height: .greatestFiniteMagnitude)
        lm.ensureLayout(for: tc)
        var h = max(lm.usedRect(for: tc).maxY, lm.extraLineFragmentRect.maxY)
        // Placed a little narrower than measured before (SwiftUI does that in some stacks): count the lines at that
        // width too, so the text never runs over the view below it.
        let placed = context.coordinator.frameWidth
        if placed > 40, placed < textW + slack - 0.5, placed > textW - 60 {
            tc.containerSize = NSSize(width: placed, height: .greatestFiniteMagnitude)
            lm.ensureLayout(for: tc)
            h = max(h, lm.usedRect(for: tc).maxY, lm.extraLineFragmentRect.maxY)
            tc.containerSize = NSSize(width: textW, height: .greatestFiniteMagnitude)
        }
        return CGSize(width: textW + slack, height: ceil(h))
    }

    private func apply(_ tv: NSTextView) {
        tv.textStorage?.setAttributedString(Self.attributed(text, font: TextScale.font(font, scale), markdown: markdown, color: color))
    }

    static func attributed(_ text: String, font: NSFont, markdown: Bool, color: NSColor = .labelColor) -> NSAttributedString {
        let m = NSMutableAttributedString(attributedString: styled(text, font: font, markdown: markdown, color: color))
        linkify(m)
        return m
    }

    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    /// Bare URLs (https://…, www.…) become clickable links; markdown links already are. A click opens the browser
    /// (NSTextView's default for `.link`).
    static func linkify(_ m: NSMutableAttributedString) {
        guard let detector else { return }
        let all = NSRange(location: 0, length: m.length)
        for match in detector.matches(in: m.string, range: all) {
            guard let url = match.url, ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? ""),
                  m.attribute(.link, at: match.range.location, effectiveRange: nil) == nil else { continue }
            m.addAttribute(.link, value: url, range: match.range)
        }
        // Absolute paths of existing files: documents and images open in a tab (`clicked(onLink:)`), others in their
        // default app (folders in Finder).
        let ns = m.string as NSString
        for path in Attachments.paths(in: m.string) where FileManager.default.fileExists(atPath: path) {
            var search = NSRange(location: 0, length: ns.length)
            let shown: String = path.hasPrefix(NSHomeDirectory()) && !ns.contains(path)
                ? "~" + String(path.dropFirst(NSHomeDirectory().count)) : path
            while true {
                let r = ns.range(of: shown, options: [], range: search)
                guard r.location != NSNotFound else { break }
                if m.attribute(.link, at: r.location, effectiveRange: nil) == nil {
                    m.addAttribute(.link, value: URL(fileURLWithPath: path), range: r)
                }
                let next = r.location + r.length
                search = NSRange(location: next, length: ns.length - next)
            }
        }
    }

    /// Inline code text: warm, slightly softer than the body text, in dark and light appearance.
    static let codeInk = NSColor(name: nil) { a in
        a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.94, green: 0.78, blue: 0.62, alpha: 1)
            : NSColor(srgbRed: 0.58, green: 0.30, blue: 0.12, alpha: 1)
    }
    /// Background tint of inline code (drawn rounded by `CodeBackgroundLayoutManager`).
    static let codeTint = NSColor(name: nil) { a in
        a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(white: 1, alpha: 0.08)
            : NSColor(white: 0, alpha: 0.06)
    }

    private static func styled(_ text: String, font: NSFont, markdown: Bool, color: NSColor) -> NSAttributedString {
        let base: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        guard markdown,
              let a = try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
        else { return NSAttributedString(string: text, attributes: base) }
        let m = NSMutableAttributedString(attributedString: NSAttributedString(a))
        let all = NSRange(location: 0, length: m.length)
        m.addAttributes(base, range: all)
        m.enumerateAttribute(.inlinePresentationIntent, in: all) { v, r, _ in
            guard let raw = v as? Int else { return }
            let intent = InlinePresentationIntent(rawValue: UInt(raw))
            var f = font
            if intent.contains(.code) {
                // Smaller than the text around it (monospaced glyphs look bigger at the same size), a soft colour and
                // a light rounded tint: code names stand out without making the paragraph look bumpy.
                f = .monospacedSystemFont(ofSize: (font.pointSize * 0.86).rounded(), weight: .regular)
                m.addAttribute(.foregroundColor, value: Self.codeInk, range: r)
                m.addAttribute(.backgroundColor, value: Self.codeTint, range: r)
                // Raise it a little so it sits on the same line height visually as the text.
                m.addAttribute(.baselineOffset, value: 0.5, range: r)
            }
            if intent.contains(.stronglyEmphasized) { f = NSFontManager.shared.convert(f, toHaveTrait: .boldFontMask) }
            if intent.contains(.emphasized) { f = NSFontManager.shared.convert(f, toHaveTrait: .italicFontMask) }
            m.addAttribute(.font, value: f, range: r)
        }
        return m
    }
}

/// Draws the background of inline code as a rounded pill (a little wider than the glyphs, not the full line height);
/// other backgrounds (selection, highlights) as usual.
final class CodeBackgroundLayoutManager: NSLayoutManager {
    override func fillBackgroundRectArray(_ rectArray: UnsafePointer<NSRect>, count rectCount: Int,
                                          forCharacterRange charRange: NSRange, color: NSColor) {
        guard color == SelectableText.codeTint else {
            super.fillBackgroundRectArray(rectArray, count: rectCount, forCharacterRange: charRange, color: color)
            return
        }
        color.setFill()
        for k in 0..<rectCount {
            let r = rectArray[k].insetBy(dx: -2.5, dy: 1)
            NSBezierPath(roundedRect: r, xRadius: 3.5, yRadius: 3.5).fill()
        }
    }
}
