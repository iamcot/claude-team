import SwiftUI
import AppKit
import ClaudeTeamCore

/// ⌘P: search box at the top middle; type part of a file name, arrows pick, Return opens it.
struct QuickOpen: View {
    @ObservedObject var app: AppModel
    let root: String
    @State private var query = ""
    @State private var files: [String] = []
    @State private var index = 0
    @FocusState private var focused: Bool

    private var results: [String] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        if q.isEmpty { return Array(files.prefix(40)) }
        var scored: [(String, Int)] = []
        for f in files {
            if let s = Self.score(f, q) { scored.append((f, s)) }
        }
        return scored.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.count < $1.0.count }.prefix(40).map(\.0)
    }

    /// Letters of the query in order inside the path; better when they sit in the file name, at word starts, or together.
    static func score(_ path: String, _ q: String) -> Int? {
        let p = Array(path.lowercased()), name = Array((path as NSString).lastPathComponent.lowercased())
        let want = Array(q.replacingOccurrences(of: " ", with: ""))
        guard !want.isEmpty else { return 0 }
        func run(_ s: [Character], _ bonusStart: Int) -> Int? {
            var i = 0, score = 0, prev = -2
            for (k, c) in s.enumerated() where i < want.count && c == want[i] {
                score += 1
                if k == prev + 1 { score += 3 }
                if k == 0 || "/._-".contains(s[k - 1]) { score += 4 }
                prev = k; i += 1
            }
            return i == want.count ? score + bonusStart : nil
        }
        if String(name).contains(String(want)) { return 100 + (run(name, 20) ?? 0) }
        if let s = run(name, 40) { return 50 + s }
        return run(p, 0)
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.001).ignoresSafeArea().onTapGesture { app.showQuickOpen = false }
            VStack(spacing: 0) {
                TextField("Go to file…", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .padding(12)
                    .focused($focused)
                    .onSubmit { open(index) }
                    .onKeyPress(.downArrow) { index = min(index + 1, max(results.count - 1, 0)); return .handled }
                    .onKeyPress(.upArrow) { index = max(index - 1, 0); return .handled }
                    .onKeyPress(.escape) { app.showQuickOpen = false; return .handled }
                Divider()
                if results.isEmpty {
                    Text(files.isEmpty ? "Reading files…" : "No matching file").foregroundStyle(.secondary)
                        .font(.system(size: 12)).padding(14)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(Array(results.enumerated()), id: \.offset) { i, f in
                                    row(f, selected: i == index).id(i)
                                        .onTapGesture { open(i) }
                                }
                            }
                        }
                        .frame(maxHeight: 340)
                        .onChange(of: index) { _, i in proxy.scrollTo(i) }
                    }
                }
            }
            .frame(width: 560)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.12)))
            .shadow(radius: 24, y: 8)
            .padding(.top, 70)
        }
        .onAppear { focused = true; load() }
        .onChange(of: query) { _, _ in index = 0 }
    }

    private func row(_ f: String, selected: Bool) -> some View {
        let name = (f as NSString).lastPathComponent
        let dir = (f as NSString).deletingLastPathComponent
        return HStack(spacing: 8) {
            Image(systemName: "doc.text").foregroundStyle(.secondary).font(.system(size: 11))
            Text(name).font(.system(size: 13))
            Text(dir).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12).padding(.vertical, 5)
        .background(selected ? Color.accentColor.opacity(0.25) : .clear)
        .contentShape(Rectangle())
    }

    private func open(_ i: Int) {
        let r = results
        guard r.indices.contains(i) else { return }
        app.showQuickOpen = false
        app.openFile(URL(fileURLWithPath: root).appendingPathComponent(r[i]))
    }

    private func load() {
        let root = root
        DispatchQueue.global(qos: .userInitiated).async {
            let links = FolderLinks.list(in: root)
            let names = Set(links.map(\.name))
            // Git lists a linked folder as one file: replace that by the files inside it.
            var list = Self.listFiles(root).filter { !names.contains($0) }
            for l in links { list += Self.listFiles(l.target).map { l.name + "/" + $0 } }
            let all = list
            DispatchQueue.main.async { files = all }
        }
    }

    /// Tracked and untracked (not ignored) files by git; without git, a walk that skips build folders.
    nonisolated static func listFiles(_ root: String) -> [String] {
        let o = Git.runRaw(["ls-files", "-co", "--exclude-standard", "-z"], cwd: root)
        let skip: Set<String> = ["node_modules", ".git", "build", "dist", ".build", "target", "DerivedData", ".gradle", "vendor"]
        if !o.out.isEmpty {
            var list = o.out.split(separator: "\0").map(String.init)
            // Files git ignores (local config such as default-env.json) are still files you open; build folders stay out.
            let ig = Git.runRaw(["ls-files", "-o", "-i", "--exclude-standard", "-z"], cwd: root)
            list += ig.out.split(separator: "\0").map(String.init).filter { path in
                !path.split(separator: "/").contains { skip.contains(String($0)) || $0.hasPrefix(".") && $0 != ".env" && !$0.hasPrefix(".env") }
                    || path.hasSuffix(".json") && !path.contains("node_modules/")
                        && !path.split(separator: "/").contains { skip.contains(String($0)) }
            }
            return Array(Set(list)).sorted()
        }
        var out: [String] = []
        guard let e = FileManager.default.enumerator(at: URL(fileURLWithPath: root), includingPropertiesForKeys: [.isRegularFileKey],
                                                     options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        for case let u as URL in e {
            if skip.contains(u.lastPathComponent) { e.skipDescendants(); continue }
            if (try? u.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
                out.append(String(u.path.dropFirst(root.count + 1)))
            }
            if out.count > 100_000 { break }
        }
        return out.sorted()
    }
}
