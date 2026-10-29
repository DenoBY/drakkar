import AppKit
import DrakkarCore
import DrakkarState
import DrakkarUI
import Foundation

/// The branch button and git actions of a folder of several repositories: Update all projects ⌥⌘T pulls each
/// project and tells how each went; New branch in all projects… makes one branch everywhere and the button
/// names it; a project's submenu acts on that project alone, so the button reads `release +1`; the Git log
/// opens a commit of a project in the commit diff tab, read from that project's repository.
enum MultiRepoGitScenario {
    static let rootName = "ivroshe"
    static let projects = ["api", "infra", "web"]
    static let teammateSubject = "Describe web"
    static let allBranch = "release"
    static let webBranch = "hotfix"

    static let scenario = Scenario(
        block: .git,
        covers: ScenarioPaths(
            "Sources/DrakkarState/Git/ProjectsUpdate.swift",
            "Sources/DrakkarState/Git/UpdateStore.swift",
            "Sources/DrakkarState/Git/NewBranchStore.swift",
            "Sources/DrakkarState/Git/CommitDiffStore.swift",
            "Sources/DrakkarState/Project/ProjectStore+RootBranches.swift",
            "Sources/DrakkarUI/Git/GitFeature.swift",
            "Sources/DrakkarUI/Git/NewBranchDialog.swift",
            "Sources/DrakkarUI/Git/CommitDiffTab.swift",
            "Sources/DrakkarUI/Git/GitLogPanel.swift",
            "Sources/DrakkarUI/Git/GitViews.swift",
            "Sources/DrakkarUI/Components/PopupMenu.swift",
            "Sources/DrakkarUI/Components/SubmenuPanel.swift",
            "Sources/DrakkarUI/Components/NoticeView.swift",
        ),
        summary:
            "A folder of api, infra and web, each with an origin: the button reads main; ⌥⌘T pulls web's new "
            + "commit and the notice says Updated 1 of 3 projects with a line per project; New branch in all "
            + "projects… makes \(allBranch) everywhere; web's submenu makes \(webBranch) in web alone and the button "
            + "reads \(allBranch) +1; the Git log opens web's commit in the commit diff tab"
    ) { s in
        let (root, webOrigin) = try await s.prepare(
            "Make \(rootName) without git, holding \(projects.joined(separator: ", ")), each with an origin; a "
                + "teammate pushes “\(teammateSubject)” to web's"
        ) {
            var origins: [String: URL] = [:]
            var made: [URL] = []
            for name in projects {
                let repo = try await s.disk.makeGitRepository("\(rootName)/\(name)")
                origins[name] = try await s.disk.addOrigin("\(name)-origin.git", to: repo)
                made.append(repo)
            }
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
    }

    /// ⌥⌘T: Update project in each; web gets the teammate's commit, the others are up to date.
    private static func updateAll(root: URL, webOrigin: URL, window: NSWindow, s: ScenarioContext) async throws {
        let web = root.appending(path: "web", directoryHint: .isDirectory)
        var title = false
        var webLine = false
        try await s.step("Press ⌥⌘T (Update all projects)", within: .seconds(40)) {
            try s.user.press("t", [.command, .option], in: window)
        } expect: {
            title = title || !s.ui.labels("Updated 1 of 3 projects", in: window).isEmpty
            let texts = s.ui.views(in: window).compactMap { ($0 as? NSTextField)?.stringValue }
            webLine = webLine || texts.contains { $0.contains("web: Updated main: 1 commit, 1 file") }
            let head = try await s.disk.hash(in: web)
            let pushed = try await s.disk.hash(in: webOrigin)
            try ScenarioCheckFailure.requireEqual(head, pushed, "web's main after the update")
            try s.check(title, "the notice “Updated 1 of 3 projects”", got: "none seen")
            try s.check(webLine, "its line “web: Updated main: 1 commit, 1 file”", got: "none seen")
        }
        await s.shot("updated", of: window)
    }

    /// ⌥⌘N: one name, a branch in every project, each switched to it.
    private static func newBranchEverywhere(root: URL, window: NSWindow, s: ScenarioContext) async throws {
        let title = "New branch in all projects"
        try await s.step("Press ⌥⌘N (New branch in all projects…)") {
            try s.user.press("n", [.command, .option], in: window)
        } expect: {
            _ = try s.ui.requireDialog(title, in: window)
            try s.check(window.firstResponder is NSTextView, "the name field focused", got: "\(s.ui.focus(in: window))")
        }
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

    /// ⌘9, the teammate's commit, its file: the commit diff tab reads it from web's repository.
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
            let tab = try s.found(project.activeTab, "an active tab")
            try s.check(
                project.title(of: tab).hasPrefix("README.md · "),
                "the commit diff tab “README.md · …” in front",
                got: project.title(of: tab)
            )
            _ = try s.ui.label("1 of 1", in: window)
            _ = try s.ui.label("modified · read-only", in: window)
            _ = try s.ui.diffView(in: window)
            let added = s.ui.views(in: window).compactMap { $0 as? NSTextField }.map(\.stringValue)
            try s.check(
                !added.contains { $0.contains("not a git repository") },
                "the diff read from web's repository",
                got: added.filter { $0.contains("git") }.joined(separator: " | ")
            )
        }
        await s.shot("commit-diff", of: window)
    }
}
