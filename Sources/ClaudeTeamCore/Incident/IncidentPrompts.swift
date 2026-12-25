import Foundation

/// Messages about incidents: what the app sends to the orchestrator (Investigate, Fix it, Post RCA…) and the
/// instructions it adds to the prompt of a thread started for an incident. In English like every prompt.
public enum IncidentPrompts {
    /// Jira "Investigate": open (or continue) the incident and start the investigating threads.
    /// `ticket`: the issue as `JiraPrompts.issueContext` writes it.
    /// Project Settings "Code of other systems" (free text, e.g. "Billing: ~/code/billing"), as a prompt paragraph.
    public static func otherCode(_ text: String) -> String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else {
            return "Code of other systems: none set. If the evidence points into code that is not in the project folder (e.g. the partner system), ask the user (through the orchestrator) for a local path or a repository URL to clone instead of guessing how it behaves."
        }
        return "Code of other systems (read it, and its git log, when the evidence points there; a repository URL is cloned (git clone --depth 200) into ~/.claudeteam/repos/<name> when first needed, or pulled if already there; a line may also be a folder holding many repositories or an organization/group URL, one repository per service: pick the one named like the service in the logs (e.g. billing-invoice-service), listing the folder or the organization's repositories to find it; ask the user for a path or a repository URL if one you need is missing):\n\(t)"
    }

    /// Feature toggles and config changes as the key moments of an incident.
    static let toggleTask = """
    Feature toggles and config: a bug often starts the moment a toggle or config value was switched. (1) From the code \
    on the failing path, list the toggles and config keys that change its behaviour. (2) Find the landscape and product \
    config repositories among the code folders given (lines named landscape, product config or config; ask me for \
    their path or URL if there are none) and read their git history for those keys (git log -S'<key>' -p, git blame; \
    per landscape, tenant or solution file): when each was switched ON or OFF, in which commit, by whom, for which \
    landscape. (3) Put those times next to the first failure, the last good run and the deploys: a switch just before \
    the first failure, or a toggle that is OFF where the failing tenant runs, strengthens the guess; one whose time \
    does not fit rules it out. Say which in the guess note. (4) Record every relevant switch with incident_step \
    (toggle {name, value, previous, scope, repo, commit, author, at}), inserted where its time falls among the other \
    steps, and mention it in the chain.
    """

    public static func investigate(incidentId: String, jiraKey: String, ticket: String, continuing: Bool,
                                   otherCode: String = "", notesFolder: String = "") -> String {
        let notes = notesFolder.isEmpty ? "" : "- First, have the threads search the firefighter notes in \(notesFolder) "
            + "(past incidents: symptoms, error messages, log signatures, how they were confirmed) for one like this; "
            + "a match is the first guess to check.\n"
        let start = continuing
            ? "Continue the investigation of incident \(incidentId) (Jira \(jiraKey)); it was investigated before. Call incident_read first to see what was found, then pick up from there: message the earlier threads if they are still useful, or start new ones for what is still open."
            : "Investigate this production problem. The app opened incident \(incidentId) for Jira \(jiraKey) (Incident tab)."
        return """
        [incident id=\(incidentId) jira=\(jiraKey)]
        \(start)

        How to run it:
        \(notes)- From the ticket, work out what failed (the request, form, sync job or hook), when, and any ids (correlation id, \
        request id, customer or record id). Record what you know with incident_update (correlation_id, impact).
        - Think of the 2 or 3 most likely causes and record each with incident_hypothesis (labels 1, 2, 3; status testing). \
        Typical causes: a recent change on our side (code, mapping, config), a change on the partner system's side, bad \
        input data, a call or hook that never happened.
        - Start one research thread per guess with spawn_thread (model sonnet, incident_id \(incidentId), title starting \
        with \(jiraKey)), each told which guess to prove or rule out and which language to write the incident text in \
        (the user's language). The app adds the incident instructions to their prompts.
        - As reports come in, keep incident_update current: headline (one short sentence), root_cause, confidence, chain, and mark guesses ruled out. \
        When one guess holds, ask its thread to reproduce it with a test (that thread may need to write the test in its worktree), and set reproduced.
        - When the leading guess reaches about 80% and no one has challenged it yet (incident_read shows no checks), start \
        one more research thread (incident_id \(incidentId)) to challenge it: \(Self.challengeTask)
        - Ask at least one thread to follow the toggles: \(Self.toggleTask)
        - Tell me briefly what each thread is checking. \(JiraPrompts.readOnlyNote)
        - \(Self.otherCode(otherCode)) Pass these paths on to the threads.

        \(ticket)
        """
    }

    /// Added by the app to the prompt of a thread started with spawn_thread(incident_id:).
    public static func threadBrief(incidentId: String, otherCode: String = "") -> String {
        """

        [incident \(incidentId)] You are investigating this incident for the app's Incident tab. Record what you find with \
        the incident tools as you go (incident_id can be left out: you are linked to it); the user watches the tab, so \
        record each finding when you have it, not only at the end. Text in these tools is shown to the user: write it in \
        the language the orchestrator asked for.
        - incident_hypothesis: keep your guess's confidence, status and a one-line note current (ruled_out with the \
        deciding evidence, needs_data when only logs you cannot read would settle it).
        - incident_step: the path of the failed request or job, one step per hop (app, our API, partner system, workflow \
        engine, hook back…), with status ok / failed / skipped / not_found and, as attachments, the exact log lines \
        (from the log search skill or tools you have, e.g. Kibana) and the code involved (file relative to the project \
        folder, line, a few lines around it, the commit that changed it). For a hook or call that never happened, \
        record not_found and list where and how you searched. Mask personal data in log lines.
        - incident_update payload_diff: when a payload or synced record looks wrong, find the last good one of the same \
        kind in the logs and compare field by field (only differing fields, mark the ones that matter with key true).
        - incident_update missing: log sources you could not read (e.g. the partner system's logs), what they would \
        settle, and a ready request for their owners with the exact ids, times and endpoint. Write the request in \
        English (it goes to another team); "why" stays in the user's language.
        - Compare with a good request: for a step that failed (or a call or hook that went wrong), find a recent request \
        of the same kind that worked (same endpoint or job, same tenant if you can, close in time) and record compare on \
        that step: the log lines of both requests from the same services, each in time order (lines are the log lines \
        themselves), with a label for each and a one-line note. The app lines them up and marks the first line where \
        they part: read the code right at that point to see which value sent the failed request the other way.
        - started_at / ended_at on each step: time of its first and last log line (ISO 8601), for the timeline.
        - The user may add clues (query results, logs another team sent): incident_read shows them under clues.
        - Check recent code changes on every side involved (git log of the relevant files and repos) before concluding.
        - Feature toggles and config: \(Self.toggleTask)
        - \(Self.otherCode(otherCode))
        - Keep text short: a headline and short step titles; put the evidence in attachments (raw log lines, code with \
        start_line), not in long sentences.
        - Log attachments: lines are the log lines themselves, never your summary of them; always add raw (the original \
        log documents, every field, as the log search returned them) and ids (correlation_id, trace_id, request_id, \
        tenant): the user forwards them to other teams. Put your reading of the logs in the step's detail or note.
        Do not change anything in Jira.
        """
    }

    public static func fixIt(_ i: Incident) -> String {
        """
        [incident id=\(i.id)\(i.jiraKey.map { " jira=\($0)" } ?? "")]
        Fix the root cause of this incident: start a work thread (incident_id \(i.id)) that first writes a test that \
        reproduces the failure (it must fail before the fix), then fixes the code so the test passes, and leaves the \
        changes uncommitted for me. Update the incident when the test reproduces it (reproduced true).

        \(summary(i))
        """
    }

    /// What a challenging thread does (Challenge It, or the orchestrator once the leading guess is about 80% sure).
    static let challengeTask = "its only job is to try to break the current root cause, not to confirm it. "
        + "Look for: a good request that has the same supposed cause but worked (use compare on the failed step to find "
        + "the deciding difference); affected records or tenants the cause does not explain; times that do not fit (the "
        + "failure before the change, or long after it with no new trigger); another change in the same window that "
        + "explains it just as well. Record each check with incident_update checks (the whole list each time: claim, "
        + "verdict holds / broken / open, evidence; at most 5, in the user's language). If a check breaks it, lower "
        + "confidence and say why in root_cause; do not change the root cause on your own."

    /// "Challenge It": a thread tries to disprove the root cause before it is posted.
    public static func challenge(_ i: Incident) -> String {
        """
        [incident id=\(i.id)\(i.jiraKey.map { " jira=\($0)" } ?? "")]
        Challenge the root cause of this incident before I post it: start a research thread (incident_id \(i.id)); \
        \(challengeTask) Tell me in one line what it found.

        \(summary(i))
        """
    }

    /// "Compare with a Good Request" on a step: line its logs up with those of a request that worked.
    public static func compareLogs(_ i: Incident, step: IncidentStep) -> String {
        """
        [incident id=\(i.id)\(i.jiraKey.map { " jira=\($0)" } ?? "")]
        For step \(step.order) ("\(step.title)"), find a recent request of the same kind that worked (same endpoint or \
        job, same tenant if you can, close in time) and record compare on that step with incident_step order \
        \(step.order): good_label, good (its log lines in time order), bad_label, bad (the failed request's log lines \
        from the same services, in time order), note (where they part and what decided it, one line, in the user's \
        language). Lines are the log lines themselves; mask personal data. Then read the code where they part and \
        update the step's detail if it changes the story. Do it yourself or ask the thread that worked on this step; \
        tell me in one line what you found.
        """
    }

    public static func postRCA(_ i: Incident) -> String {
        """
        [incident id=\(i.id)\(i.jiraKey.map { " jira=\($0)" } ?? "")]
        Write a short root cause analysis of this incident in English (the team reads it) (what happened, impact, root cause with the \
        key evidence, fix or next steps, what is still unknown, including any check below that is still open or does not fit) and add it as a comment on Jira \(i.jiraKey ?? "the ticket") \
        with jira_write (jira_add_comment). I am asking for this Jira change. Show me the comment you posted.

        Format for Jira (its Markdown conversion turns some lines into huge headings): plain Markdown only. Put each \
        section label on its own line in bold (**Impact**, **Root cause (about 80% sure)**, **Key evidence**, **Fix / next \
        steps**, **Still unknown**), then short paragraphs separated by a blank line, and bullets with "- ". No # \
        headings, no Jira wiki markup of any kind (never write h1. h2. {code} {{ }} or [|] forms: the comment goes in as Markdown and a leftover h1. makes the whole paragraph a huge heading), no lines of --- or ===, no tables, no code fences (use `inline code` for names and paths), no HTML, \
        no line that starts with a number and a dot unless it is a real numbered list. Keep every paragraph under \
        four lines. After posting, read the comment back with jira_read; if any paragraph shows as a heading or the \
        layout is broken, fix it by editing that comment (the Jira write tool that updates a comment) and read it again.

        \(summary(i))
        """
    }

    public static func draftRequest(_ i: Incident, _ m: IncidentMissing) -> String {
        """
        [incident id=\(i.id)\(i.jiraKey.map { " jira=\($0)" } ?? "")]
        Draft a message I can send to the owners of \(m.source) asking for the logs we need for this incident: what we \
        need to see and why, with the exact ids, times and endpoint. Write it in English (it goes to another team), \
        ready to copy. Do not send it anywhere.\(m.request.map { "\n\nWhat the threads noted:\n\($0)" } ?? "")

        \(summary(i))
        """
    }

    /// The user added evidence by hand (Add Clue): check the guesses against it and pass it on.
    public static func newClue(_ i: Incident, _ c: IncidentClue) -> String {
        let head = [c.kind.label, c.title, c.source.map { "from \($0)" }].compactMap { $0 }.joined(separator: ", ")
        return """
        [incident id=\(i.id)\(i.jiraKey.map { " jira=\($0)" } ?? "")]
        I found a new clue for this incident (\(head)). Check the guesses against it: send it to the threads it \
        concerns with message_thread (or start one if none fits), and update the incident (steps, guesses, root cause, \
        missing logs: drop a missing source this clue now covers). If it is a key fact of the failure (for example the \
        other team confirms what happened on their side), put it on the path: incident_step with insert=true at the \
        right order, clue_id \(c.id), team (who gave it), a short label and the status it shows; otherwise leave it off \
        the path. Tell me briefly what it changes.

        Clue:
        \(c.text)

        \(summary(i))
        """
    }

    /// "Get Raw Logs": the log evidence of a step has no original documents; fetch them again.
    public static func rawLogs(_ i: Incident, step: IncidentStep) -> String {
        """
        [incident id=\(i.id)\(i.jiraKey.map { " jira=\($0)" } ?? "")]
        Step \(step.order) ("\(step.title)") has log evidence without the original log documents. Fetch them again with \
        the log search (same queries, index and time range) and update the step with incident_step order \(step.order): \
        attachments with lines (the log lines themselves), raw (each original log document, every field, as returned) \
        and ids (correlation_id, trace_id, request_id, tenant). Keep its code attachments. Mask personal data. Do it \
        yourself or ask the thread that found them; tell me in one line when it is done.
        """
    }

    /// "Close Out": classify for KPI tracking, write the firefighter note, and offer the Jira labels.
    public static func closeOut(_ i: Incident, scheme: IncidentScheme, notesFolder: String) -> String {
        let folder = notesFolder.isEmpty
            ? "Ask me which folder holds our firefighter notes (I can also set it in Project Settings) before writing it."
            : "Folder: \(notesFolder) (one Markdown file per incident, named <jira key>-<short slug>.md, plus an INDEX.md table: date, key, title, labels, one-line symptom, file link; add a row, keep the table sorted newest first)."
        let labels = scheme.isEmpty ? "No label scheme is set (Settings): skip the classification." : """
        Classify it for our KPI tracking with exactly one value per field from this scheme, and record it with \
        incident_update classification {field: value} and classification_note (why, one or two lines, in English: it goes to the team's KPI sheet):
        \(scheme.promptText)
        """
        return """
        [incident id=\(i.id)\(i.jiraKey.map { " jira=\($0)" } ?? "")]
        This incident is resolved. Close it out:
        1. \(labels)
        2. Write a firefighter note so the next on-call person solves a similar incident faster. Start a work thread \
        for it (incident_id \(i.id)) and give it the findings below. \(folder) The note, in English (it is shared with the team), with these \
        sections: Symptoms (what the user saw, exact error messages, log signatures to search for); Root cause; How to \
        confirm quickly (the log searches, queries and code to check, with the ids to replace); Fix or workaround; \
        Left behind (test, alert or better message that now catches it, or "none"); Labels. Mask personal data. The \
        thread records the file with incident_update note_path.
        3. Tell me the Jira labels you would add, but do not change Jira until I press "Apply labels".

        \(summary(i))
        """
    }

    /// "Apply labels": add the classification labels to the Jira ticket (the user pressed the button).
    public static func applyLabels(_ i: Incident, labels: [String]) -> String {
        """
        [incident id=\(i.id)\(i.jiraKey.map { " jira=\($0)" } ?? "")]
        Add these labels to Jira \(i.jiraKey ?? "the ticket") with jira_write (keep its existing labels, remove other \
        labels with the same field prefix that conflict): \(labels.joined(separator: ", ")). I am asking for this \
        Jira change. Tell me when it is done.
        """
    }

    /// The incident's findings in a few lines, for the prompts above.
    public static func summary(_ i: Incident) -> String {
        var lines = ["Incident: \(i.title)" + (i.jiraKey.map { " (Jira \($0))" } ?? "")]
        if let s = i.data.source { lines.append("Source: \(s)") }
        if let c = i.data.correlationId { lines.append("Correlation id: \(c)") }
        if let r = i.data.rootCause { lines.append("Root cause so far (\(i.data.confidence.map { "\($0)%" } ?? "?") sure): \(r)") }
        if !i.data.chain.isEmpty { lines.append("Chain: " + i.data.chain.map { "\($0.kind) \($0.text)" }.joined(separator: " → ")) }
        for s in i.data.steps {
            lines.append("Step \(s.order) [\(s.status.rawValue)] \(s.title)" + (s.result.map { " → \($0)" } ?? "")
                + (s.detail.map { ": \($0)" } ?? ""))
        }
        for h in i.data.hypotheses {
            lines.append("Guess \(h.label) [\(h.status.rawValue), \(h.confidence)%] \(h.title)" + (h.note.map { ": \($0)" } ?? ""))
        }
        if let d = i.data.payloadDiff, !d.fields.isEmpty {
            lines.append("Payload diff: " + d.fields.map { "\($0.field) \($0.good ?? "-") → \($0.bad ?? "-")" }.joined(separator: "; "))
        }
        for s in i.data.steps where s.compare?.note != nil {
            lines.append("Step \(s.order) vs a good request: \(s.compare?.note ?? "")")
        }
        for c in i.data.checks {
            lines.append("Check [\(c.verdict.rawValue)] \(c.claim)" + (c.evidence.map { ": \($0)" } ?? ""))
        }
        for m in i.data.missing { lines.append("Missing logs: \(m.source)" + (m.why.map { " (\($0))" } ?? "")) }
        if !i.data.classification.isEmpty {
            lines.append("Labels: " + i.data.classification.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ", "))
        }
        if let n = i.data.notePath { lines.append("Firefighter note: \(n)") }
        for c in i.data.clues { lines.append("Clue from the user: \(c.kind.rawValue)" + (c.title.map { " \($0)" } ?? "") + " (incident_read has the text)") }
        return lines.joined(separator: "\n")
    }
}
