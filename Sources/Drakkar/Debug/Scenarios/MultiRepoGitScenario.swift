#if DEBUG
import AppKit
import DrakkarCore
import DrakkarState
import DrakkarUI
import Foundation

/// The branch button and git actions of a folder of several repositories: Update all projects ⌥⌘T pulls each
/// project and tells how each went, the projects' other Git actions off while it runs and on as soon as it tells;
/// New branch in all projects… makes one branch everywhere and the button
/// names it; a project's submenu acts on that project alone, so the button reads `release +1`; a file of a
/// project's commit in the Git log opens in a tab of its diff, read from that project's repository; Push… ⇧⌘K opens
/// Push of each project ahead in turn, the next as soon as the one before pushed.
enum MultiRepoGitScenario {
    static let rootName = "ivroshe"
    static let projects = ["api", "infra", "web"]
    static let teammateSubject = "Describe web"
    static let allBranch = "release"
    static let webBranch = "hotfix"
    /// A branch of web's besides main, whose actions Update all projects turns off.
    static let webSideBranch = "docs"

    static let scenario = Scenario(
        block: .git,
        covers: ScenarioPaths(
            "Sources/DrakkarState/Git/ProjectsUpdate.swift",
            "Sources/DrakkarState/Git/UpdateStore.swift",
            "Sources/DrakkarState/Git/NewBranchStore.swift",
            "Sources/DrakkarState/Review/ReviewStore+Commit.swift",
            "Sources/DrakkarState/Project/ProjectStore+RootBranches.swift",
            "Sources/DrakkarUI/Git/GitFeature.swift",
            "Sources/DrakkarUI/Git/NewBranchDialog.swift",
            "Sources/DrakkarUI/Git/GitLogPanel.swift",
            "Sources/DrakkarUI/Git/GitViews.swift",
            "Sources/DrakkarUI/Components/PopupMenu.swift",
            "Sources/DrakkarUI/Components/SubmenuPanel.swift",
            "Sources/DrakkarState/Git/CommitFileDiff.swift",
        ).adding(Scenarios.notices),
        summary:
            "A folder of api, infra and web, each with an origin: the button reads main; ⌥⌘T pulls web's new "
            + "commit, Checkout, Rebase and Merge of web's docs off while it runs, and the notice says Updated 1 of 3 "
            + "projects with a line per project; ⌥⌘N opens right after; New branch in all projects… makes "
            + "\(allBranch) everywhere; web's submenu makes \(webBranch) in web alone and the button "
            + "reads \(allBranch) +1; the Git log opens a file of web's commit in a tab of its diff; ⇧⌘K with api "
            + "and infra ahead opens Push in api, then Push in infra once api's push is done"
    ) { s in
        let (root, webOrigin) = try await s.prepare(
            "Make \(rootName) without git, holding \(projects.joined(separator: ", ")), each with an origin, web with a "
                + "branch \(webSideBranch) too; a teammate pushes “\(teammateSubject)” to web's"
        ) {
            var origins: [String: URL] = [:]
            var made: [URL] = []
            for name in projects {
                let repo = try await s.disk.makeGitRepository("\(rootName)/\(name)")
                origins[name] = try await s.disk.addOrigin("\(name)-origin.git", to: repo)
                made.append(repo)
            }
            if let web = made.last { _ = try await s.disk.git(["branch", webSideBranch], in: web) }
            let root = try s.found(made.first?.deletingLastPathComponent(), "the folder of the repositories")
            let webOrigin = try s.found(origins["web"], "web's origin")
            let teammate = try await s.disk.clone(webOrigin, as: "web-teammate")
            try await s.disk.commit(teammateSubject, writing: ["README.md": "# web\nthe shop\n"], in: teammate)
            try await s.disk.git(["push", "-q", "origin", "HEAD"], in: teammate)
            return (root, webOrigin)
        }
        var opened: NSWindow?
        try await s.step("Open \(rootName) as Finder hands a folder over") {
            s.user.openFromFinder(root)
        } expect: {
            let project = try s.ui.project(at: root)
            try s.check(
                project.repository.isMultiRepo,
                "\(rootName) read as several repositories",
                got: "\(project.repository)"
            )
            let branch = try s.ui.titleBranch(in: s.ui.projectWindow(of: root))
            try ScenarioCheckFailure.requireEqual(branch.text, "main", "the branch button")
            try s.check(
                branch.button.toolTip?.contains("Every project is on main") == true,
                "the hint “Every project is on main”",
                got: branch.button.toolTip ?? "none"
            )
            opened = try s.ui.projectWindow(of: root)
        }
        let window = try s.found(opened, "the window of \(rootName)")
        let project = try s.ui.project(at: root)

        try await updateAll(root: root, webOrigin: webOrigin, window: window, s: s)
        try await newBranchEverywhere(root: root, window: window, s: s)
        try await projectSubmenu(root: root, window: window, s: s)
        try await commitDiff(project: project, window: window, s: s)
        try await pushInTurn(root: root, window: window, s: s)
    }

    /// ⌥⌘T: Update project in each; web gets the teammate's commit, the others are up to date.
    ///
    /// While it runs, the actions of web's branch docs are off; ⌥⌘N opens New branch in all projects… the moment its
    /// notice shows.
    private static func updateAll(root: URL, webOrigin: URL, window: NSWindow, s: ScenarioContext) async throws {
        let web = root.appending(path: "web", directoryHint: .isDirectory)
        try await s.prepare("web's origin holds its answer to a fetch until the scenario lets it go") {
            try await s.disk.holdFetches(of: web)
        }
        try await s.step("Press ⌥⌘T (Update all projects)") {
            try s.user.press("t", [.command, .option], in: window)
        } expect: {
            let told = try s.ui.activityCorner(in: window).accessibilityValue() as? String ?? ""
            try s.check(told.hasPrefix("Updating 3 projects"), "the update in the corner", got: told)
        }
        try await s.step("Click the branch in the title bar") {
            try s.user.press(try s.ui.titleBranch(in: window).button)
        } expect: {
            _ = try s.ui.menuItem("web", in: window)
        }
        try await s.step("Click web") {
            try s.user.press(try s.ui.menuItem("web", in: window))
        } expect: {
            _ = try s.ui.menuItem(webSideBranch, in: window)
        }
        try await s.step("Click \(webSideBranch)") {
            try s.user.press(try s.ui.menuItem(webSideBranch, in: window))
        } expect: {
            // The update holds web's branch and git's index: another action would race it.
            for title in ["Checkout", "Rebase 'main' onto '\(webSideBranch)'", "Merge '\(webSideBranch)' into 'main'"] {
                let item = try s.ui.menuItem(title, in: window)
                try s.check(!item.isAccessibilityEnabled(), "\(title) off", got: "on")
            }
        }
        await s.shot("update-running", of: window)
        try await s.step("Press Esc three times") {
            for _ in 0..<3 { s.user.pressInFocus("\u{1b}", [], in: window) }
        } expect: {
            let menus = s.ui.views(in: window).count { $0 is PopupMenu }
            try s.check(menus == 0, "the menus closed", got: "\(menus) open")
        }

        try await s.prepare("web's origin answers") {
            try await s.disk.openGate(of: web)
        }
        let title = "Updated 1 of 3 projects"
        var webLine = false
        try await s.step("Press ⌥⌘N (New branch in all projects…) as soon as the notice “\(title)” shows") {
            try await s.whenShown(title, in: window, within: .seconds(40))
            let texts = s.ui.views(in: window).compactMap { ($0 as? NSTextField)?.stringValue }
            webLine = texts.contains { $0.contains("web: Updated main: 1 commit, 1 file") }
            try s.user.press("n", [.command, .option], in: window)
        } expect: {
            // The update lets go of the Git actions before its notice, not after the log reads again.
            _ = try s.ui.requireDialog("New branch in all projects", in: window)
            try s.check(window.firstResponder is NSTextView, "the name field focused", got: "\(s.ui.focus(in: window))")
            let texts = s.ui.views(in: window).compactMap { ($0 as? NSTextField)?.stringValue }
            webLine = webLine || texts.contains { $0.contains("web: Updated main: 1 commit, 1 file") }
            try s.check(webLine, "the notice's line “web: Updated main: 1 commit, 1 file”", got: "none")
            let head = try await s.disk.hash(in: web)
            let pushed = try await s.disk.hash(in: webOrigin)
            try ScenarioCheckFailure.requireEqual(head, pushed, "web's main after the update")
        }
        await s.shot("updated", of: window)
    }

    /// New branch in all projects…, open: one name, a branch in every project, each switched to it.
    private static func newBranchEverywhere(root: URL, window: NSWindow, s: ScenarioContext) async throws {
        let title = "New branch in all projects"
        try await s.step("Type \(allBranch)") {
            s.user.type(allBranch, in: window)
        } expect: {
            let dialog = try s.ui.requireDialog(title, in: window)
            try s.check(try s.ui.button("Create", in: window, inside: dialog).isEnabled, "Create enabled", got: "off")
        }
        try await s.step("Click Create", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog(title, in: window)
            try s.user.press(try s.ui.button("Create", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog(title, in: window) == nil, "the dialog closed", got: "still open")
            for name in projects {
                let repo = root.appending(path: name, directoryHint: .isDirectory)
                try ScenarioCheckFailure.requireEqual(
                    try await s.disk.currentBranch(of: repo),
                    allBranch,
                    "\(name)'s branch"
                )
            }
            let branch = try s.ui.titleBranch(in: window)
            try ScenarioCheckFailure.requireEqual(branch.text, allBranch, "the branch button")
        }
    }

    /// The branch menu's actions for all projects, then web's submenu: New branch… there makes a branch in
    /// web alone.
    private static func projectSubmenu(root: URL, window: NSWindow, s: ScenarioContext) async throws {
        try await s.step("Click the branch in the title bar") {
            try s.user.press(try s.ui.titleBranch(in: window).button)
        } expect: {
            for item in ["Update all projects", "Commit…", "Push…", "New branch in all projects…", "Projects"] {
                _ = try s.ui.menuItem(item, in: window)
            }
            for name in projects { _ = try s.ui.menuItem(name, in: window) }
        }
        await s.shot("branch-menu", of: window)

        try await s.step("Click web") {
            try s.user.press(try s.ui.menuItem("web", in: window))
        } expect: {
            _ = try s.ui.menuItem("Update web", in: window)
            _ = try s.ui.menuItem("New branch…", in: window)
            // Nothing to commit in web: its own Commit… is off.
            let commit = s.ui.menuItems(in: window).filter { $0.accessibilityLabel() == "Commit…" }
            try s.check(
                commit.contains { !$0.isAccessibilityEnabled() },
                "web's Commit… off",
                got: "\(commit.map { $0.isAccessibilityEnabled() })"
            )
        }
        await s.shot("project-menu", of: window)

        let title = "New branch in web"
        try await s.step("Click New branch…") {
            try s.user.press(try s.ui.menuItem("New branch…", in: window))
        } expect: {
            _ = try s.ui.requireDialog(title, in: window)
            try s.check(window.firstResponder is NSTextView, "the name field focused", got: "\(s.ui.focus(in: window))")
        }
        try await s.step("Type \(webBranch) and click Create", within: .seconds(30)) {
            s.user.type(webBranch, in: window)
            let dialog = try s.ui.requireDialog(title, in: window)
            try s.user.press(try s.ui.button("Create", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog(title, in: window) == nil, "the dialog closed", got: "still open")
            let web = root.appending(path: "web", directoryHint: .isDirectory)
            try ScenarioCheckFailure.requireEqual(try await s.disk.currentBranch(of: web), webBranch, "web's branch")
            let api = root.appending(path: "api", directoryHint: .isDirectory)
            try ScenarioCheckFailure.requireEqual(try await s.disk.currentBranch(of: api), allBranch, "api's branch")
            let branch = try s.ui.titleBranch(in: window)
            try ScenarioCheckFailure.requireEqual(branch.text, "\(allBranch) +1", "the branch button")
            try s.check(
                branch.button.toolTip?.contains("web is on \(webBranch)") == true,
                "the hint “web is on \(webBranch)”",
                got: branch.button.toolTip ?? "none"
            )
        }
        await s.shot("two-branches", of: window)
    }

    /// ⌘9, the teammate's commit, its file: a tab shows the file's diff in the commit, read from web's repository.
    private static func commitDiff(project: ProjectStore, window: NSWindow, s: ScenarioContext) async throws {
        try await s.step("Press ⌘9 (Git Log)", within: .seconds(30)) {
            try s.user.press("9", .command, in: window)
        } expect: {
            try s.check(project.isGitLogOpen, "the Git log open", got: "closed")
            let rows = try s.found(s.ui.drawnRows(inListLabeled: "Commits", in: window), "the log's commits")
            try s.check(
                rows.contains { $0.name == teammateSubject },
                "“\(teammateSubject)” in the log",
                got: rows.map(\.name).joined(separator: " | ")
            )
        }
        try await s.step("Click the commit “\(teammateSubject)”") {
            try s.user.press(try s.ui.drawnRow(teammateSubject, inListLabeled: "Commits", in: window))
        } expect: {
            _ = try s.ui.changedFileRow("web/README.md", in: window)
        }
        try await s.step("Click web/README.md", within: .seconds(30)) {
            try s.user.press(try s.ui.changedFileRow("web/README.md", in: window))
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.mode, .workspaces, "the mode")
            let file = try s.found(project.activeTab?.commitFile, "a tab of a commit's file in front")
            try ScenarioCheckFailure.requireEqual(file.path, "README.md", "the file in web's repository")
            try ScenarioCheckFailure.requireEqual(file.project, "web", "the project of the commit")
            try ScenarioCheckFailure.requireEqual(file.subject, teammateSubject, "the commit")
            let diff = try s.found(
                s.ui.views(in: window).compactMap { $0 as? DiffView }.first(where: UIProbe.isOnScreen),
                "the diff on screen"
            )
            try s.check(
                diff.rows.contains { $0.line?.kind == .added },
                "web/README.md read from web's repository",
                got: "no added lines"
            )
            let added = s.ui.views(in: window).compactMap { $0 as? NSTextField }.map(\.stringValue)
            try s.check(
                !added.contains { $0.contains("not a git repository") },
                "the diff read from web's repository",
                got: added.filter { $0.contains("git") }.joined(separator: " | ")
            )
        }
        await s.shot("commit-file-tab", of: window)
    }

    /// ⇧⌘K with api and infra a commit ahead: Push in api, then Push in infra right after api's push, each pushed.
    private static func pushInTurn(root: URL, window: NSWindow, s: ScenarioContext) async throws {
        let ahead = ["api", "infra"].map { root.appending(path: $0, directoryHint: .isDirectory) }
        try await s.prepare("api and infra push \(allBranch) to their origins, then each commits once more") {
            for repo in ahead {
                try await s.disk.git(["push", "-q", "-u", "origin", allBranch], in: repo)
                try await s.disk.commit("Note \(repo.lastPathComponent)", writing: ["NOTES.md": "notes\n"], in: repo)
            }
        }
        let project = try s.ui.project(at: root)
        try await s.step("Wait for api and infra to tell a commit to push", within: .seconds(30)) {
        } expect: {
            let counts = project.rootRepositories.filter { $0.store.ahead > 0 }.map(\.project.name)
            try ScenarioCheckFailure.requireEqual(counts, ["api", "infra"], "the projects ahead")
        }
        try await s.step("Press ⇧⌘K (Push…)") {
            try s.user.press("k", [.command, .shift], in: window)
        } expect: {
            _ = try s.ui.requireDialog("Push in api", in: window)
        }
        for (index, repo) in ahead.enumerated() {
            let name = repo.lastPathComponent
            let next = ahead.dropFirst(index + 1).first?.lastPathComponent
            try await s.step("Click Push 1 commit in Push in \(name)", within: .seconds(30)) {
                let dialog = try s.ui.requireDialog("Push in \(name)", in: window)
                try s.user.press(try s.ui.button("Push 1 commit", in: window, inside: dialog))
            } expect: {
                let head = try await s.disk.hash(in: repo)
                let upstream = try await s.disk.hash(of: "@{u}", in: repo)
                try ScenarioCheckFailure.requireEqual(upstream, head, "\(name)'s upstream after the push")
                // The push lets go of the project's Git actions before the next project's window asks to open.
                if let next {
                    _ = try s.ui.requireDialog("Push in \(next)", in: window)
                } else {
                    try s.check(s.ui.dialog("Push in \(name)", in: window) == nil, "Push closed", got: "still open")
                }
            }
        }
    }
}
#endif
