import Foundation

/// Messages about incidents: what the app sends to the orchestrator (Investigate, Fix it, Post RCA…) and the
/// instructions it adds to the prompt of a thread started for an incident. In English like every prompt.
public enum IncidentPrompts {
    /// Jira "Investigate": open (or continue) the incident and start the investigating threads.
    /// `ticket`: the issue as `JiraPrompts.issueContext` writes it.
    /// Project Settings "Code of other systems" (free text, e.g. "SCT: ~/code/sct"), as a prompt paragraph.
    public static func otherCode(_ text: String) -> String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else {
            return "Code of other systems: none set. If the evidence points into code that is not in the project folder (e.g. the partner system), ask the user (through the orchestrator) for a local path or a repository URL to clone instead of guessing how it behaves."
        }
        return "Code of other systems (read it, and its git log, when the evidence points there; a repository URL is cloned (git clone --depth 200) into ~/.claudeteam/repos/<name> when first needed, or pulled if already there; a line may also be a folder holding many repositories or an organization/group URL, one repository per service: pick the one named like the service in the logs (e.g. sct-sourcing-service), listing the folder or the organization's repositories to find it; ask the user for a path or a repository URL if one you need is missing):\n\(t)"
    }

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
        - The user may add clues (query results, logs another team sent): incident_read shows them under clues.
        - Check recent code changes on every side involved (git log of the relevant files and repos) before concluding.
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

    public static func postRCA(_ i: Incident) -> String {
        """
        [incident id=\(i.id)\(i.jiraKey.map { " jira=\($0)" } ?? "")]
        Write a short root cause analysis of this incident in English (the team reads it) (what happened, impact, root cause with the \
        key evidence, fix or next steps, what is still unknown) and add it as a comment on Jira \(i.jiraKey ?? "the ticket") \
        with jira_write (jira_add_comment). I am asking for this Jira change. Show me the comment you posted.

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
        for m in i.data.missing { lines.append("Missing logs: \(m.source)" + (m.why.map { " (\($0))" } ?? "")) }
        if !i.data.classification.isEmpty {
            lines.append("Labels: " + i.data.classification.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ", "))
        }
        if let n = i.data.notePath { lines.append("Firefighter note: \(n)") }
        for c in i.data.clues { lines.append("Clue from the user: \(c.kind.rawValue)" + (c.title.map { " \($0)" } ?? "") + " (incident_read has the text)") }
        return lines.joined(separator: "\n")
    }
}
