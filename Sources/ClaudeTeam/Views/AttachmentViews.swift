import AppKit
import SwiftUI
import ClaudeTeamCore

/// Picks files to attach (any type, several at once).
@MainActor
func chooseAttachments() -> [URL] {
    let panel = NSOpenPanel()
    panel.canChooseFiles = true
    panel.canChooseDirectories = false
    panel.allowsMultipleSelection = true
    panel.message = "Attach files for Claude"
    panel.prompt = "Attach"
    return panel.runModal() == .OK ? panel.urls : []
}

/// Where attached files are copied before sending.
let attachmentStore = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent(".claudeteam/attachments", isDirectory: true)

/// Chip of a file waiting to be sent (in the composer), with a remove button.
struct PendingAttachmentChip: View {
    let url: URL
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 5) {
            AttachmentIcon(path: url.path, size: 18)
            Text(url.lastPathComponent).scaledFont(size: 11).lineLimit(1).truncationMode(.middle)
            Button(action: onRemove) { Image(systemName: "xmark.circle.fill").scaledFont(size: 11) }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Remove")
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.secondary.opacity(0.1)))
        .frame(maxWidth: 220)
    }
}

/// Small image preview or the Finder icon of the file.
struct AttachmentIcon: View {
    let path: String
    let size: CGFloat

    var body: some View {
        if Attachments.isImage(path), let img = NSImage(contentsOfFile: path) {
            Image(nsImage: img).resizable().aspectRatio(contentMode: .fill)
                .frame(width: size, height: size).clipShape(RoundedRectangle(cornerRadius: 3))
        } else {
            Image(nsImage: NSWorkspace.shared.icon(forFile: path)).resizable().frame(width: size, height: size)
        }
    }
}

/// Attachments of a sent message: images as thumbnails (click opens them), documents as chips that open
/// in a tab, other files as chips that show them in Finder).
struct SentAttachments: View {
    let paths: [String]
    var alignment: HorizontalAlignment = .trailing

    var body: some View {
        VStack(alignment: alignment, spacing: 6) {
            let images = paths.filter { Attachments.isImage($0) }
            let others = paths.filter { !Attachments.isImage($0) }
            if !images.isEmpty {
                // Wraps onto more rows: a plain HStack of many fixed-size thumbnails got wider than the chat column,
                // which then centred the whole message list and cut text off on both sides.
                FlowLayout(spacing: 6, alignment: alignment) {
                    ForEach(Array(images.enumerated()), id: \.element) { i, p in ImageThumb(path: p, group: images, index: i) }
                }
            }
            ForEach(others, id: \.self) { p in
                let exists = FileManager.default.fileExists(atPath: p)
                let inApp = FilePreview.handles(p)
                Button {
                    let url = URL(fileURLWithPath: p)
                    if inApp { AppModel.current?.showFile(url) } else { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                } label: {
                    HStack(spacing: 6) {
                        AttachmentIcon(path: p, size: 22)
                        Text((p as NSString).lastPathComponent).scaledFont(size: 12).lineLimit(1).truncationMode(.middle)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 9).fill(Color.secondary.opacity(0.1)))
                }
                .buttonStyle(.plain)
                .disabled(!exists)
                .opacity(exists ? 1 : 0.5)
                .help(exists ? "\(inApp ? "View" : "Show in Finder"): \(p)" : "File no longer exists: \(p)")
            }
        }
    }
}

/// Lays children left to right and wraps to a new row when the proposed width runs out. Never reports a width
/// wider than proposed (unless one child alone is wider), so it cannot push its container wider.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    var alignment: HorizontalAlignment = .leading

    private func rows(_ sizes: [CGSize], maxWidth: CGFloat) -> [[Int]] {
        var rows: [[Int]] = [[]]
        var x: CGFloat = 0
        for (i, s) in sizes.enumerated() {
            if !rows[rows.count - 1].isEmpty && x + spacing + s.width > maxWidth {
                rows.append([])
                x = 0
            }
            x += (rows[rows.count - 1].isEmpty ? 0 : spacing) + s.width
            rows[rows.count - 1].append(i)
        }
        return rows
    }

    private func rowWidth(_ row: [Int], _ sizes: [CGSize]) -> CGFloat {
        row.reduce(0) { $0 + sizes[$1].width } + spacing * CGFloat(max(row.count - 1, 0))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let maxW = proposal.width ?? .infinity
        let rs = rows(sizes, maxWidth: maxW)
        let w = rs.map { rowWidth($0, sizes) }.max() ?? 0
        let h = rs.map { r in r.map { sizes[$0].height }.max() ?? 0 }.reduce(0, +) + spacing * CGFloat(max(rs.count - 1, 0))
        return CGSize(width: w, height: h)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        var y = bounds.minY
        for r in rows(sizes, maxWidth: bounds.width) {
            let rw = rowWidth(r, sizes)
            var x: CGFloat
            switch alignment {
            case .trailing: x = bounds.maxX - rw
            case .center: x = bounds.minX + (bounds.width - rw) / 2
            default: x = bounds.minX
            }
            let rh = r.map { sizes[$0].height }.max() ?? 0
            for i in r {
                subviews[i].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(sizes[i]))
                x += sizes[i].width + spacing
            }
            y += rh + spacing
        }
    }
}

private struct ImageThumb: View {
    let path: String
    /// The message's images, browsed with ← → in the viewer.
    var group: [String] = []
    var index = 0
    @State private var image: NSImage?

    var body: some View {
        Button { AppModel.current?.showImages(group.isEmpty ? [path] : group, at: index) } label: {
            Group {
                if let image {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                } else {
                    Color.secondary.opacity(0.12).overlay(Image(systemName: "photo").foregroundStyle(.secondary))
                }
            }
            .frame(width: 140, height: 100)
            .clipShape(RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.secondary.opacity(0.2)))
        }
        .buttonStyle(.plain)
        .help("View \((path as NSString).lastPathComponent)")
        .onAppear { if image == nil { image = NSImage(contentsOfFile: path) } }
    }
}

/// Images shown over the window (click a thumbnail): ← → or the side buttons go through the message's images,
/// Esc or a click outside closes.
struct ImageViewerState: Equatable {
    var paths: [String]
    var index: Int
}

struct ImageViewer: View {
    @ObservedObject var app: AppModel
    let state: ImageViewerState
    @FocusState private var focused: Bool

    private var path: String { state.paths[min(max(state.index, 0), state.paths.count - 1)] }
    private var many: Bool { state.paths.count > 1 }

    var body: some View {
        ZStack {
            Color.black.opacity(0.82)
                .contentShape(Rectangle())
                .onTapGesture { app.imageViewer = nil }
            if let image = NSImage(contentsOfFile: path) {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: min(image.size.width, 4000), maxHeight: min(image.size.height, 4000))
                    .padding(.horizontal, many ? 70 : 30)
                    .padding(.top, 50)
                    .padding(.bottom, 60)
                    .shadow(radius: 12)
            } else {
                Text("Could not open \((path as NSString).lastPathComponent)").foregroundStyle(.white)
            }
            if many {
                HStack {
                    arrow("chevron.left", enabled: state.index > 0) { step(-1) }
                    Spacer()
                    arrow("chevron.right", enabled: state.index < state.paths.count - 1) { step(1) }
                }
                .padding(.horizontal, 16)
            }
            VStack {
                HStack(spacing: 14) {
                    Spacer()
                    Button { NSWorkspace.shared.open(URL(fileURLWithPath: path)) } label: {
                        Image(systemName: "arrow.up.forward.app")
                    }
                    .help("Open in the default app")
                    Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) } label: {
                        Image(systemName: "folder")
                    }
                    .help("Show in Finder")
                    Button { app.imageViewer = nil } label: { Image(systemName: "xmark") }
                        .help("Close (Esc)")
                }
                .buttonStyle(.plain)
                .scaledFont(size: 15, weight: .semibold)
                .foregroundStyle(.white.opacity(0.9))
                .padding(16)
                Spacer()
                Text((path as NSString).lastPathComponent + (many ? "  ·  \(state.index + 1) / \(state.paths.count)" : ""))
                    .scaledFont(size: 12)
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(.bottom, 18)
            }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear { focused = true }
        .onKeyPress(.leftArrow) { step(-1); return .handled }
        .onKeyPress(.rightArrow) { step(1); return .handled }
        .onKeyPress(.escape) { app.imageViewer = nil; return .handled }
        .onKeyPress(.space) { app.imageViewer = nil; return .handled }
    }

    private func step(_ d: Int) {
        let i = state.index + d
        guard state.paths.indices.contains(i) else { return }
        app.imageViewer?.index = i
    }

    private func arrow(_ icon: String, enabled: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .scaledFont(size: 20, weight: .semibold)
                .frame(width: 44, height: 44)
                .background(Circle().fill(Color.white.opacity(0.15)))
                .foregroundStyle(.white)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.25)
        .disabled(!enabled)
    }
}
