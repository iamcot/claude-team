import AppKit
import SwiftUI
import ClaudeTeamCore

/// Explorer actions shared by every row: open, create/rename/trash (right-click menu), and a version that
/// makes every loaded folder re-read its children after a change.
@MainActor
final class FileTreeActions: ObservableObject {
    @Published private(set) var version = 0
    /// Folder of the last create (FolderRow expands it).
    private(set) var lastTargetDir: URL?
    var onOpen: (URL) -> Void = { _ in }

    func reload() { version += 1 }

    func newFile(in dir: URL) {
        guard let name = Self.ask("New file", info: "In \(dir.lastPathComponent)/", value: "") else { return }
        lastTargetDir = dir
        perform { let url = try FileOps.createFile(named: name, in: dir); self.reload(); self.onOpen(url) }
    }

    func newFolder(in dir: URL) {
        guard let name = Self.ask("New folder", info: "In \(dir.lastPathComponent)/", value: "") else { return }
        lastTargetDir = dir
        perform { try FileOps.createFolder(named: name, in: dir); self.reload() }
    }

    func rename(_ url: URL) {
        guard let name = Self.ask("Rename", info: url.lastPathComponent, value: url.lastPathComponent) else { return }
        lastTargetDir = nil
        let isLink = FolderLinks.destination(of: url) != nil
        perform {
            let renamed = try FileOps.rename(url, to: name)
            if isLink { FolderLinks.excludeFromGit(renamed) }
            self.reload()
        }
    }

    /// Shows folders from elsewhere on the machine in `dir` (symlinks).
    func linkFolders(into dir: URL) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Link"
        panel.message = "Choose folders to show in this project. They stay where they are."
        guard panel.runModal() == .OK else { return }
        lastTargetDir = nil
        for url in panel.urls { perform { try FolderLinks.add(url, to: dir) } }
        reload()
    }

    func removeLink(_ url: URL) {
        lastTargetDir = nil
        perform { try FolderLinks.remove(url); self.reload() }
    }

    func trash(_ url: URL, isDirectory: Bool) {
        let alert = NSAlert()
        alert.messageText = "Move “\(url.lastPathComponent)” to the Trash?"
        alert.informativeText = isDirectory ? "The folder and everything in it can be restored from the Trash."
                                            : "It can be restored from the Trash."
        alert.addButton(withTitle: "Move to Trash")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        lastTargetDir = nil
        perform { try FileOps.trash(url); self.reload() }
    }

    private func perform(_ work: () throws -> Void) {
        do { try work() } catch {
            let alert = NSAlert()
            alert.messageText = "\(error)"
            alert.runModal()
        }
    }

    /// Name prompt; nil when cancelled. For a rename the name without its extension is selected.
    static func ask(_ title: String, info: String, value: String) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = info
        alert.addButton(withTitle: title == "Rename" ? "Rename" : "Create")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(string: value)
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        DispatchQueue.main.async {
            let base = (value as NSString).deletingPathExtension
            field.currentEditor()?.selectedRange = NSRange(location: 0, length: (base.isEmpty ? value : base).utf16.count)
        }
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return field.stringValue
    }
}

/// Lazy file explorer of the project folder (children are read when a folder is expanded).
/// Right-click (or the row's ⋯) on a folder creates inside it, on a file next to it; the Files header's menu
/// creates at the top level. No menu on the whole tree: it would replace every row's own menu.
struct FileTreeView: View {
    let root: URL
    @ObservedObject var actions: FileTreeActions
    let onOpen: (URL) -> Void

    var body: some View {
        FolderChildren(dir: root, depth: 0, actions: actions)
            .onAppear { actions.onOpen = onOpen }
    }
}

/// Row menu. `dir` is where new items go; `item` is the clicked file/folder (nil for the project root).
struct RowMenu: View {
    let dir: URL
    let item: URL?
    let isDirectory: Bool
    /// Real path when `item` is a link.
    var linkTarget: String? = nil
    @ObservedObject var actions: FileTreeActions

    var body: some View {
        Button("New File…") { actions.newFile(in: dir) }
        Button("New Folder…") { actions.newFolder(in: dir) }
        if item == nil {
            Divider()
            Button("Link Folder…") { actions.linkFolders(into: dir) }
        }
        if let item {
            Divider()
            Button("Rename…") { actions.rename(item) }
            if linkTarget != nil {
                // Only the link goes away; the original folder is not touched.
                Button("Remove Link") { actions.removeLink(item) }
            } else {
                Button("Move to Trash") { actions.trash(item, isDirectory: isDirectory) }
            }
            Divider()
            Button(linkTarget == nil ? "Reveal in Finder" : "Show Original in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([linkTarget.map { URL(fileURLWithPath: $0) } ?? item])
            }
            Button("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(item.path, forType: .string)
            }
        }
        Divider()
        Button("Refresh") { actions.reload() }
    }
}

/// Small arrow after the name of a link.
private struct LinkBadge: View {
    var body: some View {
        Image(systemName: "arrow.up.right")
            .scaledFont(size: 8, weight: .semibold)
            .foregroundStyle(.secondary)
    }
}

/// ⋯ at the end of a row, shown on hover, with the same items as the right-click menu.
private struct RowMoreButton<Content: View>: View {
    let visible: Bool
    @ViewBuilder let content: () -> Content

    var body: some View {
        Menu { content() } label: {
            Image(systemName: "ellipsis").foregroundStyle(.secondary)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .opacity(visible ? 1 : 0)
        .help("More")
    }
}

private struct FolderChildren: View {
    let dir: URL
    let depth: Int
    @ObservedObject var actions: FileTreeActions
    @State private var entries: [FileEntry]?

    var body: some View {
        Group {
            if let entries {
                if entries.isEmpty && depth == 0 {
                    Text("Empty folder").scaledFont(size: 10).foregroundStyle(.secondary)
                }
                ForEach(entries) { e in
                    if e.isDirectory {
                        FolderRow(entry: e, depth: depth, actions: actions)
                    } else {
                        FileRow(entry: e, depth: depth, actions: actions)
                    }
                }
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .onAppear {
            if entries == nil { entries = FileTree.children(of: dir) }
        }
        .onChange(of: actions.version) { _, _ in entries = FileTree.children(of: dir) }
    }
}

private struct FolderRow: View {
    let entry: FileEntry
    let depth: Int
    @ObservedObject var actions: FileTreeActions
    @State private var expanded = false
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 0) {
        Button {
            expanded.toggle()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "chevron.right")
                    .scaledFont(size: 9, weight: .semibold)
                    .rotationEffect(.degrees(expanded ? 90 : 0))
                    .frame(width: 10)
                    .foregroundStyle(.secondary)
                Image(systemName: "folder")
                    .foregroundStyle(.secondary)
                Text(entry.name).lineLimit(1)
                if entry.linkTarget != nil { LinkBadge() }
                Spacer(minLength: 0)
            }
            .padding(.leading, CGFloat(depth) * 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(SidebarRowButtonStyle())
        .help(entry.linkTarget.map { "Link to \($0)" } ?? entry.name)
        RowMoreButton(visible: hovering) { RowMenu(dir: entry.url, item: entry.url, isDirectory: true, linkTarget: entry.linkTarget, actions: actions) }
        }
        .scaledFont(size: 12)
        .onHover { hovering = $0 }
        .contextMenu { RowMenu(dir: entry.url, item: entry.url, isDirectory: true, linkTarget: entry.linkTarget, actions: actions) }
        // Creating inside a folder opens it so the new item is visible.
        .onChange(of: actions.version) { _, _ in expanded = expanded || actions.lastTargetDir == entry.url }
        if expanded {
            FolderChildren(dir: entry.url, depth: depth + 1, actions: actions)
        }
    }
}

private struct FileRow: View {
    let entry: FileEntry
    let depth: Int
    @ObservedObject var actions: FileTreeActions
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 0) {
        Button {
            actions.onOpen(entry.url)
        } label: {
            HStack(spacing: 4) {
                Spacer().frame(width: 10)
                Image(systemName: "doc.text")
                    .foregroundStyle(.secondary)
                Text(entry.name).lineLimit(1)
                if entry.linkTarget != nil { LinkBadge() }
                Spacer(minLength: 0)
            }
            .padding(.leading, CGFloat(depth) * 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(SidebarRowButtonStyle())
        .help(entry.linkTarget.map { "Link to \($0)" } ?? entry.url.path)
        RowMoreButton(visible: hovering) {
            RowMenu(dir: entry.url.deletingLastPathComponent(), item: entry.url, isDirectory: false,
                    linkTarget: entry.linkTarget, actions: actions)
        }
        }
        .scaledFont(size: 12)
        .onHover { hovering = $0 }
        .contextMenu {
            RowMenu(dir: entry.url.deletingLastPathComponent(), item: entry.url, isDirectory: false,
                    linkTarget: entry.linkTarget, actions: actions)
        }
    }
}

/// Read-only viewer for a file tab: documents, images and other non-text files with Quick Look, the rest as text.
/// A preview follows the file: it is read again when the file changes on disk.
struct FileViewer: View {
    let url: URL
    let projectFolder: String?
    @State private var content: FileTree.Content?
    @State private var version = 0

    private var isDocument: Bool { FilePreview.handles(url.path) }

    private static func modified(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.resolvingSymlinksInPath().path))?[.modificationDate] as? Date
    }

    private func reload() {
        version += 1
        if !isDocument { content = FileTree.read(url) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(relativePath)
                    .scaledFont(size: 11, design: .monospaced)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
                Spacer()
                Button { reload() } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.plain)
                    .help("Reload from disk")
                Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: { Image(systemName: "folder") }
                    .buttonStyle(.plain)
                    .help("Reveal in Finder")
                if isDocument {
                    Button { NSWorkspace.shared.open(url) } label: { Image(systemName: "arrow.up.forward.app") }
                        .buttonStyle(.plain)
                        .help("Open in the default app")
                } else {
                    Button {
                        if let u = URL(string: "vscode://file" + url.path) { NSWorkspace.shared.open(u) }
                    } label: { Image(systemName: "chevron.left.forwardslash.chevron.right") }
                        .buttonStyle(.plain)
                        .help("Open in VS Code")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            Divider()
            if isDocument {
                if FileManager.default.fileExists(atPath: url.path) {
                    QuickLookView(url: url, version: version).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    placeholder("File not found: \(url.path)")
                }
            } else {
                switch content {
                case .text(let s)?:
                    CodeTextView(text: s)
                case .binary?, .tooLarge?:
                    QuickLookView(url: url, version: version).frame(maxWidth: .infinity, maxHeight: .infinity)
                case .unreadable(let e)?:
                    placeholder("Could not read the file: \(e)")
                case nil:
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .onAppear { if content == nil && !isDocument { content = FileTree.read(url) } }
        .task(id: url) {
            guard isDocument else { return }
            var last = Self.modified(url)
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                let now = Self.modified(url)
                if now != last { last = now; version += 1 }
            }
        }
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
