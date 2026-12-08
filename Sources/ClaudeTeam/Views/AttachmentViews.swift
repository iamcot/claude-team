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
            Text(url.lastPathComponent).font(.system(size: 11)).lineLimit(1).truncationMode(.middle)
            Button(action: onRemove) { Image(systemName: "xmark.circle.fill").font(.system(size: 11)) }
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

/// Attachments of a sent message: images as thumbnails (click opens them), other files as chips (click shows
/// them in Finder).
struct SentAttachments: View {
    let paths: [String]
    var alignment: HorizontalAlignment = .trailing

    var body: some View {
        VStack(alignment: alignment, spacing: 6) {
            let images = paths.filter { Attachments.isImage($0) }
            let others = paths.filter { !Attachments.isImage($0) }
            if !images.isEmpty {
                HStack(spacing: 6) {
                    ForEach(Array(images.enumerated()), id: \.element) { i, p in ImageThumb(path: p, group: images, index: i) }
                }
            }
            ForEach(others, id: \.self) { p in
                let exists = FileManager.default.fileExists(atPath: p)
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)])
                } label: {
                    HStack(spacing: 6) {
                        AttachmentIcon(path: p, size: 22)
                        Text((p as NSString).lastPathComponent).font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 9).fill(Color.secondary.opacity(0.1)))
                }
                .buttonStyle(.plain)
                .disabled(!exists)
                .opacity(exists ? 1 : 0.5)
                .help(exists ? "Show in Finder: \(p)" : "File no longer exists: \(p)")
            }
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
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white.opacity(0.9))
                .padding(16)
                Spacer()
                Text((path as NSString).lastPathComponent + (many ? "  ·  \(state.index + 1) / \(state.paths.count)" : ""))
                    .font(.system(size: 12))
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
                .font(.system(size: 20, weight: .semibold))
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
