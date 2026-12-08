import AppKit
import UniformTypeIdentifiers
import SwiftUI

/// Input box: Enter sends, Shift+Enter inserts a new line. NSTextView so input methods (marked text) are not cut off.
/// Grows with the text from 1 to 8 lines, then scrolls.
struct Composer: View {
    @Binding var text: String
    /// Files to send with the message (chips above the text; drop files on the box to add).
    @Binding var attachments: [URL]
    let placeholder: String
    let busy: Bool
    let onSend: () -> Void
    let onStop: () -> Void
    @State private var height: CGFloat = ComposerTextView.minHeight

    private var canSend: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
        if !attachments.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(attachments, id: \.self) { url in
                        PendingAttachmentChip(url: url) { attachments.removeAll { $0 == url } }
                    }
                }
            }
        }
        HStack(alignment: .bottom, spacing: 8) {
            ZStack(alignment: .topLeading) {
                ComposerTextView(text: $text, height: $height, onSubmit: onSend)
                    .frame(height: height)
                if text.isEmpty {
                    Text(placeholder)
                        .scaledFont(size: 13)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .padding(.leading, 5)
                        .padding(.top, ComposerTextView.inset)
                        .allowsHitTesting(false)
                }
            }
            if busy && !canSend {
                Button(action: onStop) {
                    Image(systemName: "stop.fill")
                        .scaledFont(size: 11)
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(Color.primary.opacity(0.85)))
                        .foregroundStyle(Color(nsColor: .textBackgroundColor))
                }
                .buttonStyle(.plain)
                .keyboardShortcut(".", modifiers: [.command])
                .help("Stop the running turn (⌘.)")
            } else {
                Button(action: onSend) {
                    Image(systemName: "arrow.up")
                        .scaledFont(size: 12, weight: .bold)
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(canSend ? Color.accentColor : Color.secondary.opacity(0.25)))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
                .help(busy ? "Send now; Claude reads it during the current turn" : "Send (Enter)")
            }
        }
        }
        .padding(.leading, 10)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color(nsColor: .textBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.secondary.opacity(0.3)))
        .shadow(color: .black.opacity(0.04), radius: 3, y: 1)
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            for p in providers {
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    guard let url, url.isFileURL else { return }
                    DispatchQueue.main.async { if !attachments.contains(url) { attachments.append(url) } }
                }
            }
            return true
        }
    }
}

struct ComposerTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var height: CGFloat
    let onSubmit: () -> Void

    @Environment(\.textScale) var scale
    static var font: NSFont { NSFont.systemFont(ofSize: (13 * TextScale.current).rounded()) }
    static let inset: CGFloat = 4
    static var lineHeight: CGFloat { ceil(font.ascender - font.descender + font.leading) }
    static var minHeight: CGFloat { lineHeight + inset * 2 }
    static var maxHeight: CGFloat { lineHeight * 8 + inset * 2 }

    final class InputTextView: NSTextView {
        var onSubmit: (() -> Void)?

        override func keyDown(with event: NSEvent) {
            let isReturn = event.keyCode == 36 || event.keyCode == 76
            if isReturn && hasMarkedText() {
                // Vietnamese Telex/VNI keep the current word as marked text: Enter would only commit it (and some
                // input methods add a new line), so the message needed a second Enter. Commit the word here, reset
                // the input method, then act on Enter as usual.
                unmarkText()
                inputContext?.discardMarkedText()
                didChangeText()
            }
            if isReturn {
                if event.modifierFlags.contains(.shift) || event.modifierFlags.contains(.option) {
                    insertNewlineIgnoringFieldEditor(nil)
                } else {
                    onSubmit?()
                }
                return
            }
            super.keyDown(with: event)
        }

        /// Show text being composed by an input method (Vietnamese Telex…) like normal text, without the underline,
        /// as Safari's inputs do: drop the input method's clause underlines (see also `markedTextAttributes`).
        override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
            let plain = (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
            super.setMarkedText(plain, selectedRange: selectedRange, replacementRange: replacementRange)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ComposerTextView
        init(_ parent: ComposerTextView) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            parent.text = tv.string
            recalcHeight(tv)
        }

        func recalcHeight(_ tv: NSTextView) {
            guard let lm = tv.layoutManager, let tc = tv.textContainer else { return }
            lm.ensureLayout(for: tc)
            let content = ceil(lm.usedRect(for: tc).height) + ComposerTextView.inset * 2
            let h = min(max(content, ComposerTextView.minHeight), ComposerTextView.maxHeight)
            if abs(h - parent.height) > 0.5 {
                DispatchQueue.main.async { self.parent.height = h }
            }
        }
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder

        let contentSize = scroll.contentSize
        let tv = InputTextView(frame: NSRect(origin: .zero, size: contentSize))
        tv.minSize = NSSize(width: 0, height: contentSize.height)
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainer?.containerSize = NSSize(width: contentSize.width, height: CGFloat.greatestFiniteMagnitude)
        tv.textContainer?.widthTracksTextView = true
        tv.textContainer?.lineFragmentPadding = 5
        tv.textContainerInset = NSSize(width: 0, height: Self.inset)

        tv.isRichText = false
        tv.markedTextAttributes = [.underlineStyle: 0]
        tv.allowsUndo = true
        tv.font = Self.font
        tv.textColor = .labelColor
        tv.drawsBackground = false
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.delegate = context.coordinator
        tv.onSubmit = onSubmit
        tv.string = text

        scroll.documentView = tv
        DispatchQueue.main.async { tv.window?.makeFirstResponder(tv) }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let tv = scroll.documentView as? InputTextView else { return }
        tv.onSubmit = onSubmit
        if tv.font?.pointSize != Self.font.pointSize {
            tv.font = Self.font
            context.coordinator.recalcHeight(tv)
        }
        if tv.string != text && !tv.hasMarkedText() {
            tv.string = text
            context.coordinator.recalcHeight(tv)
        }
    }
}
