import AppKit
import DrakkarCore
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation

/// Merge keeps work that is not its own.
///
/// Main's changes an earlier merge set aside in the stash and never put back are told once the project
/// opens, with the command that brings them back. Rebase and merge of a workspace merges nothing while its
/// claude works and while it holds uncommitted changes: Merge into stays open, a notice says why, main and
/// the workspace stay as they were and nothing goes to the stash.
enum MergeSafetyScenario {
    static let file = "work.txt"
    static let draft = "agent's draft\n"

    static let scenario = Scenario(
        block: .review,
        covers: ScenarioPaths(
            "Sources/DrakkarState/Review/ReviewStore+Finish.swift",
            "Sources/DrakkarState/Review/MergeTarget.swift",
            "Sources/DrakkarState/Review/ReviewStore.swift",
            "Sources/DrakkarServices/Git/CLIGitClient+Merge.swift",
            "Sources/DrakkarServices/Git/GitClient.swift",
            "Sources/DrakkarServices/Git/GitClientTypes.swift",
            "Sources/DrakkarUI/Review/ReviewDialogs.swift",
            "Sources/DrakkarUI/Review/ReviewCoordinator.swift",
            "Sources/DrakkarUI/Components/NoticeView.swift",
            "Sources/Drakkar/Debug/Scenarios/MergeToolScenario.swift",
        ).adding(Scenarios.tabs, Scenarios.newWorkspace),
        summary:
            "A stash a merge left in shop is told on open: Uncommitted changes kept in stash, git stash pop "
            + "--index; Rebase and merge while the workspace's claude works and while it has uncommitted changes: "
            + "Nothing merged with why, Merge into still open, main untouched, the edit kept, the stash empty"
    ) { s in
        let (repo, stash) = try await s.prepare("Make shop whose main has changes a merge left in the stash") {
            let repo = try await s.disk.makeGitRepository("shop")
            try s.disk.write("main's draft\n", to: "notes.txt", in: repo)
            _ = try await s.disk.git(["add", "notes.txt"], in: repo)
            _ = try await s.disk.git(
                ["stash", "push", "--quiet", "--message", "Drakkar: before merging feature/form"],
                in: repo
            )
            let stash = try await s.disk.git(["rev-parse", "--short=7", "refs/stash"], in: repo)
            return (repo, stash.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        let window = try await openTellingStash(repo, stash: stash, s: s)
        let project = try s.ui.project(at: repo)

        try await s.prepare("The user brings main's changes back with git stash pop --index and commits them") {
            _ = try await s.disk.git(["stash", "pop", "--index", "--quiet", "stash@{0}"], in: repo)
            _ = try await s.disk.git(["commit", "-q", "-m", "Add notes"], in: repo)
        }
        let (workspace, pane) = try await MergeToolScenario.claudeInNewWorkspace(
            window: window,
            project: project,
            s: s
        )
        let main = try await s.prepare("claude commits \(file) in \(workspace.name); main moves on") {
            try await s.disk.commit("Add the work", writing: [file: "work\n"], in: workspace.path)
            try await s.disk.commit("Main moves on", writing: ["main.txt": "main\n"], in: repo)
            return try await s.disk.hash(in: repo)
        }
        try await s.prepare("The user gives claude a task (UserPromptSubmit)") {
            s.app.store.handle(
                ClaudeHookEvent(name: .userPromptSubmit, sessionID: pane.sessionID ?? "work", agentID: pane.agentID)
            )
        }

        try await s.step("Press ⌘3 (Review of the workspace)", within: .seconds(30)) {
            try s.user.press("3", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.mode, .review, "the mode")
            // On once Review has read the commit the workspace is ahead with.
            let merge = try s.ui.button("Merge into main…", in: window)
            try s.check(merge.isEnabled, "Merge into main… enabled", got: "disabled")
        }
        let working = "Its agent is working — a rebase rewrites the branch under it. Try again when it stops."
        try await rebaseRefused(working, repo: repo, main: main, window: window, s: s)

        try await s.prepare("claude ends its turn (Stop) and leaves an edit of \(file) uncommitted") {
            s.app.store.handle(ClaudeHookEvent(name: .stop, sessionID: pane.sessionID ?? "work", agentID: pane.agentID))
            try s.disk.write(draft, to: file, in: workspace.path)
        }
        try await s.step("Look at the workspace: its claude idle, \(file) changed", within: .seconds(30)) {
        } expect: {
            try s.check(!pane.displayStatus.isBusy, "claude idle", got: "\(pane.displayStatus)")
            try s.check((workspace.uncommittedCount ?? 0) > 0, "an uncommitted change", got: "none yet")
        }
        let uncommitted = "Workspace has uncommitted changes — commit them first to rebase."
        try await rebaseRefused(uncommitted, repo: repo, main: main, window: window, s: s)
        try await s.step("Look at \(file) and the stash") {
        } expect: {
            try ScenarioCheckFailure.requireEqual(try s.disk.read(file, in: workspace.path), draft, "the edit")
            try ScenarioCheckFailure.requireEqual(try await s.disk.git(["stash", "list"], in: repo), "", "the stash")
        }
    }

    /// Opens `repo` as Finder hands it over; the notice tells the stash a merge left.
    private static func openTellingStash(_ repo: URL, stash: String, s: ScenarioContext) async throws -> NSWindow {
        let title = "Uncommitted changes kept in stash \(stash)"
        let detail =
            "A merge of feature/form set them aside and did not put them back. "
            + "Bring them back with git stash pop --index stash@{0}."
        var opened: NSWindow?
        var seen: (title: Bool, detail: Bool) = (false, false)
        try await s.step("Open shop as Finder hands a folder over: the stash is told", within: .seconds(30)) {
            s.user.openFromFinder(repo)
        } expect: {
            let project = try s.ui.project(at: repo)
            try s.check(project.main.branch != nil, "the branch of the main checkout read", got: "not yet")
            let window = try s.ui.projectWindow(of: repo)
            // A notice goes after a while: what was seen counts.
            if !s.ui.labels(title, in: window).isEmpty { seen.title = true }
            if !s.ui.labels(detail, in: window).isEmpty { seen.detail = true }
            try s.check(seen.title, "the notice “\(title)”", got: s.ui.summary(of: window))
            try s.check(seen.detail, "its detail “\(detail)”", got: s.ui.summary(of: window))
            opened = window
        }
        let window = try s.found(opened, "the project window")
        await s.shot("stash-told", of: window)
        return window
    }

    /// Merge into main…, Rebase, Rebase and merge: nothing merged, `reason` in the notice, the dialog still
    /// open without a refusal, and main at `main`.
    private static func rebaseRefused(
        _ reason: String,
        repo: URL,
        main: String,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        try await s.step("Click Merge into main…") {
            try s.user.press(try s.ui.button("Merge into main…", in: window))
        } expect: {
            let dialog = try s.ui.requireDialog("Merge into", in: window)
            _ = try s.ui.button("Rebase", in: window, inside: dialog)
        }
        try await s.step("Click Rebase") {
            let dialog = try s.ui.requireDialog("Merge into", in: window)
            try s.user.press(try s.ui.button("Rebase", in: window, inside: dialog))
        } expect: {
            let dialog = try s.ui.requireDialog("Merge into", in: window)
            let run = try s.ui.button("Rebase and merge", in: window, inside: dialog)
            try s.check(run.isEnabled, "Rebase and merge enabled", got: "disabled")
        }
        var seen: (title: Bool, detail: Bool) = (false, false)
        try await s.step("Click Rebase and merge: nothing merged", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog("Merge into", in: window)
            try s.user.press(try s.ui.button("Rebase and merge", in: window, inside: dialog))
        } expect: {
            // A notice goes after a while: what was seen counts.
            if !s.ui.labels("Nothing merged", in: window).isEmpty { seen.title = true }
            if !s.ui.labels(reason, in: window).isEmpty { seen.detail = true }
            try s.check(seen.title, "the notice “Nothing merged”", got: s.ui.summary(of: window))
            try s.check(seen.detail, "its detail “\(reason)”", got: s.ui.summary(of: window))
            let dialog = try s.ui.requireDialog("Merge into", in: window)
            // The refusal is the notice's alone: the dialog keeps every way open.
            try s.check(
                (try? s.ui.label(reason, in: window, inside: dialog)) == nil,
                "no refusal in the dialog",
                got: "shown"
            )
            try ScenarioCheckFailure.requireEqual(try await s.disk.hash(in: repo), main, "main's HEAD")
            try s.check(!s.disk.exists(repo.appending(path: file)), "no \(file) in main", got: "merged")
        }
        await s.shot("rebase-refused", of: window)
        try await s.step("Click Cancel") {
            let dialog = try s.ui.requireDialog("Merge into", in: window)
            try s.user.press(try s.ui.button("Cancel", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog("Merge into", in: window) == nil, "Merge into closed", got: "still open")
        }
    }
}
