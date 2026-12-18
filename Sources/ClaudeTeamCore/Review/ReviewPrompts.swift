import Foundation

/// Messages the app sends to the hidden review thread of a work thread.
public enum ReviewPrompts {
    /// How to see the changes: a worktree compares with its base branch, the project folder with HEAD.
    static func diffHint(cwd: String, base: String?, files: [String]) -> String {
        let list = files.isEmpty ? "(the app could not tell which files: use git status)" : files.map { "- \($0)" }.joined(separator: "\n")
        let how: String
        if let base {
            how = "See the changes with `git diff \(base)...HEAD` and `git diff` plus `git status` in \(cwd) "
                + "(the thread's branch, compared with \(base); its changes are usually uncommitted)."
        } else {
            how = "See the changes with `git diff HEAD -- <file>` and `git status` in \(cwd); new files are untracked, "
                + "read them whole. Other uncommitted changes in the folder may be the user's own: review only the files below."
        }
        return how + "\nFiles the thread changed:\n" + list
    }

    static func criteriaBlock(_ lenses: [ReviewLens], criteria: (ReviewLens) -> String) -> String {
        lenses.map { lens in
            "<criteria lens=\"\(lens.rawValue)\">\n" + criteria(lens).trimmingCharacters(in: .whitespacesAndNewlines)
                + "\n</criteria>"
        }.joined(separator: "\n\n")
    }

    static func rules(language: String?) -> String {
        let lang = language.map { "in \($0) (the user's language)" } ?? "in the user's language (English if you cannot tell)"
        return """
        Rules:
        - Your only job is to find real problems in these changes, not to confirm them and not to redo the work. \
        Check each criterion that applies to this diff; skip the ones that do not apply.
        - A finding is broken only with proof: the exact input or situation and what goes wrong, with file and line; \
        better, a failing test (its code in proof) or a command you ran and what it printed. Without proof ("might", \
        "could") it is open, not broken. A criterion you checked and that is fine is holds.
        - Performance: count, do not time. Run or reason about the code at two data sizes and compare how many \
        queries, remote calls, rows read and so on each needs; flag what grows faster than the data, and what should \
        be zero but is not (for example a network call while a transaction is open).
        - Security: show the input that gets through (another tenant's id, an injection string, a call without the \
        permission check) or the secret or personal data that reaches a log or the client.
        - Usability (only when the lens is listed): if browser tools (mcp__chrome-devtools__) are available and the \
        screen can be opened, open it, try the empty, error, loading and long-text states, take screenshots and put \
        their absolute paths in evidence. If you cannot open it, review the code and say so in evidence.
        - You may read files and run commands (commands go to the user as approval cards). Do not edit project files: \
        put the test you would add in proof; the thread that wrote the code adds it.
        - Record your findings with the tool review_checks: the whole list each time (it replaces the earlier one), \
        at most 12, the most important first. Each check: lens (correctness, performance, security, usability), \
        claim (what was checked or what is wrong, one short line), verdict (holds, broken, open), evidence (the \
        deciding fact, one line), file (absolute path) and line when it is about code, proof (test code or command, \
        broken only). Write claim and evidence \(lang); keep code, names and proof as they are.
        - Call review_checks before you finish, even when everything holds. Your final message is one or two lines: \
        how many problems you found and the worst one.
        """
    }

    /// First message of the review thread (sent after its role block).
    public static func task(targetTitle: String, writerEngine: ThreadEngine, writerReport: String?, cwd: String,
                            base: String?, files: [String], lenses: [ReviewLens], language: String?,
                            criteria: (ReviewLens) -> String) -> String {
        var parts = [
            "[from app] Review the changes another session (\(writerEngine.displayName)) just made for the task "
                + "\"\(targetTitle)\". You are a different model on purpose: look for what it missed.",
            diffHint(cwd: cwd, base: base, files: files),
        ]
        if let r = writerReport?.trimmingCharacters(in: .whitespacesAndNewlines), !r.isEmpty {
            parts.append("Its report (a claim to check, not a fact):\n" + ThreadReview.oneLine(r, 1200))
        }
        parts.append("Review lenses for this diff, each with the user's criteria:\n\n" + criteriaBlock(lenses, criteria: criteria))
        parts.append(rules(language: language))
        return parts.joined(separator: "\n\n")
    }

    /// The writer changed the code again (it fixed findings or got a new task): review the new state.
    public static func again(targetTitle: String, writerReport: String?, cwd: String, base: String?, files: [String],
                             lenses: [ReviewLens], language: String?, criteria: (ReviewLens) -> String) -> String {
        var parts = [
            "[from app] The thread \"\(targetTitle)\" changed the code again. Review the current state: check whether "
                + "your earlier broken findings are fixed (holds now, with the evidence) and look at the new changes "
                + "with the same rules.",
            diffHint(cwd: cwd, base: base, files: files),
        ]
        if let r = writerReport?.trimmingCharacters(in: .whitespacesAndNewlines), !r.isEmpty {
            parts.append("Its report (a claim to check):\n" + ThreadReview.oneLine(r, 1200))
        }
        parts.append("Criteria (they may have changed):\n\n" + criteriaBlock(lenses, criteria: criteria))
        parts.append("Record the whole new list with review_checks before you finish, claim and evidence "
            + (language.map { "in \($0)." } ?? "in the user's language."))
        return parts.joined(separator: "\n\n")
    }
}
