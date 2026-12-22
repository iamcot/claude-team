import Foundation

/// Requests from the Monaco page (JSON `{op, args}`) answered from a `CodeWorkspace`. Pure, so it is tested in Core;
/// the app only moves JSON between WKWebView and this.
public struct CodeBridge: Sendable {
    public let workspace: CodeWorkspace
    /// Project folder the worktree forked from (diff base = merge-base with its HEAD); nil = diff against HEAD.
    public let diffAgainst: String?

    public init(root: String, diffAgainst: String? = nil) {
        workspace = CodeWorkspace(root: root, allowLinks: true)
        self.diffAgainst = diffAgainst
    }

    public func handle(op: String, args: JSONValue) -> Result<JSONValue, CodeWorkspace.Failure> {
        do {
            switch op {
            case "list":
                let entries = try workspace.list(args["path"]?.stringValue ?? "")
                return .success(.array(entries.map { ["name": .string($0.name), "path": .string($0.path), "dir": .bool($0.dir)] }))
            case "open":
                let path = try required(args, "path")
                let doc = try workspace.open(path)
                return .success(["content": .string(doc.content), "hash": .string(doc.hash)])
            case "save":
                let path = try required(args, "path")
                let content = args["content"]?.stringValue ?? ""
                let base = args["baseHash"]?.stringValue
                switch try workspace.save(path, content: content, baseHash: base, force: args["force"]?.boolValue ?? false) {
                case .saved(let h): return .success(["saved": true, "hash": .string(h)])
                case .conflict(let cur): return .success(["saved": false, "conflict": true, "hash": cur.map(JSONValue.string) ?? .null])
                }
            case "hashes":
                // Change watcher: current hash of each open file (null = deleted).
                var out: [String: JSONValue] = [:]
                for p in args["paths"]?.arrayValue?.compactMap(\.stringValue) ?? [] {
                    out[p] = (try? workspace.currentHash(p)).map(JSONValue.string) ?? .null
                }
                return .success(.object(out))
            case "changes":
                guard let base = workspace.diffBase(against: diffAgainst) else {
                    return .success(["git": false, "files": []])
                }
                let files = workspace.changes(base: base)
                return .success(["git": true, "base": .string(base),
                                 "files": .array(files.map { ["status": .string($0.status), "path": .string($0.path)] }),
                                 "tree": ChangeTree(files).json])
            case "diff":
                let path = try required(args, "path")
                guard let base = args["base"]?.stringValue ?? workspace.diffBase(against: diffAgainst) else {
                    throw CodeWorkspace.Failure.io("Not a git repository")
                }
                let original = workspace.baseContent(path, base: base)
                let current = try? workspace.open(path)
                return .success(["original": .string(original), "content": .string(current?.content ?? ""),
                                 "hash": current.map { .string($0.hash) } ?? .null])
            default:
                throw CodeWorkspace.Failure.io("Unknown operation \(op)")
            }
        } catch let f as CodeWorkspace.Failure {
            return .failure(f)
        } catch {
            return .failure(.io(error.localizedDescription))
        }
    }

    private func required(_ args: JSONValue, _ key: String) throws -> String {
        guard let v = args[key]?.stringValue, !v.isEmpty else { throw CodeWorkspace.Failure.io("\(key) is required") }
        return v
    }
}
