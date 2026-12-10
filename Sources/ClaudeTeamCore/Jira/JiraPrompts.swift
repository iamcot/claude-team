import Foundation

/// Messages the Jira tab sends to the orchestrator (in English, like every prompt of the app). They carry the
/// data the app already has, so Claude does not need to look it up, and say that Jira must not be changed.
public enum JiraPrompts {
    static let readOnlyNote = "Do not change anything in Jira (no transitions, comments, edits or links) unless I ask for it explicitly; when I do, use the jira_write tool."

    /// Issue keys in a text (`SDFENG-6167`), for linking threads to issues by their title.
    public static func issueKeys(in text: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: #"\b[A-Z][A-Z0-9_]+-\d+\b"#) else { return [] }
        return re.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
            Range($0.range, in: text).map { String(text[$0]) }
        }
    }

    public static func issueContext(_ i: JiraIssue, detail: JiraIssueDetail?) -> String {
        var lines = ["Jira issue \(i.key): \(i.summary)"]
        var facts: [String] = []
        if let t = i.type { facts.append("type \(t)") }
        if let s = i.status { facts.append("status \(s)") }
        if let p = i.priority { facts.append("priority \(p)") }
        if let a = i.assignee { facts.append("assignee \(a)") }
        if let p = i.points { facts.append("\(p.formatted()) story points") }
        if let d = i.due { facts.append("due \(d)") }
        if !facts.isEmpty { lines.append(facts.joined(separator: ", ")) }
        if let u = i.url { lines.append("Link: \(u.absoluteString)") }
        if let d = detail {
            if !d.labels.isEmpty { lines.append("Labels: \(d.labels.joined(separator: ", "))") }
            if !d.components.isEmpty { lines.append("Components: \(d.components.joined(separator: ", "))") }
            if let desc = d.description, !desc.isEmpty {
                lines.append("\nDescription:\n" + String(JiraMarkdown.clean(desc).prefix(8000)))
            }
            if !d.related.isEmpty {
                lines.append("\nRelated: " + d.related.prefix(20).map { "\($0.relation) \($0.issue.key) (\($0.issue.summary))" }
                    .joined(separator: "; "))
            }
            let comments = d.comments.suffix(8)
            if !comments.isEmpty {
                lines.append("\nLatest comments:")
                for c in comments {
                    lines.append("- \(c.author ?? "Someone"): " + String(JiraMarkdown.clean(c.body).prefix(1500)))
                }
            }
        }
        return lines.joined(separator: "\n")
    }

    public static func workOn(_ i: JiraIssue, detail: JiraIssueDetail?) -> String {
        """
        Please start a thread to work on this Jira issue. Begin the thread's title with the issue key \(i.key) so the \
        app can link the thread to the issue. Give the thread the details below. The thread can read more with the \
        app's jira_read tool if needed. \(readOnlyNote)

        \(issueContext(i, detail: detail))
        """
    }

    public static func ask(_ question: String, about i: JiraIssue, detail: JiraIssueDetail?) -> String {
        """
        \(question)

        Answer from the Jira issue below (read more with the app's jira_read tool if needed). \(readOnlyNote)

        \(issueContext(i, detail: detail))
        """
    }

    /// The active sprint as the board shows it: header, people, warnings, changes, and one line per issue.
    public static func sprintContext(sprint: JiraSprint?, issues: [JiraIssue], health: JiraSprintHealth?,
                                     changes: JiraSprintChanges?, teamFilter: String, byPoints: Bool,
                                     me: String?, now: Date = Date()) -> String {
        var l: [String] = []
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd"
        if let s = sprint {
            var h = "Sprint: \(s.name)"
            if let a = s.start, let b = s.end { h += " (\(df.string(from: a)) to \(df.string(from: b)))" }
            l.append(h)
            if let g = s.goal { l.append("Goal: \(g)") }
        }
        l.append("Today: \(df.string(from: now))" + (me.map { ". I am \($0)." } ?? ""))
        if !teamFilter.isEmpty { l.append("Only issues matching: \(teamFilter)") }
        let w = { (i: JiraIssue) in JiraBurndown.weight(i, points: byPoints) }
        let total = issues.reduce(0) { $0 + w($1) }
        let done = issues.filter { JiraSprintHealth.category($0) == 2 }.reduce(0) { $0 + w($1) }
        l.append("Progress: \(done.formatted()) of \(total.formatted()) \(byPoints ? "story points" : "issues") done.")
        if let h = health {
            if !h.workload.isEmpty {
                l.append("\nWorkload (to do / in progress / done):")
                for p in h.workload { l.append("- \(p.person): \(p.todo) / \(p.inProgress) / \(p.done)") }
            }
            let flags = h.stuck + h.mismatches
            if !flags.isEmpty {
                l.append("\nWarnings:")
                for f in flags.prefix(40) { l.append("- \(f.issue.key): \(f.text)") }
            }
            if !h.addedLate.isEmpty { l.append("Added after the sprint started: " + h.addedLate.map(\.key).joined(separator: ", ")) }
        }
        if let c = changes, let since = c.since, !c.isEmpty {
            l.append("\nChanges since \(since):")
            for m in c.moved.prefix(40) { l.append("- \(m.issue.key) moved \(m.from ?? "?") → \(m.to ?? "?")") }
            for i in c.added.prefix(20) { l.append("- \(i.key) added to the sprint") }
            for r in c.removed.prefix(20) { l.append("- \(r.key) removed from the sprint") }
            for m in c.reassigned.prefix(20) { l.append("- \(m.issue.key) reassigned \(m.from ?? "nobody") → \(m.to ?? "nobody")") }
        }
        l.append("\nIssues (key | status | assignee | points | days in status | summary):")
        for i in issues.prefix(200) {
            let days = health?.daysInStatus[i.key].map(String.init) ?? "-"
            l.append("- \(i.key) | \(i.status ?? "?") | \(i.assignee ?? "unassigned") | \(i.points.map { $0.formatted() } ?? "-") | \(days) | \(i.summary)")
        }
        return l.joined(separator: "\n")
    }

    public static func askSprint(_ question: String, context: String) -> String {
        """
        \(question)

        Answer from the sprint data below, which the ClaudeTeam app read from Jira just now (use the app's jira_read tool \
        only if you need more). \(readOnlyNote)

        \(context)
        """
    }

    /// Ready-made questions for the sprint (shown as buttons).
    public static let sprintQuestions = [
        "Write my standup update for today.",
        "Summarize the risks in this sprint.",
        "What might not be finished by the end of the sprint, and why?",
        "Who might need help, and with what?",
    ]

    public static let issueQuestions = [
        "Explain this issue in simple words: what is asked and what is the expected result?",
        "What is unclear or missing in this issue? List the questions to ask.",
        "Suggest a plan to implement this issue.",
    ]
}
