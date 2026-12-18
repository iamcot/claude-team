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

    // MARK: - Checks in a copy of the project

    static func copyNote(_ cwd: String) -> String {
        "Your folder (\(cwd)) is a separate copy of the project made by the app; nothing you do here touches the real "
            + "code. Dependency folders (node_modules, venv…) are links to the project's own: do not install, update or "
            + "delete anything in them. Commands go to the user as approval cards unless they allowed them."
    }

    static func recordRule(language: String?) -> String {
        "Record the results with the tool review_checks, lens correctness, the whole list each time, at most 15, the "
            + "most important first: claim (one short line), verdict (holds, broken, open), evidence (one line), file "
            + "(absolute path in the real project: replace your copy's folder with \(placeholderRoot)) and line, proof. "
            + "Write claim and evidence " + (language.map { "in \($0)." } ?? "in the user's language.")
            + " Call review_checks before you finish, even when all is well. Your final message is one or two lines."
    }

    /// Stands for the real project folder in `recordRule`; replaced by the app in the prompt.
    static let placeholderRoot = "{PROJECT}"

    /// First (only) message of a mutation test run.
    public static func mutation(targetTitle: String, cwd: String, projectRoot: String, files: [String],
                                language: String?) -> String {
        let list = files.isEmpty ? "(see git status)" : files.map { "- \($0)" }.joined(separator: "\n")
        return [
            "[from app] Mutation test of the changes the thread \"\(targetTitle)\" made. The question: would the tests "
                + "notice if these changed lines were wrong?",
            copyNote(cwd) + " The thread's changes are applied in it, uncommitted: `git diff HEAD` and `git status` "
                + "show them. Changed code files (paths in the real project):\n" + list,
            """
            Steps:
            1. Find how this project runs its tests (package.json scripts, Makefile, pom.xml, README, CI files). Run \
            the tests that cover the changed files once; they must pass first. If tests cannot run (no test command, a \
            missing tool or service, they already fail), record one open check that says why and stop.
            2. Only in the changed lines, make small mutants one at a time: flip a comparison (< to <=, == to !=), \
            drop a condition or an else branch, move a boundary by one, return early or return empty/null, remove a \
            call with a side effect (save, send, commit, log of an audit), swap and/or, skip a loop's last item. At most \
            15, the ones most likely to matter first.
            3. For each mutant: make the edit, run the relevant tests, then undo it exactly and check with git diff \
            that the file is back to the thread's version before the next mutant.
            4. Tests still pass with the mutant = survived = broken: claim says what the mutant changed and that no \
            test failed; evidence: which tests ran; proof: the mutant as a small diff, then the test you would add to \
            catch it. A test failed = killed = holds, evidence names the test. Do not add tests to the project yourself.
            """,
            recordRule(language: language).replacingOccurrences(of: placeholderRoot, with: projectRoot),
        ].joined(separator: "\n\n")
    }

    /// Phase 1 of tests from the ticket: write tests without the implementation.
    public static func ticketTests(targetTitle: String, requirement: String?, jiraKeys: [String], cwd: String,
                                   language: String?) -> String {
        var parts = [
            "[from app] Write tests from the requirement only. Another session implemented the task \"\(targetTitle)\"; "
                + "you must not see its code, so your tests check what was asked, not what was built.",
            copyNote(cwd) + " It is the project from BEFORE that change: read any code here to learn how things are "
                + "called and how this project writes tests. Do not look for the new implementation anywhere else (no "
                + "other folders or worktrees, branches, stashes, or commits after this copy's HEAD).",
        ]
        if let r = requirement?.trimmingCharacters(in: .whitespacesAndNewlines), !r.isEmpty {
            parts.append("The task as it was given to that session (the requirement; ignore any hints about how to "
                + "implement it):\n<requirement>\n" + String(r.prefix(6000)) + "\n</requirement>")
        }
        if !jiraKeys.isEmpty {
            parts.append("Read the ticket" + (jiraKeys.count > 1 ? "s " : " ") + jiraKeys.joined(separator: ", ")
                + " with jira_read: the ticket is the requirement; where it and the text above differ, the ticket wins.")
        }
        let hasReq = !(requirement?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        if !hasReq && jiraKeys.isEmpty {
            parts.append("No requirement and no ticket key were found. Before writing anything, ask the user in this chat "
                + "for the Jira key or a short description of what was asked, and wait for the answer. Then read the ticket "
                + "with jira_read if they give a key.")
        }
        parts.append("""
            Write tests for each behaviour the requirement asks for, with its edge cases (empty and missing input, \
            boundaries, wrong or duplicate input, permissions and other tenants, time zones and dates, large input) \
            where they apply. One test per behaviour, named after it. Put them where this project keeps tests, in new \
            files whose names do not clash with existing ones (for example with .ticket. in the name). They will fail \
            now because the feature is not here; that is expected. Do not implement the feature and do not call \
            review_checks yet. End your turn with one line listing your test files: the app then adds the other \
            session's changes to your folder and asks you to run them.
            """)
        return parts.joined(separator: "\n\n")
    }

    /// Phase 2 of tests from the ticket: the changes are in, run the tests.
    public static func ticketRun(projectRoot: String, problems: [String], language: String?) -> String {
        var parts = ["[from app] The other session's changes are now in your folder (your tests were committed first)."]
        if !problems.isEmpty {
            parts.append("Adding them reported this; resolve conflict markers keeping both sides, and do not change "
                + "their implementation otherwise:\n" + problems.prefix(10).map { "- \($0)" }.joined(separator: "\n"))
        }
        parts.append("""
            Run your tests. Do not change the implementation. For each test: passes = holds. Fails = decide against \
            the requirement: the code does not do what it asks → broken (claim: the asked behaviour that is missing or \
            wrong; evidence: the failure message; file and line of the code; proof: your test's code). Your test \
            assumed something the requirement does not say → fix the test and run again, or record open with why. A \
            test that cannot run → open with why.
            """)
        parts.append(recordRule(language: language).replacingOccurrences(of: placeholderRoot, with: projectRoot))
        return parts.joined(separator: "\n\n")
    }
}
