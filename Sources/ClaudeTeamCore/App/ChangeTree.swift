import Foundation

/// Changed files grouped by folder, like VS Code's Source Control "View as Tree": folders first, then files,
/// each sorted by name; a folder whose only child is another folder is shown as one row ("Sources/App").
/// Used by the app sidebar and, as JSON, by the Monaco page.
public struct ChangeTree: Equatable, Sendable {
    public indirect enum Node: Equatable, Sendable, Identifiable {
        /// `name` may hold several segments after compaction; `path` is the full folder path.
        case folder(name: String, path: String, children: [Node])
        case file(CodeWorkspace.Change)

        public var id: String {
            switch self {
            case .folder(_, let path, _): return "d:" + path
            case .file(let c): return "f:" + c.path
            }
        }

        public var children: [Node]? {
            if case .folder(_, _, let kids) = self { return kids }
            return nil
        }

        /// Changed files under this node (1 for a file).
        public var fileCount: Int {
            switch self {
            case .file: return 1
            case .folder(_, _, let kids): return kids.reduce(0) { $0 + $1.fileCount }
            }
        }

        /// Paths of the changed files under this node.
        public var filePaths: [String] {
            switch self {
            case .file(let c): return [c.path]
            case .folder(_, _, let kids): return kids.flatMap(\.filePaths)
            }
        }

        public var json: JSONValue {
            switch self {
            case .folder(let name, let path, let kids):
                return ["name": .string(name), "path": .string(path), "dir": true, "children": .array(kids.map(\.json))]
            case .file(let c):
                return ["name": .string((c.path as NSString).lastPathComponent), "path": .string(c.path),
                        "status": .string(c.status),
                        "added": c.added.map { .number(Double($0)) } ?? .null,
                        "removed": c.removed.map { .number(Double($0)) } ?? .null]
            }
        }
    }

    public let roots: [Node]

    public init(_ changes: [CodeWorkspace.Change]) {
        final class Dir {
            var dirs: [String: Dir] = [:]
            var files: [CodeWorkspace.Change] = []
        }
        let top = Dir()
        for c in changes {
            var d = top
            let parts = c.path.split(separator: "/").map(String.init)
            for seg in parts.dropLast() {
                if let next = d.dirs[seg] { d = next } else { let next = Dir(); d.dirs[seg] = next; d = next }
            }
            d.files.append(c)
        }
        func order(_ a: String, _ b: String) -> Bool {
            let r = a.localizedStandardCompare(b)
            return r == .orderedSame ? a < b : r == .orderedAscending
        }
        func build(_ d: Dir, prefix: String) -> [Node] {
            let folders = d.dirs.keys.sorted(by: order).map { key -> Node in
                var name = key
                var node = d.dirs[key]!
                // Compact a chain of folders that hold nothing but one folder each.
                while node.files.isEmpty, node.dirs.count == 1, let only = node.dirs.first {
                    name += "/" + only.key
                    node = only.value
                }
                let path = prefix.isEmpty ? name : prefix + "/" + name
                return .folder(name: name, path: path, children: build(node, prefix: path))
            }
            let files = d.files
                .sorted { order(($0.path as NSString).lastPathComponent, ($1.path as NSString).lastPathComponent) }
                .map(Node.file)
            return folders + files
        }
        roots = build(top, prefix: "")
    }

    public var json: JSONValue { .array(roots.map(\.json)) }

    /// One line of the tree as shown: folders under a collapsed folder are left out.
    public struct Row: Equatable, Sendable, Identifiable {
        public let node: Node
        public let depth: Int
        public var id: String { node.id }
    }

    /// Rows to show, top to bottom; `collapsed` holds folder paths the person closed.
    public func rows(collapsed: Set<String>) -> [Row] {
        var out: [Row] = []
        func walk(_ nodes: [Node], _ depth: Int) {
            for n in nodes {
                out.append(Row(node: n, depth: depth))
                if case .folder(_, let path, let kids) = n, !collapsed.contains(path) { walk(kids, depth + 1) }
            }
        }
        walk(roots, 0)
        return out
    }
}
