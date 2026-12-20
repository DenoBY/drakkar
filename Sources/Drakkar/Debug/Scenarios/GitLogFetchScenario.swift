#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

/// Fetch and refresh at the right end of the Git log's bar: with background fetch off, a commit pushed to origin
/// from elsewhere shows in the log after a click; a push of a branch not checked out moves its `origin/` label
/// with no click; with origin gone, the click tells `Fetch failed` with git's reason for it.
enum GitLogFetchScenario {
    static let theirs = "Print the receipt as a PDF"
    static let shipped = "Ship the receipt"

    static let scenario = Scenario(
        block: .git,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Git/FetchRefreshButton.swift",
            "Sources/DrakkarUI/Git/GitLogPanel.swift",
            "Sources/DrakkarState/Git/GitLogPanelState.swift",
            "Sources/DrakkarUI/Git/GitLogFilterBar.swift",
            "Sources/DrakkarState/Git/GitLogStore+Fetch.swift",
            "Sources/DrakkarModel/Git/GitParser+Fetch.swift",
            "Sources/DrakkarServices/Git/RepositoryFetcher.swift",
            "Sources/DrakkarUI/Notices/NoticePresenter+Outcomes.swift",
            "Sources/DrakkarState/Project/Watch/GitRefreshScope.swift",
            "Sources/DrakkarState/Git/GitLogStore+Projects.swift",
        ).adding(Scenarios.hostGit),
        summary:
            "Git log Fetch and refresh: with background fetch off, a click brings a commit pushed to origin from "
            + "elsewhere into the log, telling nothing; a push of main while on feature moves origin/main with no "
            + "click; with origin gone, a click tells Fetch failed with the remote and git's reason"
    ) { s in
        let (repo, clone, remote) = try await s.prepare(
            "Turn background fetch off; make shop with origin on feature, \(shipped) on main not pushed, and a clone "
                + "of origin that pushes \(theirs)"
        ) {
            var settings = s.app.store.settings
            settings.fetchIntervalMinutes = 0
            await s.app.store.appSettings.save(settings)
            let repo = try await s.disk.makeGitRepository("shop")
            let remote = s.root.url.appending(path: "repos/shop.git", directoryHint: .isDirectory)
            let remotePath = remote.path(percentEncoded: false)
            _ = try await s.disk.git(["init", "-q", "--bare", "--initial-branch=main", remotePath], in: repo)
            _ = try await s.disk.git(["remote", "add", "origin", remotePath], in: repo)
            _ = try await s.disk.git(["push", "-q", "--set-upstream", "origin", "main"], in: repo)
            let clone = s.root.url.appending(path: "repos/shop-elsewhere", directoryHint: .isDirectory)
            _ = try await s.disk.git(["clone", "-q", remotePath, clone.path(percentEncoded: false)], in: repo)
            _ = try await s.disk.git(["config", "user.name", "Ann Lee"], in: clone)
            _ = try await s.disk.git(["config", "user.email", "ann@drakkar.dev"], in: clone)
            _ = try await s.disk.git(["checkout", "-q", "-b", "feature"], in: repo)
            _ = try await s.disk.git(["push", "-q", "--set-upstream", "origin", "feature"], in: repo)
            // A commit on main without a checkout, as another worktree would make it.
            let tree = try await s.disk.git(["rev-parse", "main^{tree}"], in: repo)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let commit = try await s.disk.git(["commit-tree", "-p", "main", "-m", shipped, tree], in: repo)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            _ = try await s.disk.git(["update-ref", "refs/heads/main", commit], in: repo)
            return (repo, clone, remote)
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)

        try await s.step("Press ⌘9 (Git Log)") {
            try s.user.press("9", .command, in: window)
        } expect: {
            try s.check(project.viewState.isGitLogOpen, "the Git log open", got: "closed")
            let button = try fetchButton(in: window, s: s)
            try UIProbe.requireWhole(button, "Fetch and refresh")
            let tip = button.toolTip ?? "none"
            try s.check(tip == "Fetch and refresh", "the tooltip Fetch and refresh", got: tip)
        }

        try await pushOfAnotherBranch(repo: repo, project: project, window: window, s: s)

        try await s.prepare("Elsewhere, pull and push \(theirs) to origin") {
            _ = try await s.disk.git(["pull", "-q", "--ff-only"], in: clone)
            try await s.disk.commit(theirs, writing: ["receipt.txt": "PDF\n"], in: clone)
            _ = try await s.disk.git(["push", "-q", "origin", "main"], in: clone)
        }

        try await s.step("Wait: the log does not have \(theirs) yet") {
        } expect: {
            let rows = try commits(in: window, s: s)
            try s.check(!rows.isEmpty && !rows.contains { $0.name == theirs }, "the log without it", got: names(rows))
        }

        try await s.step("Click Fetch and refresh") {
            try s.user.press(try fetchButton(in: window, s: s))
        } expect: {
            let rows = try commits(in: window, s: s)
            try s.check(rows.first?.name == theirs, "\(theirs) at the top of the log", got: names(rows))
            let button = try fetchButton(in: window, s: s)
            try s.check(button.isEnabled, "the button idle again", got: "still fetching")
            try s.check(!s.noticeTells("Fetch failed", in: window), "no notice", got: "Fetch failed")
        }
        await s.shot("fetched", of: window)

        let gone = remote.deletingLastPathComponent().appending(path: "gone.git").path(percentEncoded: false)
        try await s.prepare("Point origin at a folder that is not there") {
            _ = try await s.disk.git(["remote", "set-url", "origin", gone], in: repo)
        }

        try await s.step("Click Fetch and refresh") {
            try s.user.press(try fetchButton(in: window, s: s))
        } expect: {
            let line = "Couldn’t fetch origin: '\(gone)' does not appear to be a git repository"
            _ = try s.notice("Fetch failed", saying: line, in: window)
            let button = try fetchButton(in: window, s: s)
            try s.check(button.isEnabled, "the button idle again", got: "still fetching")
        }
        await s.shot("fetch-failed", of: window)
    }

    /// On `feature`, a commit on main pushed from a terminal moves the `origin/main` label by itself: the log reads
    /// its refs again though the title's counts, which are feature's, stay.
    private static func pushOfAnotherBranch(
        repo: URL,
        project: ProjectStore,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        try await s.step("Wait: the log reads feature with \(shipped) on main") {
        } expect: {
            let rows = try commits(in: window, s: s)
            try s.check(rows.contains { $0.name == shipped }, "\(shipped) in the log", got: names(rows))
        }

        try await s.step("Click \(shipped) in the log") {
            try s.user.press(try s.ui.drawnRow(shipped, inListLabeled: "Commits", in: window))
        } expect: {
            let line = try branchesLine(in: window, s: s)
            try s.check(line.contains("main") && !line.contains("origin/main"), "only main holds it", got: line)
        }

        try await s.prepare("In a terminal, git push origin main") {
            _ = try await s.disk.git(["push", "-q", "origin", "main"], in: repo)
        }

        try await s.step("Wait: origin/main moves to \(shipped) with no click") {
        } expect: {
            let line = try branchesLine(in: window, s: s)
            try s.check(line.contains("origin/main"), "origin/main on \(shipped)", got: line)
            let counts = "↑\(project.gitState.ahead) ↓\(project.gitState.behind)"
            try s.check(
                project.gitState.ahead == 0 && project.gitState.behind == 0,
                "feature's counts unchanged, ↑0 ↓0",
                got: counts
            )
        }
        await s.shot("pushed-elsewhere", of: window)
    }

    /// The `In N branches: …` line of the selected commit's details.
    private static func branchesLine(in window: NSWindow, s: ScenarioContext) throws -> String {
        try s.found(
            s.ui.views(in: window).lazy.filter { $0.accessibilityRole() == .staticText }
                .compactMap { $0.accessibilityValue() as? String }.first { $0.hasPrefix("In ") },
            "the commit's branches line"
        )
    }

    /// The button of Fetch and refresh in the Git log's bar.
    private static func fetchButton(in window: NSWindow, s: ScenarioContext) throws -> ChromeButton {
        try s.found(
            s.ui.views(in: window).lazy.compactMap { $0 as? ChromeButton }
                .first { $0.accessibilityLabel() == "Fetch and refresh" },
            "the Fetch and refresh button"
        )
    }

    private static func commits(in window: NSWindow, s: ScenarioContext) throws -> [AccessibleElement] {
        try s.found(s.ui.drawnRows(inListLabeled: "Commits", in: window), "the log's commits")
    }

    private static func names(_ rows: [AccessibleElement]) -> String {
        rows.map(\.name).joined(separator: ", ")
    }
}
#endif
