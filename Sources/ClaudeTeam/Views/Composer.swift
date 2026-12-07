import AppKit
import SwiftUI

/// Ô nhập: Enter gửi, Shift+Enter xuống dòng. Dùng NSTextView để không cắt ngang bộ gõ tiếng Việt (marked text).
struct Composer: View {
    @Binding var text: String
    let busy: Bool
    let onSend: () -> Void
    let onStop: () -> Void

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            ZStack(alignment: .topLeading) {
                if text.isEmpty {
                    Text("Nhắn cho orchestrator… (Enter gửi, Shift+Enter xuống dòng)")
                        .foregroundStyle(.tertiary)
                        .padding(.leading, 5)
                        .padding(.top, 1)
                        .allowsHitTesting(false)
                }
                ComposerTextView(text: $text, onSubmit: onSend)
            }
            .frame(minHeight: 40, maxHeight: 140)
            if busy {
                Button("Dừng", action: onStop)
                    .keyboardShortcut(".", modifiers: [.command])
                    .help("Dừng lượt đang chạy (⌘.)")
            }
            Button("Gửi", action: onSend)
                .buttonStyle(.borderedProminent)
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(10)
    }
}

struct ComposerTextView: NSViewRepresentable {
    @Binding var text: String
    let onSubmit: () -> Void

    final class InputTextView: NSTextView {
        var onSubmit: (() -> Void)?

        override func keyDown(with event: NSEvent) {
            let isReturn = event.keyCode == 36 || event.keyCode == 76
            if isReturn && !hasMarkedText() {
                if event.modifierFlags.contains(.shift) || event.modifierFlags.contains(.option) {
                    insertNewlineIgnoringFieldEditor(nil)
                } else {
                    onSubmit?()
                }
                return
            }
            super.keyDown(with: event)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>
        init(text: Binding<String>) { self.text = text }
        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            text.wrappedValue = tv.string
        }
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        let tv = InputTextView()
        tv.isRichText = false
        tv.allowsUndo = true
        tv.font = .systemFont(ofSize: 13)
        tv.drawsBackground = false
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.textContainerInset = NSSize(width: 0, height: 2)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainer?.widthTracksTextView = true
        tv.delegate = context.coordinator
        tv.onSubmit = onSubmit
        tv.string = text
        scroll.documentView = tv
        DispatchQueue.main.async { tv.window?.makeFirstResponder(tv) }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let tv = scroll.documentView as? InputTextView else { return }
        tv.onSubmit = onSubmit
        if tv.string != text && !tv.hasMarkedText() {
            tv.string = text
        }
    }
}
