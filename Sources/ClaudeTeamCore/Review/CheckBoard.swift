import Foundation

/// Everything the check runs of one work thread found, laid out for the Checks tab: findings grouped by file and line,
/// the proven problems in reading order (for Previous/Next), and the verdict line. Pure data, built from the stored
/// `ThreadReview`s, so it can be tested without the UI.
public struct CheckBoard: Equatable {
    public struct Finding: Identifiable, Equatable {
        /// "<kind>#<index in that run's checks>": stable while the run's list does not change.
        public let id: String
        public let kind: ReviewKind
        public let check: ReviewCheck
        /// Path relative to the thread's folder ("Sources/Sync/TenantSync.swift"), or the path as written when it is
        /// outside every known folder. nil = the finding is not tied to a file.
        public let path: String?
        /// File to open: in the thread's folder when the file is there, else the path the checker wrote (a test file
        /// that only exists in the check's copy).
        public let openPath: String?

        public var line: Int? { check.line }
        public var verdict: IncidentCheckVerdict { check.verdict }
    }

    public struct LineGroup: Equatable {
        public let line: Int?
        public let findings: [Finding]
        /// The worst verdict on this line (broken, then open, then holds): its colour marks the line.
        public var worst: IncidentCheckVerdict {
            if findings.contains(where: { $0.verdict == .broken }) { return .broken }
            if findings.contains(where: { $0.verdict == .open }) { return .open }
            return .holds
        }
    }

    public struct FileGroup: Equatable {
        public let path: String
        public let openPath: String
        public let lines: [LineGroup]
    }

    public let reviews: [ThreadReview]
    public let findings: [Finding]
    /// Findings with a file, by path and then by line (findings without a line first in their file).
    public let files: [FileGroup]
    /// Findings not tied to a file (a gap in the ticket, a criterion checked across the code).
    public let loose: [Finding]

    /// - Parameters:
    ///   - root: the thread's folder (its worktree, or the project folder).
    ///   - otherRoots: more folders a checker may have written absolute paths in (the project folder).
    ///   - exists: file check, replaceable in tests.
    public init(reviews: [ThreadReview], root: String, otherRoots: [String] = [],
                exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) {
        self.reviews = reviews
        var all: [Finding] = []
        for r in reviews {
            for (i, c) in r.checks.enumerated() {
                var rel: String? = nil
                var open: String? = nil
                if let f = c.file {
                    rel = Self.relative(f, roots: [root] + otherRoots)
                    if let rel, !rel.hasPrefix("/") {
                        let inThread = (root as NSString).appendingPathComponent(rel)
                        open = exists(inThread) ? inThread : f
                    } else {
                        open = f
                    }
                }
                all.append(Finding(id: "\(r.kind.rawValue)#\(i)", kind: r.kind, check: c, path: rel, openPath: open))
            }
        }
        findings = all

        var byPath: [String: [Finding]] = [:]
        var order: [String] = []
        for f in all {
            guard let p = f.path else { continue }
            if byPath[p] == nil { order.append(p) }
            byPath[p, default: []].append(f)
        }
        files = order.sorted().map { p in
            let items = byPath[p] ?? []
            var lineOrder: [Int?] = []
            var byLine: [Int: [Finding]] = [:]
            var noLine: [Finding] = []
            for f in items {
                if let l = f.line {
                    if byLine[l] == nil { lineOrder.append(l) }
                    byLine[l, default: []].append(f)
                } else {
                    noLine.append(f)
                }
            }
            var groups: [LineGroup] = noLine.isEmpty ? [] : [LineGroup(line: nil, findings: noLine)]
            for l in lineOrder.compactMap({ $0 }).sorted() { groups.append(LineGroup(line: l, findings: byLine[l] ?? [])) }
            return FileGroup(path: p, openPath: items.first?.openPath ?? p, lines: groups)
        }
        loose = all.filter { $0.path == nil }
    }

    /// Findings in the order the tab shows them: file by file, line by line, then the loose ones.
    public var ordered: [Finding] {
        files.flatMap { $0.lines.flatMap { $0.findings } } + loose
    }

    /// Proven problems, in reading order: what Previous/Next step through.
    public var problems: [Finding] { ordered.filter { $0.verdict == .broken } }
    public var open: [Finding] { ordered.filter { $0.verdict == .open } }
    public var holds: [Finding] { ordered.filter { $0.verdict == .holds } }

    public func review(_ kind: ReviewKind) -> ThreadReview? { reviews.first { $0.kind == kind } }
    public func findings(_ kind: ReviewKind) -> [Finding] { ordered.filter { $0.kind == kind } }

    public var anyRunning: Bool { reviews.contains { $0.status == .running } }

    /// The verdict at the top: "Not ready to merge: 3 problems proven, 2 open", "No problems proven", or what is
    /// still running.
    public var verdict: String {
        let p = problems.count, o = open.count
        if reviews.isEmpty { return "Nothing checked yet" }
        if p > 0 {
            return "Not ready to merge: \(p) problem\(p == 1 ? "" : "s") proven" + (o > 0 ? ", \(o) open" : "")
        }
        if anyRunning && findings.isEmpty { return "Checking…" }
        if o > 0 { return "No problems proven, \(o) still open" }
        if findings.isEmpty { return reviews.allSatisfy({ $0.status == .failed }) ? "The checks did not finish" : "Nothing was recorded" }
        return "No problems proven"
    }

    /// Review lenses nobody looked at this time (no review, or the review did not cover them).
    public var blindLenses: [ReviewLens] {
        guard let r = review(.review) else { return [] }
        return ReviewLens.allCases.filter { !r.lenses.contains($0) || r.checks($0).isEmpty }
    }

    /// Path of a finding's file relative to the first root that holds it. A path inside a check's copy
    /// (`<repo>/.claude-team/checks/<name>/…`) maps back to the same path in the thread's folder. Paths outside every
    /// root stay as written.
    public static func relative(_ file: String, roots: [String]) -> String {
        var f = file.trimmingCharacters(in: .whitespaces)
        if f.hasPrefix("./") { f = String(f.dropFirst(2)) }
        if let r = f.range(of: "/.claude-team/checks/") {
            let rest = f[r.upperBound...]
            if let slash = rest.firstIndex(of: "/") { return String(rest[rest.index(after: slash)...]) }
        }
        guard f.hasPrefix("/") else { return f }
        for root in roots where !root.isEmpty {
            let base = root.hasSuffix("/") ? root : root + "/"
            if f.hasPrefix(base) { return String(f.dropFirst(base.count)) }
        }
        return f
    }
}
