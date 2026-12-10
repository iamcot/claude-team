import AppKit
import SwiftUI
import WebKit
import ClaudeTeamCore

/// Description or comment rendered as GitHub-flavoured Markdown (tables, lists, headings) with the pinned
/// `marked` that ships with the code editor. Sized to its content; links open in the browser.
/// Nothing is loaded from the network (CSP), and the HTML is sanitized before it is shown.
struct JiraMarkdownView: NSViewRepresentable {
    let markdown: String
    @Binding var height: CGFloat

    /// `marked` from the Monaco assets, read once; nil when the editor assets are not installed.
    static let markedJS: String? = MonacoAssets.directory
        .flatMap { try? String(contentsOf: $0.appendingPathComponent("ext/marked.umd.js"), encoding: .utf8) }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> WKWebView {
        let web = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        web.navigationDelegate = context.coordinator
        web.setValue(false, forKey: "drawsBackground")
        return web
    }

    func updateNSView(_ web: WKWebView, context: Context) {
        context.coordinator.parent = self
        guard context.coordinator.loaded != markdown, let js = Self.markedJS else { return }
        context.coordinator.loaded = markdown
        web.loadHTMLString(Self.page(markdown: JiraMarkdown.clean(markdown), marked: js), baseURL: nil)
    }

    static func page(markdown: String, marked: String) -> String {
        // JSON string literal for the script; "</" is escaped so the text cannot close the <script> tag.
        let src = (String(data: (try? JSONEncoder().encode(markdown)) ?? Data("\"\"".utf8), encoding: .utf8) ?? "\"\"")
            .replacingOccurrences(of: "</", with: "<\\/")
        return """
        <!doctype html><html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data:">
        <style>
        :root { color-scheme: light dark; }
        html, body { margin: 0; padding: 0; background: transparent; }
        body { font: 13px -apple-system, sans-serif; line-height: 1.45; overflow: hidden; word-wrap: break-word; }
        p { margin: 0 0 6px; } ul, ol { margin: 2px 0 6px; padding-left: 20px; }
        h1, h2, h3, h4 { margin: 10px 0 4px; font-size: 14px; }
        code, pre { font: 12px Menlo, monospace; } pre { white-space: pre-wrap; background: #8881; padding: 6px; border-radius: 4px; }
        table { border-collapse: collapse; margin: 4px 0 8px; } td, th { border: 1px solid #8885; padding: 3px 6px; vertical-align: top; text-align: left; }
        a { color: -apple-system-blue; }
        </style>
        <script>\(marked)</script></head><body><div id="c"></div><script>
        function sanitize(html) {
          const doc = new DOMParser().parseFromString(html, 'text/html');
          doc.querySelectorAll('script,iframe,frame,object,embed,style,link,meta,base,form,input,button,textarea,select,img')
            .forEach(e => e.remove());
          for (const e of doc.body.querySelectorAll('*')) {
            for (const a of [...e.attributes]) {
              const n = a.name.toLowerCase(), v = a.value.trim().toLowerCase();
              if (n.startsWith('on') || n === 'style' || n === 'srcdoc' || ((n === 'href' || n === 'src') && /^(javascript|vbscript|data):/.test(v)))
                e.removeAttribute(a.name);
            }
          }
          return doc.body.innerHTML;
        }
        document.getElementById('c').innerHTML = sanitize(window.marked.parse(\(src), { gfm: true, breaks: true }));
        </script></body></html>
        """
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var parent: JiraMarkdownView
        var loaded: String?

        init(_ parent: JiraMarkdownView) { self.parent = parent }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            webView.evaluateJavaScript("document.getElementById('c').scrollHeight") { value, _ in
                guard let h = value as? CGFloat ?? (value as? Double).map({ CGFloat($0) }) else { return }
                DispatchQueue.main.async { self.parent.height = max(20, h + 4) }
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if action.navigationType == .linkActivated, let url = action.request.url {
                if ["http", "https", "mailto"].contains(url.scheme ?? "") { NSWorkspace.shared.open(url) }
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }
    }
}
