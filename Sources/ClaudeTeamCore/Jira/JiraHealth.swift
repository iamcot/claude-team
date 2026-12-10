import Foundation

/// Linked code of an issue (Jira's development panel): pull requests by state, commits, branches.
public struct JiraDevInfo: Equatable, Sendable {
    public var openPRs = 0
    public var mergedPRs = 0
    public var declinedPRs = 0
    public var commits = 0
    public var branches = 0
    public var hasAnything: Bool { openPRs + mergedPRs + declinedPRs + commits + branches > 0 }
    public init(openPRs: Int = 0, mergedPRs: Int = 0, declinedPRs: Int = 0, commits: Int = 0, branches: Int = 0) {
        self.openPRs = openPRs; self.mergedPRs = mergedPRs; self.declinedPRs = declinedPRs
        self.commits = commits; self.branches = branches
    }
}

public enum JiraHealthParser {
    /// `jira_get_issues_development_info`: a list, one object per issue (`issue_key`, `pullRequests[].status`,
    /// `commits`, `branches`). Issues with an `error` are left out (unknown, not "no code").
    public static func devInfo(_ v: JSONValue?) -> [String: JiraDevInfo] {
        var out: [String: JiraDevInfo] = [:]
        for item in JiraAgileParser.list(v, ["issues", "results"]) {
            guard let key = item["issue_key"]?.stringValue ?? item["issueKey"]?.stringValue ?? item["key"]?.stringValue,
                  item["error"] == nil || item["error"]?.isNull == true else { continue }
            var d = JiraDevInfo()
            for pr in item["pullRequests"]?.arrayValue ?? item["pull_requests"]?.arrayValue ?? [] {
                switch (pr["status"]?.stringValue ?? pr["state"]?.stringValue ?? "").uppercased() {
                case "MERGED": d.mergedPRs += 1
                case "DECLINED", "CLOSED", "REJECTED": d.declinedPRs += 1
                default: d.openPRs += 1
                }
            }
            d.commits = item["commits"]?.arrayValue?.count ?? 0
            d.branches = item["branches"]?.arrayValue?.count ?? 0
            out[key] = d
        }
        return out
    }

    /// `jira_get_issue_dates`: when the issue entered its current status (`status_changes[].entered_at`).
    /// No history means it never moved: the creation date.
    public static func enteredCurrentStatus(_ v: JSONValue?, status: String?) -> Date? {
        guard let v else { return nil }
        let current = (v["current_status"]?.stringValue ?? status ?? "").lowercased()
        let changes = JiraAgileParser.list(v["status_changes"], [])
        let open = changes.last { ($0["status"]?.stringValue ?? "").lowercased() == current && $0["exited_at"] == nil }
        let match = open ?? changes.last { ($0["status"]?.stringValue ?? "").lowercased() == current }
        if let s = match?["entered_at"]?.stringValue, let d = JiraIssueParser.parseDate(s) { return d }
        if changes.isEmpty, let s = v["created"]?.stringValue { return JiraIssueParser.parseDate(s) }
        return nil
    }
}

/// One issue as it was on a given day (sprint snapshot).
public struct JiraSnapshotEntry: Codable, Equatable, Sendable {
    public var summary: String
    public var status: String?
    public var category: String?
    public var assignee: String?

    public init(_ i: JiraIssue) {
        summary = i.summary; status = i.status; category = i.statusCategory; assignee = i.assignee
    }
}

/// Daily snapshots of a sprint's issues in `~/.claudeteam/jira/snapshots/<board>-<sprint>.json`
/// (`{"yyyy-MM-dd": {"KEY": entry}}`, last 45 days), for "changes since yesterday" and "added after start".
public final class JiraSnapshotStore: @unchecked Sendable {
    public typealias Day = [String: JiraSnapshotEntry]
    public let directory: URL
    private let lock = NSLock()

    public init(directory: URL = FileManager.default.homeDirectoryForCurrentUser
                    .appendingPathComponent(".claudeteam/jira/snapshots", isDirectory: true)) {
        self.directory = directory
    }

    public static func dayString(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: d)
    }

    private func file(board: String, sprint: String) -> URL {
        let safe = { (s: String) in s.filter { $0.isLetter || $0.isNumber } }
        return directory.appendingPathComponent("\(safe(board))-\(safe(sprint)).json")
    }

    public func load(board: String, sprint: String) -> [String: Day] {
        lock.lock(); defer { lock.unlock() }
        guard let data = try? Data(contentsOf: file(board: board, sprint: sprint)) else { return [:] }
        return (try? JSONDecoder().decode([String: Day].self, from: data)) ?? [:]
    }

    /// Writes today's snapshot (replacing an earlier one from today) and returns all days.
    @discardableResult
    public func save(board: String, sprint: String, issues: [JiraIssue], now: Date = Date()) -> [String: Day] {
        var all = load(board: board, sprint: sprint)
        lock.lock(); defer { lock.unlock() }
        var today: Day = [:]
        for i in issues { today[i.key] = JiraSnapshotEntry(i) }
        all[Self.dayString(now)] = today
        for k in all.keys.sorted().dropLast(45) { all[k] = nil }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        if let data = try? JSONEncoder().encode(all) {
            try? data.write(to: file(board: board, sprint: sprint), options: .atomic)
        }
        return all
    }
}

/// What changed in the sprint between a snapshot and now.
public struct JiraSprintChanges: Equatable, Sendable {
    public struct Move: Equatable, Sendable {
        public var issue: JiraIssue
        public var from: String?
        public var to: String?
    }

    public var since: String?
    public var moved: [Move] = []
    public var reassigned: [Move] = []
    public var added: [JiraIssue] = []
    public var removed: [(key: String, entry: JiraSnapshotEntry)] = []

    public var isEmpty: Bool { moved.isEmpty && reassigned.isEmpty && added.isEmpty && removed.isEmpty }

    public static func == (a: JiraSprintChanges, b: JiraSprintChanges) -> Bool {
        a.since == b.since && a.moved == b.moved && a.reassigned == b.reassigned && a.added == b.added
            && a.removed.map(\.key) == b.removed.map(\.key)
    }

    /// Compares `issues` with the latest snapshot from before today. `since` nil = no earlier snapshot yet.
    public static func compute(issues: [JiraIssue], snapshots: [String: JiraSnapshotStore.Day], now: Date = Date()) -> JiraSprintChanges {
        let today = JiraSnapshotStore.dayString(now)
        guard let day = snapshots.keys.filter({ $0 < today }).max(), let old = snapshots[day] else {
            return JiraSprintChanges(since: nil)
        }
        var c = JiraSprintChanges(since: day)
        let current = Set(issues.map(\.key))
        for i in issues {
            guard let was = old[i.key] else { c.added.append(i); continue }
            if was.status != i.status { c.moved.append(Move(issue: i, from: was.status, to: i.status)) }
            if was.assignee != i.assignee { c.reassigned.append(Move(issue: i, from: was.assignee, to: i.assignee)) }
        }
        c.removed = old.filter { !current.contains($0.key) }.sorted { $0.key < $1.key }.map { (key: $0.key, entry: $0.value) }
        return c
    }
}

/// Sprint health, computed in the app from the sprint's issues plus dates and dev info (no AI).
public struct JiraSprintHealth: Equatable, Sendable {
    public struct Flag: Equatable, Sendable {
        public var issue: JiraIssue
        public var text: String
    }
    public struct Load: Equatable, Sendable {
        public var person: String
        public var todo = 0
        public var inProgress = 0
        public var done = 0
    }

    /// In progress for at least `staleDays` in the same status, longest first, with the day count.
    public var stuck: [Flag] = []
    /// Code and Jira disagree (no code yet, PR merged but not done, done with an open PR).
    public var mismatches: [Flag] = []
    public var addedLate: [JiraIssue] = []
    public var workload: [Load] = []
    /// Per issue: days in the current status (in-progress issues whose dates are known).
    public var daysInStatus: [String: Int] = [:]
    /// Per issue: warnings shown on its card.
    public var warnings: [String: [String]] = [:]

    public static func category(_ i: JiraIssue) -> Int {
        switch (i.statusCategory ?? "").lowercased() {
        case "done", "complete", "green": return 2
        case "indeterminate", "in progress", "in_progress", "yellow": return 1
        default: return 0
        }
    }

    public static func compute(issues: [JiraIssue], sprint: JiraSprint?, entered: [String: Date],
                               dev: [String: JiraDevInfo], snapshots: [String: JiraSnapshotStore.Day],
                               staleDays: Int = 3, now: Date = Date()) -> JiraSprintHealth {
        var h = JiraSprintHealth()
        let cal = Calendar.current
        func days(_ from: Date) -> Int {
            cal.dateComponents([.day], from: cal.startOfDay(for: from), to: cal.startOfDay(for: now)).day ?? 0
        }
        func warn(_ i: JiraIssue, _ text: String) { h.warnings[i.key, default: []].append(text) }

        // Earliest snapshot taken during the sprint (if taken before today): issues missing from it came later.
        var baseline: JiraSnapshotStore.Day?
        if let start = sprint?.start {
            let startDay = JiraSnapshotStore.dayString(start)
            let today = JiraSnapshotStore.dayString(now)
            if let d = snapshots.keys.filter({ $0 >= startDay && $0 < today }).min() { baseline = snapshots[d] }
        }

        var loads: [String: Load] = [:]
        for i in issues {
            let cat = category(i)
            if let p = i.assignee {
                var l = loads[p] ?? Load(person: p)
                switch cat { case 2: l.done += 1; case 1: l.inProgress += 1; default: l.todo += 1 }
                loads[p] = l
            }
            if cat == 1, let e = entered[i.key] {
                let d = days(e)
                h.daysInStatus[i.key] = d
                if d >= staleDays {
                    h.stuck.append(Flag(issue: i, text: "\(d) days in \(i.status ?? "this status")"))
                    warn(i, "\(d) days in \(i.status ?? "this status")")
                }
            }
            if cat == 1 && i.assignee == nil { warn(i, "In progress with no assignee") }
            if let dv = dev[i.key] {
                var text: String?
                if cat == 1, !dv.hasAnything, (h.daysInStatus[i.key] ?? 1) >= 1 {
                    text = "In progress, no branch, commit or PR yet"
                } else if cat != 2, dv.mergedPRs > 0, dv.openPRs == 0 {
                    text = "PR merged, issue not done"
                } else if cat == 2, dv.openPRs > 0 {
                    text = "Done, but \(dv.openPRs) PR\(dv.openPRs == 1 ? "" : "s") still open"
                }
                if let text {
                    h.mismatches.append(Flag(issue: i, text: text))
                    warn(i, text)
                }
            }
            var late = false
            if let start = sprint?.start, let c = i.created, c > start { late = true }
            if let baseline, baseline[i.key] == nil { late = true }
            if late {
                h.addedLate.append(i)
                warn(i, "Added after the sprint started")
            }
        }
        h.stuck.sort { (h.daysInStatus[$0.issue.key] ?? 0) > (h.daysInStatus[$1.issue.key] ?? 0) }
        h.workload = loads.values.sorted { ($0.inProgress, $0.todo) > ($1.inProgress, $1.todo) }
        return h
    }
}

/// Issues left per day of the sprint (issue count, not story points), for the burndown chart.
public enum JiraBurndown {
    public struct Point: Equatable, Sendable {
        public var day: Date
        public var remaining: Double
    }

    /// Story points when any issue has them, else 1 per issue.
    public static func usesPoints(_ issues: [JiraIssue]) -> Bool { issues.contains { $0.points != nil } }

    public static func weight(_ i: JiraIssue, points: Bool) -> Double { points ? (i.points ?? 0) : 1 }

    /// One point per day from the sprint's start to today (or its end). An issue counts as done from the day
    /// it was resolved; a done issue without a resolution date counts from its last update.
    public static func points(issues: [JiraIssue], start: Date, end: Date, now: Date = Date(), byPoints: Bool = false) -> [Point] {
        let cal = Calendar.current
        let first = cal.startOfDay(for: start)
        let last = cal.startOfDay(for: min(now, end))
        guard first <= last else { return [] }
        let total = issues.reduce(0) { $0 + weight($1, points: byPoints) }
        let doneAt: [(Date, Double)] = issues.compactMap { i in
            let w = weight(i, points: byPoints)
            if let r = i.resolved { return (r, w) }
            return JiraSprintHealth.category(i) == 2 ? (i.updated ?? now, w) : nil
        }
        var out: [Point] = []
        var day = first
        while day <= last {
            guard let next = cal.date(byAdding: .day, value: 1, to: day) else { break }
            let done = doneAt.filter { $0.0 < next }.reduce(0) { $0 + $1.1 }
            out.append(Point(day: day, remaining: total - done))
            day = next
        }
        return out
    }
}
