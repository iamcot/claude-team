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
                    ForEach(images, id: \.self) { p in ImageThumb(path: p) }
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
    @State private var image: NSImage?

    var body: some View {
        Button { NSWorkspace.shared.open(URL(fileURLWithPath: path)) } label: {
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
        .help("Open \((path as NSString).lastPathComponent)")
        .onAppear { if image == nil { image = NSImage(contentsOfFile: path) } }
    }
}
