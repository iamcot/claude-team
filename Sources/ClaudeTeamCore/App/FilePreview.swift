import Foundation

/// Files shown as a document (Quick Look) instead of as text in the code editor.
public enum FilePreview {
    /// SVG, HTML and CSV are not here: they are text people edit, so they stay in the editor.
    public static let extensions: Set<String> = Attachments.imageExtensions.union([
        "icns", "ico", "avif", "psd",
        "pdf", "doc", "docx", "xls", "xlsx", "xlsm", "ppt", "pptx", "rtf", "odt", "pages", "numbers", "key",
        "mp4", "mov", "m4v", "mp3", "m4a", "wav", "aiff",
    ])

    public static func handles(_ path: String) -> Bool {
        extensions.contains((path as NSString).pathExtension.lowercased())
    }
}
