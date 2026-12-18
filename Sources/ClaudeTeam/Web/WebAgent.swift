import AppKit
import WebKit
import ClaudeTeamCore

/// The `browser` MCP tool: lets a thread read and test pages in the built-in browser.
/// Actions that change the page (click, type, eval) were already approved by the user before they get here.
extension WebTab {
    /// Waits until the page stops loading (at most `timeout` seconds).
    func waitLoaded(timeout: Double = 20) async {
        try? await Task.sleep(nanoseconds: 200_000_000)
        let end = Date().addingTimeInterval(timeout)
        while web.isLoading && Date() < end { try? await Task.sleep(nanoseconds: 100_000_000) }
    }

    /// Runs `body` as an async JS function in the page and returns its result.
    func js(_ body: String, _ args: [String: Any] = [:]) async throws -> Any? {
        try await web.callAsyncJavaScript(body, arguments: args, in: nil, contentWorld: .page)
    }
}

@MainActor
extension WebBrowserStore {
    func run(_ p: JSONValue) async -> Result<JSONValue, AppSocketError> {
        let action = p["action"]?.stringValue ?? ""
        let sel = p["selector"]?.stringValue ?? ""
        func fail(_ m: String) -> Result<JSONValue, AppSocketError> { .failure(AppSocketError(m)) }
        func ok(_ v: JSONValue) -> Result<JSONValue, AppSocketError> { .success(v) }
        func parse(_ any: Any?) -> JSONValue { (any as? String).flatMap { JSONValue.parse($0) } ?? .null }
        func cap(_ s: String, _ n: Int) -> String { s.count > n ? String(s.prefix(n)) + "\n[cut at \(n) characters]" : s }
        func state(_ t: WebTab) -> JSONValue { ["url": .string(t.web.url?.absoluteString ?? ""), "title": .string(t.web.title ?? "")] }

        switch action {
        case "tabs":
            return ok(.array(tabs.enumerated().map { i, t in
                ["index": .number(Double(i)), "url": .string(t.web.url?.absoluteString ?? t.urlText),
                 "title": .string(t.title), "selected": .bool(t.id == current?.id)]
            }))
        case "select_tab", "close_tab":
            guard let i = p["index"]?.intValue, tabs.indices.contains(i) else { return fail("index is not a tab; use action tabs.") }
            if action == "select_tab" { selected = tabs[i].id; persist() } else { close(tabs[i].id) }
            return ok("done")
        case "open":
            guard let raw = p["url"]?.stringValue, WebTab.resolve(raw) != nil else { return fail("open needs a url.") }
            let t = p["new_tab"]?.boolValue == true ? add(raw) : (current ?? add(raw))
            if p["new_tab"]?.boolValue != true { t.go(raw) }
            await t.waitLoaded()
            return ok(state(t))
        default: break
        }

        guard let tab = current else { return fail("No browser tab.") }
        do {
            switch action {
            case "back": tab.web.goBack(); await tab.waitLoaded(); return ok(state(tab))
            case "forward": tab.web.goForward(); await tab.waitLoaded(); return ok(state(tab))
            case "reload": tab.web.reload(); await tab.waitLoaded(); return ok(state(tab))
            case "read":
                let r = parse(try await tab.js("""
                    const el = sel ? document.querySelector(sel) : document.body;
                    if (!el) return JSON.stringify({error: 'no element for ' + sel});
                    return JSON.stringify({url: location.href, title: document.title, text: el.innerText});
                    """, ["sel": sel]))
                guard var o = r.objectValue else { return fail("Could not read the page.") }
                if let e = o["error"]?.stringValue { return fail(e) }
                o["text"] = .string(cap(o["text"]?.stringValue ?? "", p["max_chars"]?.intValue ?? 20_000))
                return ok(.object(o))
            case "html":
                let h = try await tab.js("""
                    const el = sel ? document.querySelector(sel) : document.documentElement;
                    return el ? el.outerHTML : null;
                    """, ["sel": sel]) as? String
                guard let h else { return fail("no element for \(sel)") }
                return ok(.string(cap(h, 60_000)))
            case "console":
                let clear = p["clear"]?.boolValue ?? true
                return ok(parse(try await tab.js("const l = window.__ct || []; if (clear) window.__ct = []; return JSON.stringify(l);", ["clear": clear])))
            case "wait":
                let timeout = Double(p["timeout_ms"]?.intValue ?? 10_000) / 1000
                if sel.isEmpty {
                    try? await Task.sleep(nanoseconds: UInt64(min(max(p["ms"]?.intValue ?? 500, 0), 30_000)) * 1_000_000)
                    return ok("done")
                }
                let end = Date().addingTimeInterval(timeout)
                while Date() < end {
                    if (try await tab.js("return !!document.querySelector(sel);", ["sel": sel]) as? Bool) == true { return ok("found") }
                    try? await Task.sleep(nanoseconds: 200_000_000)
                }
                return fail("Timed out waiting for \(sel).")
            case "click":
                guard !sel.isEmpty else { return fail("click needs a selector.") }
                let r = try await tab.js("""
                    const el = document.querySelector(sel); if (!el) return 'no element for ' + sel;
                    el.scrollIntoView({block: 'center'}); el.click(); return 'ok';
                    """, ["sel": sel]) as? String
                guard r == "ok" else { return fail(r ?? "click failed") }
                await tab.waitLoaded(timeout: 10)
                return ok(state(tab))
            case "type":
                guard !sel.isEmpty else { return fail("type needs a selector.") }
                let r = try await tab.js("""
                    const el = document.querySelector(sel); if (!el) return 'no element for ' + sel;
                    el.focus();
                    const d = Object.getOwnPropertyDescriptor(Object.getPrototypeOf(el), 'value');
                    if (d && d.set) d.set.call(el, text); else el.value = text;
                    el.dispatchEvent(new Event('input', {bubbles: true}));
                    el.dispatchEvent(new Event('change', {bubbles: true}));
                    if (submit) {
                      const o = {key: 'Enter', code: 'Enter', keyCode: 13, which: 13, bubbles: true, cancelable: true};
                      const go = el.dispatchEvent(new KeyboardEvent('keydown', o));
                      el.dispatchEvent(new KeyboardEvent('keypress', o)); el.dispatchEvent(new KeyboardEvent('keyup', o));
                      if (go && el.form && el.form.requestSubmit) el.form.requestSubmit();
                    }
                    return 'ok';
                    """, ["sel": sel, "text": p["text"]?.stringValue ?? "", "submit": p["submit"]?.boolValue ?? false]) as? String
                guard r == "ok" else { return fail(r ?? "type failed") }
                if p["submit"]?.boolValue == true { await tab.waitLoaded(timeout: 10) }
                return ok("ok")
            case "eval":
                guard let script = p["script"]?.stringValue, !script.isEmpty else { return fail("eval needs a script.") }
                let body = "try { const __r = await (async () => {\n\(script)\n})(); return JSON.stringify(__r === undefined ? null : __r); } catch (e) { return JSON.stringify({__error: String(e)}); }"
                let r = parse(try await tab.js(body))
                if let e = r["__error"]?.stringValue { return fail("JS error: \(e)") }
                if let s = r.stringValue { return ok(.string(cap(s, 20_000))) }
                return ok(r)
            case "screenshot":
                let cfg = WKSnapshotConfiguration()
                if !sel.isEmpty {
                    let r = parse(try await tab.js("""
                        const el = document.querySelector(sel); if (!el) return null;
                        el.scrollIntoView({block: 'center'}); const b = el.getBoundingClientRect();
                        return JSON.stringify({x: b.x, y: b.y, w: b.width, h: b.height});
                        """, ["sel": sel]))
                    guard let x = r["x"]?.doubleValue, let y = r["y"]?.doubleValue,
                          let w = r["w"]?.doubleValue, let h = r["h"]?.doubleValue else { return fail("no element for \(sel)") }
                    cfg.rect = CGRect(x: x, y: y, width: max(w, 1), height: max(h, 1))
                }
                let image = try await tab.web.takeSnapshot(configuration: cfg)
                guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
                      let png = rep.representation(using: .png, properties: [:]) else { return fail("Could not make the picture.") }
                let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claudeteam/shots", isDirectory: true)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let old = Date().addingTimeInterval(-86_400)
                for f in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
                    if let d = try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, d < old {
                        try? FileManager.default.removeItem(at: f)
                    }
                }
                let file = dir.appendingPathComponent("shot-\(UUID().uuidString.prefix(8)).png")
                try png.write(to: file)
                return ok(["path": .string(file.path), "note": "Open it with the Read tool to see the page."])
            default:
                return fail("unknown action \(action).")
            }
        } catch {
            return fail(error.localizedDescription)
        }
    }
}
