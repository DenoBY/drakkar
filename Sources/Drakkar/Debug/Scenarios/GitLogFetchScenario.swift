#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

/// Fetch and refresh at the right end of the Git log's bar: with background fetch off, a commit pushed to origin
/// from elsewhere shows in the log after a click; with origin gone, the click tells `Fetch failed` with git's
/// reason for it.
enum GitLogFetchScenario {
    static let theirs = "Print the receipt as a PDF"

    static let scenario = Scenario(
        block: .git,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Git/FetchRefreshButton.swift",
            "Sources/DrakkarUI/Git/GitLogPanel.swift",
            "Sources/DrakkarState/Git/GitLogStore+Fetch.swift",
            "Sources/DrakkarModel/Git/GitParser+Fetch.swift",
            "Sources/DrakkarServices/Git/RepositoryFetcher.swift",
            "Sources/DrakkarUI/Notices/NoticePresenter+Outcomes.swift",
        ).adding(Scenarios.hostGit),
        summary:
            "Git log Fetch and refresh: with background fetch off, a click brings a commit pushed to origin from "
            + "elsewhere into the log, telling nothing; with origin gone, a click tells Fetch failed with the remote "
            + "and git's reason"
    ) { s in
        let (repo, clone, remote) = try await s.prepare(
            "Turn background fetch off; make shop with origin, and a clone of origin that pushes \(theirs)"
        ) {
            var settings = s.app.store.settings
            settings.fetchIntervalMinutes = 0
            await s.app.store.saveSettings(settings)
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
            return (repo, clone, remote)
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)

        try await s.step("Press ⌘9 (Git Log)") {
            try s.user.press("9", .command, in: window)
        } expect: {
            try s.check(project.isGitLogOpen, "the Git log open", got: "closed")
            let button = try fetchButton(in: window, s: s)
            try UIProbe.requireWhole(button, "Fetch and refresh")
            let tip = button.toolTip ?? "none"
            try s.check(tip == "Fetch and refresh", "the tooltip Fetch and refresh", got: tip)
        }

        try await s.prepare("Elsewhere, push \(theirs) to origin") {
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
