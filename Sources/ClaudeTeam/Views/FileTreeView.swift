import AppKit
import SwiftUI
import ClaudeTeamCore

/// Lazy file explorer of the project folder (children are read when a folder is expanded).
struct FileTreeView: View {
    let root: URL
    let onOpen: (URL) -> Void
    @State private var reloadToken = 0

    var body: some View {
        FolderChildren(dir: root, depth: 0, onOpen: onOpen)
            .id(reloadToken)
            .contextMenu {
                Button("Refresh") { reloadToken += 1 }
            }
    }
}

private struct FolderChildren: View {
    let dir: URL
    let depth: Int
    let onOpen: (URL) -> Void
    @State private var entries: [FileEntry]?

    var body: some View {
        Group {
            if let entries {
                if entries.isEmpty && depth == 0 {
                    Text("Empty folder").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(entries) { e in
                    if e.isDirectory {
                        FolderRow(entry: e, depth: depth, onOpen: onOpen)
                    } else {
                        FileRow(entry: e, depth: depth, onOpen: onOpen)
                    }
                }
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .onAppear {
            if entries == nil { entries = FileTree.children(of: dir) }
        }
    }
}

private struct FolderRow: View {
    let entry: FileEntry
    let depth: Int
    let onOpen: (URL) -> Void
    @State private var expanded = false

    var body: some View {
        Button {
            expanded.toggle()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: expanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .frame(width: 10)
                    .foregroundStyle(.secondary)
                Image(systemName: "folder")
                    .foregroundStyle(.secondary)
                Text(entry.name).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.leading, CGFloat(depth) * 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .font(.system(size: 12))
        if expanded {
            FolderChildren(dir: entry.url, depth: depth + 1, onOpen: onOpen)
        }
    }
}

private struct FileRow: View {
    let entry: FileEntry
    let depth: Int
    let onOpen: (URL) -> Void

    var body: some View {
        Button {
            onOpen(entry.url)
        } label: {
            HStack(spacing: 4) {
                Spacer().frame(width: 10)
                Image(systemName: "doc.text")
                    .foregroundStyle(.secondary)
                Text(entry.name).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.leading, CGFloat(depth) * 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .font(.system(size: 12))
        .help(entry.url.path)
    }
}

/// Read-only file viewer for a tab of the right column (Monaco editing comes in T15).
struct FileViewer: View {
    let url: URL
    let projectFolder: String?
    @State private var content: FileTree.Content?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(relativePath)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
                Spacer()
                Button { content = FileTree.read(url) } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.plain)
                    .help("Reload from disk")
                Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: { Image(systemName: "folder") }
                    .buttonStyle(.plain)
                    .help("Reveal in Finder")
                Button {
                    if let u = URL(string: "vscode://file" + url.path) { NSWorkspace.shared.open(u) }
                } label: { Image(systemName: "chevron.left.forwardslash.chevron.right") }
                    .buttonStyle(.plain)
                    .help("Open in VS Code")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            Divider()
            switch content {
            case .text(let s)?:
                CodeTextView(text: s)
            case .binary?:
                placeholder("Binary file, not shown.")
            case .tooLarge(let n)?:
                placeholder("File is too large to show (\(ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .file))).")
            case .unreadable(let e)?:
                placeholder("Could not read the file: \(e)")
            case nil:
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear { if content == nil { content = FileTree.read(url) } }
    }

    private var relativePath: String {
        guard let root = projectFolder, url.path.hasPrefix(root + "/") else { return url.path }
        return String(url.path.dropFirst(root.count + 1))
    }

    private func placeholder(_ s: String) -> some View {
        Text(s).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Monospaced, selectable, no wrapping, scrolls both ways.
struct CodeTextView: NSViewRepresentable {
    let text: String

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        guard let tv = scroll.documentView as? NSTextView else { return scroll }
        tv.isEditable = false
        tv.isSelectable = true
        tv.isRichText = false
        tv.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        tv.textColor = .labelColor
        tv.backgroundColor = .textBackgroundColor
        tv.textContainerInset = NSSize(width: 6, height: 6)
        tv.isHorizontallyResizable = true
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.textContainer?.widthTracksTextView = false
        tv.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.string = text
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let tv = scroll.documentView as? NSTextView, tv.string != text else { return }
        tv.string = text
    }
}
