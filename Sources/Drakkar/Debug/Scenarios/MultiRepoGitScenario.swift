#if DEBUG
import AppKit
import DrakkarCore
import DrakkarState
import DrakkarUI
import Foundation

/// The branch button and git actions of a folder of several repositories: Update all projects ⌥⌘T fast-forwards each
/// project, asks once Merge or Rebase for the one whose branch has diverged and tells how each went, the projects'
/// other Git actions off while it runs and on as soon as it tells;
/// New branch in all projects… makes one branch everywhere and the button
/// names it; a project's submenu acts on that project alone, so the button reads `release +1`; a file of a
/// project's commit in the Git log opens in a tab of its diff, read from that project's repository; Push… ⇧⌘K opens
/// Push of each project ahead in turn, the next as soon as the one before pushed; Checkout main in each project's
/// submenu leaves the Projects menu open, and its row names main as soon as the checkout ends; a merge stopped in api
/// shows in the title bar and the Git log's bar, naming api, whose Abort merge ends it in api.
enum MultiRepoGitScenario {
    static let rootName = "ivroshe"
    static let projects = ["api", "infra", "web"]
    static let teammateSubject = "Describe web"
    static let apiTeammateSubject = "Describe api"
    static let apiOwnSubject = "Note api"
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
            "Sources/DrakkarState/Project/Git/ProjectStore+RootBranches.swift",
            "Sources/DrakkarUI/Git/GitFeature.swift",
            "Sources/DrakkarUI/Git/UpdateDialog.swift",
            "Sources/DrakkarUI/Git/NewBranchDialog.swift",
            "Sources/DrakkarUI/Git/GitLogPanel.swift",
            "Sources/DrakkarState/Git/GitLogBranchTree.swift",
            "Sources/DrakkarUI/Git/BranchTree.swift",
            "Sources/DrakkarUI/Git/GitViews.swift",
            "Sources/DrakkarUI/Components/PopupMenu.swift",
            "Sources/DrakkarUI/Components/MenuItem.swift",
            "Sources/DrakkarUI/Components/MenuOutline.swift",
            "Sources/DrakkarUI/Components/MenuParts.swift",
            "Sources/DrakkarUI/Components/MenuRowView.swift",
            "Sources/DrakkarUI/Components/MenuSearchRow.swift",
            "Sources/DrakkarUI/Components/SubmenuPanel.swift",
            "Sources/DrakkarUI/Window/BranchMenuRefresh.swift",
            "Sources/DrakkarState/Project/Groups/ProjectStore+Members.swift",
            "Sources/DrakkarState/Project/Groups/WorkspaceGroups+Events.swift",
            "Sources/DrakkarState/Git/CommitFileDiff.swift",
        ).adding(Scenarios.notices),
        summary:
            "A folder of api, infra and web, each with an origin: the button reads main; ⌥⌘T fast-forwards web to "
            + "its new commit, Checkout, Rebase and Merge of web's docs off while it runs, then asks once about api, "
            + "whose branch has diverged; Merge, and the notice says Updated 2 of 3 projects with a line per project; "
            + "⌥⌘N opens right after; New branch in all projects… makes "
            + "\(allBranch) everywhere; web's submenu makes \(webBranch) in web alone and the button "
            + "reads \(allBranch) +1; the Git log opens a file of web's commit in a tab of its diff; ⇧⌘K with api "
            + "and infra ahead opens Push in api, then Push in infra once api's push is done; Checkout main in each "
            + "project's submenu, the Projects menu open, and each project's row reads main; a merge stopped in api "
            + "shows as main · merging and in the Git log's bar as api's, whose Abort merge ends it"
    ) { s in
        let (root, webOrigin, apiOrigin) = try await s.prepare(
            "Make \(rootName) without git, holding \(projects.joined(separator: ", ")), each with an origin, web with "
                + "a branch \(webSideBranch) too; a teammate pushes “\(teammateSubject)” to web's and "
                + "“\(apiTeammateSubject)” to api's, and api commits “\(apiOwnSubject)” of its own"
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
            let apiOrigin = try s.found(origins["api"], "api's origin")
            let apiTeammate = try await s.disk.clone(apiOrigin, as: "api-teammate")
            try await s.disk.commit(apiTeammateSubject, writing: ["README.md": "# api\nthe server\n"], in: apiTeammate)
            try await s.disk.git(["push", "-q", "origin", "HEAD"], in: apiTeammate)
            let api = try s.found(made.first, "api")
            try await s.disk.commit(apiOwnSubject, writing: ["NOTES.md": "mine\n"], in: api)
            return (root, webOrigin, apiOrigin)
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
            // api's own commit is ahead of its origin until the update.
            try ScenarioCheckFailure.requireEqual(branch.text, "main ↑1", "the branch button")
            try s.check(
                branch.button.toolTip?.contains("Every project is on main") == true,
                "the hint “Every project is on main”",
                got: branch.button.toolTip ?? "none"
            )
            opened = try s.ui.projectWindow(of: root)
        }
        let window = try s.found(opened, "the window of \(rootName)")
        let project = try s.ui.project(at: root)

        try await updateAll(root: root, origins: (web: webOrigin, api: apiOrigin), window: window, s: s)
        try await newBranchEverywhere(root: root, window: window, s: s)
        try await projectSubmenu(root: root, window: window, s: s)
        try await commitDiff(project: project, window: window, s: s)
        try await pushInTurn(root: root, window: window, s: s)
        try await checkoutEach(root: root, window: window, s: s)
        try await stopInProject(root: root, window: window, s: s)
    }

    /// ⌥⌘T: Update project in each; web fast-forwards to the teammate's commit, infra is up to date, and api, whose
    /// branch has diverged, merges once the one question is answered.
    ///
    /// While it runs, the actions of web's branch docs are off; ⌥⌘N opens New branch in all projects… the moment its
    /// notice shows.
    private static func updateAll(
        root: URL,
        origins: (web: URL, api: URL),
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        let web = root.appending(path: "web", directoryHint: .isDirectory)
        let api = root.appending(path: "api", directoryHint: .isDirectory)
        let apiHead = try await s.disk.hash(in: api)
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
        let question = "In 1 project the branch has diverged: api"
        try await s.step("Click Merge once “Update all projects” asks about api", within: .seconds(40)) {
            try await s.whenShown(question, in: window, within: .seconds(40))
            let dialog = try s.ui.requireDialog("Update all projects", in: window)
            let merge = UIProbe.subtree(dialog).first {
                $0.accessibilityRole() == .radioButton && $0.accessibilityLabel() == "Merge"
            }
            try s.user.press(try s.found(merge, "the Merge card"))
        } expect: {
            let dialog = try s.ui.requireDialog("Update all projects", in: window)
            _ = try s.ui.button("Update", in: window, inside: dialog)
            // The branches that had not diverged moved before the question; api waits for it.
            let head = try await s.disk.hash(in: web)
            let pushed = try await s.disk.hash(in: origins.web)
            try ScenarioCheckFailure.requireEqual(head, pushed, "web's main before the answer")
            let apiNow = try await s.disk.hash(in: api)
            try ScenarioCheckFailure.requireEqual(apiNow, apiHead, "api's main before the answer")
        }
        await s.shot("update-diverged", of: window)
        try await s.step("Click Update") {
            let dialog = try s.ui.requireDialog("Update all projects", in: window)
            try s.user.press(try s.ui.button("Update", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog("Update all projects", in: window) == nil, "the dialog closed", got: "still open")
        }

        let title = "Updated 2 of 3 projects"
        let lines = ["web: Updated main: 1 commit", "api: Updated main: 1 commit, 1 file"]
        var shownLines: Set<String> = []
        try await s.step("Press ⌥⌘N (New branch in all projects…) as soon as the notice “\(title)” shows") {
            try await s.whenShown(title, in: window, within: .seconds(40))
            let texts = s.ui.views(in: window).compactMap { ($0 as? NSTextField)?.stringValue }
            shownLines = Set(lines.filter { line in texts.contains { $0.contains(line) } })
            try s.user.press("n", [.command, .option], in: window)
        } expect: {
            // The update lets go of the Git actions before its notice, not after the log reads again.
            _ = try s.ui.requireDialog("New branch in all projects", in: window)
            try s.check(window.firstResponder is NSTextView, "the name field focused", got: "\(s.ui.focus(in: window))")
            let texts = s.ui.views(in: window).compactMap { ($0 as? NSTextField)?.stringValue }
            shownLines.formUnion(lines.filter { line in texts.contains { $0.contains(line) } })
            for line in lines {
                try s.check(shownLines.contains(line), "the notice's line “\(line)”", got: "none")
            }
            // Merge: api's own commit stays, the teammate's comes in as the second parent.
            try ScenarioCheckFailure.requireEqual(
                try await s.disk.hash(of: "HEAD^1", in: api),
                apiHead,
                "the first parent of api's main"
            )
            try ScenarioCheckFailure.requireEqual(
                try await s.disk.hash(of: "HEAD^2", in: api),
                try await s.disk.hash(in: origins.api),
                "the second parent of api's main"
            )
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
            try s.check(project.viewState.isGitLogOpen, "the Git log open", got: "closed")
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
            try ScenarioCheckFailure.requireEqual(project.viewState.mode, .workspaces, "the mode")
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
            let counts = project.rootRepositories.filter { $0.store.gitState.ahead > 0 }.map(\.project.name)
            try ScenarioCheckFailure.requireEqual(counts, ["api", "infra"], "the projects ahead")
        }
        try await s.step("Press ⇧⌘K (Push…)") {
            try s.user.press("k", [.command, .shift], in: window)
        } expect: {
            try requirePushReady(in: "api", window: window, s: s)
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
                    try requirePushReady(in: next, window: window, s: s)
                } else {
                    try s.check(s.ui.dialog("Push in \(name)", in: window) == nil, "Push closed", got: "still open")
                }
            }
        }
    }

    /// Checkout main from each project's submenu: the pick closes the submenus, the Projects menu stays open,
    /// and the project's row names main once git switched.
    private static func checkoutEach(root: URL, window: NSWindow, s: ScenarioContext) async throws {
        try await s.step("Click the branch in the title bar") {
            try s.user.press(try s.ui.titleBranch(in: window).button)
        } expect: {
            try ScenarioCheckFailure.requireEqual(
                projectRowTexts("web", window: window, s: s).dropFirst().first,
                webBranch,
                "web's row"
            )
        }
        for name in projects {
            try await s.step("Click \(name)") {
                try s.user.press(try s.ui.menuItem(name, in: window))
            } expect: {
                _ = try s.ui.menuItem("Update \(name)", in: window)
                _ = try s.ui.menuItem("main", in: window)
            }
            try await s.step("Click main") {
                try s.user.press(try s.ui.menuItem("main", in: window))
            } expect: {
                _ = try s.ui.menuItem("Checkout", in: window)
            }
            let toldBefore = timesToldOfSwitchToMain(s)
            try await s.step("Click Checkout") {
                try s.user.press(try s.ui.menuItem("Checkout", in: window))
            } expect: {
                // The projects share the window's git: until it tells of this checkout, the next menu greys its own.
                try s.check(timesToldOfSwitchToMain(s) > toldBefore, "the notice of the checkout", got: "none yet")
                let repo = root.appending(path: name, directoryHint: .isDirectory)
                try ScenarioCheckFailure.requireEqual(
                    try await s.disk.currentBranch(of: repo),
                    "main",
                    "\(name)'s branch"
                )
                try s.check(
                    s.ui.menuItems(in: window).allSatisfy { $0.accessibilityLabel() != "Update \(name)" },
                    "\(name)'s submenu closed",
                    got: "open"
                )
                let texts = try projectRowTexts(name, window: window, s: s)
                try ScenarioCheckFailure.requireEqual(texts.dropFirst().first, "main", "\(name)'s row in Projects")
            }
        }
        await s.shot("checked-out-main", of: window)
        try await s.step("Press Esc") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            let branch = try s.ui.titleBranch(in: window)
            try s.check(
                branch.text.hasPrefix("main") && !branch.text.contains("+"),
                "the button on main",
                got: branch.text
            )
        }
    }

    private static func timesToldOfSwitchToMain(_ s: ScenarioContext) -> Int {
        let center = s.app.store.noticeCenter
        return (center.stacks.values.joined() + center.history).reduce(0) { sum, notice in
            guard case .gitAction(let report) = notice.content, report.title == "Switched to main" else { return sum }
            return sum + notice.count
        }
    }

    /// A merge stopped in api: the title bar and the Git log's bar tell it, naming api, and the bar's Abort merge
    /// ends it in api.
    private static func stopInProject(root: URL, window: NSWindow, s: ScenarioContext) async throws {
        let api = root.appending(path: "api", directoryHint: .isDirectory)
        let bar = "api · Merge of topic in progress · 1 file with conflicts"
        try await s.prepare("api merges a branch topic that changed CHANGES.md as main did; git stops on it") {
            try await s.disk.git(["switch", "-q", "-c", "topic"], in: api)
            try await s.disk.commit("Topic changes", writing: ["CHANGES.md": "topic\n"], in: api)
            try await s.disk.git(["switch", "-q", "main"], in: api)
            try await s.disk.commit("Main changes", writing: ["CHANGES.md": "main\n"], in: api)
            try await s.disk.stopOnConflict(["merge", "topic"], leaving: "MERGE_HEAD", in: api)
        }
        try await s.step("Look at the branch in the title bar and the Git log") {
        } expect: {
            let branch = try s.ui.titleBranch(in: window)
            try ScenarioCheckFailure.requireEqual(branch.text, "main · merging", "the title bar")
            try s.check(
                branch.button.toolTip?.contains("api: Merge of topic") == true,
                "the hint naming api",
                got: branch.button.toolTip ?? "none"
            )
            _ = try s.ui.requireOperationBar(bar, in: window)
        }
        await s.shot("project-merge-bar", of: window)
        try await s.step("Click Abort merge") {
            try s.user.press(
                try s.ui.button("Abort merge", in: window, inside: s.ui.requireOperationBar(bar, in: window))
            )
        } expect: {
            _ = try s.ui.requireDialog("Abort the merge?", in: window)
        }
        try await s.step("Confirm Abort merge") {
            let dialog = try s.ui.requireDialog("Abort the merge?", in: window)
            try s.user.press(try s.ui.button("Abort merge", in: window, inside: dialog))
        } expect: {
            try s.check(
                !(try await s.disk.hasGitPath("MERGE_HEAD", in: api)),
                "no MERGE_HEAD in api",
                got: "still there"
            )
            try s.check(s.ui.operationBar(in: window) == nil, "no bar", got: s.ui.operationBar(in: window)?.text ?? "")
            let branch = try s.ui.titleBranch(in: window).text
            try s.check(!branch.contains("merging"), "the title bar without the merge", got: branch)
        }
    }

    /// The texts of a project's row in the Projects menu: its name, then the branch it is on.
    private static func projectRowTexts(_ name: String, window: NSWindow, s: ScenarioContext) throws -> [String] {
        UIProbe.subtree(try s.ui.menuItem(name, in: window)).compactMap { ($0 as? NSTextField)?.stringValue }
            .filter { !$0.isEmpty }
    }

    private static func requirePushReady(in name: String, window: NSWindow, s: ScenarioContext) throws {
        let dialog = try s.ui.requireDialog("Push in \(name)", in: window)
        let push = try s.ui.button("Push 1 commit", in: window, inside: dialog)
        // A load that outlasts the dialog's grace opens it still reading the remote's tip, with Push disabled.
        try s.check(push.isEnabled, "Push 1 commit in \(name) enabled", got: "disabled")
    }
}
#endif
