import Quartz
import SwiftUI

/// The system's Quick Look inside a tab: PDF, Word, Excel, PowerPoint, images, audio and video, read-only.
struct QuickLookView: NSViewRepresentable {
    let url: URL
    /// A new value reads the file again.
    var version = 0

    final class Coordinator {
        var url: URL?
        var version = 0
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> QLPreviewView {
        let view: QLPreviewView! = QLPreviewView(frame: .zero, style: .normal)
        view.autostarts = false
        // Closed in dismantleNSView: SwiftUI may move the view between windows while it is still shown.
        view.shouldCloseWithWindow = false
        return view
    }

    func updateNSView(_ view: QLPreviewView, context: Context) {
        let c = context.coordinator
        if c.url != url {
            c.url = url
            c.version = version
            // The real file: for a link Quick Look would show the link's icon.
            view.previewItem = url.resolvingSymlinksInPath() as NSURL
        } else if c.version != version {
            c.version = version
            view.refreshPreviewItem()
        }
    }

    static func dismantleNSView(_ view: QLPreviewView, coordinator: Coordinator) {
        view.close()
    }
}
