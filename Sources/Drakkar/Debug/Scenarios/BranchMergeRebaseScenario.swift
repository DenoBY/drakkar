#if DEBUG
import AppKit
import DrakkarCore
import DrakkarState
import DrakkarUI
import Foundation

/// Rebase and Merge in the `›` submenu of a branch in the title bar's branch menu: Rebase 'main' onto 'docs'
/// replays main's own commit on top of docs, and Diff with 'docs' shows that commit in Review as `main vs docs`;
/// Merge 'login' into 'main' makes the merge commit and tells it with View commits; Merge 'clash' into 'main' stops
/// on its conflict, which stays in the main checkout with Merge stopped on conflicts, while Rebase and Merge of every
/// branch turn off with `merging`; Resolve in Commit opens Commit.
enum BranchMergeRebaseScenario {
    static let scenario = Scenario(
        block: .git,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Git/GitFeature+Integration.swift",
            "Sources/DrakkarUI/Git/GitFeature.swift",
            "Sources/DrakkarState/Git/GitActions.swift",
            "Sources/DrakkarState/Git/BranchIntegration.swift",
            "Sources/DrakkarState/Git/OperationText.swift",
            "Sources/DrakkarHost/Git/CLIGitClient+Integrate.swift",
            "Sources/DrakkarUI/Notices/NoticePresenter+Outcomes.swift",
            "Sources/DrakkarUI/Review/ReviewCoordinator.swift",
            "Sources/DrakkarState/Review/ReviewStore+Compare.swift",
        ).adding(Scenarios.notices, Scenarios.hostGit),
        summary:
            "Branch menu ›: Rebase main onto docs, Diff with docs opens Review main vs docs, Merge login into main "
            + "with its notice, Merge clash stops on conflicts with Resolve in Commit while Rebase and Merge are off"
    ) { s in
        let repo = try await s.prepare(
            "Make shop: docs and login (two commits) off main, clash changing README.md, then main's own commit"
        ) {
            let repo = try await s.disk.makeGitRepository("shop")
            _ = try await s.disk.git(["switch", "-q", "-c", "docs"], in: repo)
            try await s.disk.commit("Docs", writing: ["docs.txt": "docs\n"], in: repo)
            _ = try await s.disk.git(["switch", "-q", "-c", "login", "main"], in: repo)
            try await s.disk.commit("Login form", writing: ["login.txt": "form\n"], in: repo)
            try await s.disk.commit("Login check", writing: ["check.txt": "check\n"], in: repo)
            _ = try await s.disk.git(["switch", "-q", "-c", "clash", "main"], in: repo)
            try await s.disk.commit("Clash", writing: ["README.md": "# clash\n"], in: repo)
            _ = try await s.disk.git(["switch", "-q", "main"], in: repo)
            try await s.disk.commit("Main work", writing: ["README.md": "# main\n"], in: repo)
            return repo
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        try await s.prepare("The user looks at the window: a scenario's app never becomes active by itself") {
            s.app.store.appWindows.isActive = true
            s.app.store.appWindows.keyWindowID = s.app.store.appWindows.window(of: project)?.id
        }

        try await openActions(of: "docs", window: window, s: s)
        await s.shot("docs-actions", of: try s.ui.menuItem("Rebase 'main' onto 'docs'", in: window).window)
        try await s.step("Click Rebase 'main' onto 'docs'") {
            try s.user.press(try s.ui.menuItem("Rebase 'main' onto 'docs'", in: window))
        } expect: {
            let menus = openMenus(in: window, s: s)
            try s.check(menus == 0, "both menus closed", got: "\(menus) open")
            let subjects = try await s.disk.git(["log", "-2", "--format=%s"], in: repo)
            try ScenarioCheckFailure.requireEqual(subjects, "Main work\nDocs", "main's last two commits")
            _ = try s.notice("Rebased main onto docs", saying: "shop · 1 commit replayed", in: window)
        }

        try await openActions(of: "docs", window: window, s: s)
        try await s.step("Click Diff with 'docs'") {
            try s.user.press(try s.ui.menuItem("Diff with 'docs'", in: window))
        } expect: {
            let menus = openMenus(in: window, s: s)
            try s.check(menus == 0, "both menus closed", got: "\(menus) open")
            try s.check(project.viewState.isChangesPanelShown, "the Changes panel", got: "hidden")
            let review = try s.found(s.app.store.reviews?.store(for: project), "the project's review")
            try s.check(review.target === project.main, "Review of your branch", got: review.target?.name ?? "none")
            try ScenarioCheckFailure.requireEqual(try s.ui.compareText(in: window), "main vs docs", "the vs side")
            // Main work is main's own since it left docs.
            _ = try s.ui.changedFileRow("README.md", in: window)
        }
        await s.shot("diff-with-docs", of: window)

        try await openActions(of: "login", window: window, s: s)
        try await s.step("Click Merge 'login' into 'main'") {
            try s.user.press(try s.ui.menuItem("Merge 'login' into 'main'", in: window))
        } expect: {
            let subject = try await s.disk.git(["log", "-1", "--format=%s"], in: repo)
            try ScenarioCheckFailure.requireEqual(subject, "Merge branch 'login'", "main's last commit")
            let notice = try s.notice("Merged login into main", saying: "shop · 2 commits, 2 files", in: window)
            _ = try s.ui.button("View commits", in: window, inside: notice)
        }
        await s.shot("merged", of: window)

        try await openActions(of: "clash", window: window, s: s)
        try await s.step("Click Merge 'clash' into 'main'") {
            try s.user.press(try s.ui.menuItem("Merge 'clash' into 'main'", in: window))
        } expect: {
            let stop = try s.found(project.gitState.inProgress, "a merge stopped in the main checkout")
            try ScenarioCheckFailure.requireEqual(stop.conflictedPaths, ["README.md"], "the files with conflicts")
            let notice = try s.notice(
                "Merge stopped on conflicts",
                saying: "shop · Merge of clash in progress · 1 file with conflicts",
                in: window
            )
            _ = try s.ui.button("Resolve in Commit (⌘K)", in: window, inside: notice)
        }
        await s.shot("stopped", of: window)

        try await openActions(of: "login", enabled: false, window: window, s: s)
        await s.shot("login-actions-off", of: try s.ui.menuItem("Merge 'login' into 'main'", in: window).window)
        try await s.step("Press Esc twice") {
            s.user.pressInFocus("\u{1b}", [], in: window)
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            let menus = openMenus(in: window, s: s)
            try s.check(menus == 0, "the menus closed", got: "\(menus) open")
        }

        try await s.step("Click Resolve in Commit (⌘K) on the notice") {
            let notice = try s.notice("Merge stopped on conflicts", in: window)
            try s.user.press(try s.ui.button("Resolve in Commit (⌘K)", in: window, inside: notice))
        } expect: {
            _ = try s.ui.requireDialog("Commit to", in: window)
        }
        await s.shot("commit-at-stop", of: window)
    }

    /// Opens the branch menu of the title bar, unfolds Local and clicks `branch`: its `›` submenu shows Rebase and
    /// Merge, on, or off with the note `merging`.
    private static func openActions(
        of branch: String,
        enabled: Bool = true,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        try await s.step("Click the branch in the title bar") {
            try s.user.press(try s.ui.titleBranch(in: window).button)
        } expect: {
            _ = try s.ui.menuItem("Local", in: window)
        }
        if (try? s.ui.menuItem(branch, in: window)) == nil {
            try await s.step("Click Local in the branch menu") {
                try s.user.press(try s.ui.menuItem("Local", in: window))
            } expect: {
                _ = try s.ui.menuItem(branch, in: window)
            }
        }
        try await s.step("Click \(branch) in the branch menu") {
            try s.user.press(try s.ui.menuItem(branch, in: window))
        } expect: {
            let menus = openMenus(in: window, s: s)
            try s.check(menus == 2, "the branch menu and its submenu", got: "\(menus) menus")
            for title in ["Rebase 'main' onto '\(branch)'", "Merge '\(branch)' into 'main'"] {
                let item = try s.ui.menuItem(title, in: window)
                let on = item.isAccessibilityEnabled()
                try s.check(on == enabled, "\(title) \(enabled ? "on" : "off")", got: on ? "on" : "off")
                guard !enabled else { continue }
                let notes = UIProbe.subtree(item).compactMap { ($0 as? NSTextField)?.stringValue }
                try s.check(notes.contains("merging"), "the note merging", got: notes.joined(separator: " | "))
            }
        }
    }

    /// How many pop-up menus are open in `window`.
    private static func openMenus(in window: NSWindow, s: ScenarioContext) -> Int {
        s.ui.views(in: window).count { $0 is PopupMenu }
    }
}
#endif
