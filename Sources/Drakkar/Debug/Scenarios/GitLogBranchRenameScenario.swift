#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation

/// Rename… of a branch from both of its menus, and Diff with of the Git log's.
///
/// A right click on a pushed branch in the Git log opens the menu the
/// title bar's `›` shows, without Show in Git log; Rename… there opens Rename branch with the name selected and
/// Rename on origin too ticked. A taken name says so with a free one, ↵ does nothing while the box is on, ⌘↵ renames
/// the branch here and on the bare origin, which tracks the new name, and the notice tells it. Renamed again while
/// the origin's `pre-receive` hook refuses, the notice is yellow with Retry on origin, which origin refuses again,
/// does nothing once the branch was renamed in a terminal and renames it on origin once the hook is gone. A
/// workspace's branch gets `›` in the title bar's branch menu too: Rename… is off while its agent works and renames
/// it once it stopped.
///
/// Everything is pushed and deleted in the scenario's own repository and its bare remote, both in the scenario's
/// root.
enum GitLogBranchRenameScenario {
    /// Pushed with an upstream: renamed from the Git log.
    static let cart = "cart"
    /// Local only: the taken name.
    static let coupons = "coupons"
    /// The new name of `cart`.
    static let basket = "basket"
    /// The new name of the workspace's branch.
    static let checkoutFlow = "checkout-flow"

    static let scenario = Scenario(
        block: .git,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Git/RenameBranchDialog.swift",
            "Sources/DrakkarUI/Git/BranchMenuPlace.swift",
            "Sources/DrakkarState/Git/GitFlow+Branches.swift",
            "Sources/DrakkarUI/Review/BranchNameProblemLine.swift",
            "Sources/DrakkarUI/Git/GitFeature.swift",
            "Sources/DrakkarUI/Git/GitLogPanel.swift",
            "Sources/DrakkarState/Git/GitLogBranchTree.swift",
            "Sources/DrakkarUI/Git/BranchTree.swift",
            "Sources/DrakkarUI/Components/PopupMenu.swift",
            "Sources/DrakkarUI/Components/MenuItem.swift",
            "Sources/DrakkarUI/Components/MenuOutline.swift",
            "Sources/DrakkarUI/Components/MenuParts.swift",
            "Sources/DrakkarUI/Components/MenuRowView.swift",
            "Sources/DrakkarUI/Components/MenuSearchRow.swift",
            "Sources/DrakkarUI/Components/SubmenuPanel.swift",
            "Sources/DrakkarUI/Components/Dialog.swift",
            "Sources/DrakkarState/Git/BranchRename.swift",
            "Sources/DrakkarState/Git/BranchRenameStore.swift",
            "Sources/DrakkarState/Git/GitLogStore+Rename.swift",
            "Sources/DrakkarState/Git/ProjectStore+BranchNames.swift",
            "Sources/DrakkarHost/Git/CLIGitClient+Branches.swift",
            "Sources/DrakkarUI/Review/ReviewCoordinator.swift",
        ).adding(Scenarios.notices, Scenarios.newWorkspace),
        summary:
            "Git log: right click \(cart) → Rename…, \(coupons) taken with Use \(coupons)-2, ↵ waits while Rename "
            + "on origin too is on, ⌘↵ renames to \(basket) here and on the bare origin; Diff with '\(basket)' opens "
            + "Review main vs \(basket) with the log open; to \(trolley) while origin's "
            + "hook refuses: yellow here only, Retry refused again, red once renamed in a terminal, renamed on origin "
            + "from the bell's history; the title bar's › of a "
            + "workspace's branch: Rename… off while its agent works, ↵ renames it to \(checkoutFlow) after"
    ) { s in
        let (repo, origin) = try await s.prepare(
            "Make shop pushed to a bare origin, with \(cart) pushed with an upstream and \(coupons) local"
        ) {
            let repo = try await s.disk.makeGitRepository("shop")
            let origin = try await s.disk.addOrigin("shop.git", to: repo)
            // Pushing and deleting on the remote go only to this bare repository, in the scenario's root.
            let root = PathKey.normalized(s.disk.repos)
            try s.check(
                PathKey.isStrictlyInside(PathKey.normalized(origin), root),
                "origin in the scenario's root \(root)",
                got: origin.path(percentEncoded: false)
            )
            let bare = try await s.disk.git(["rev-parse", "--is-bare-repository"], in: origin)
            try ScenarioCheckFailure.requireEqual(bare, "true", "origin a bare repository")
            _ = try await s.disk.git(["checkout", "-q", "-b", cart], in: repo)
            try await s.disk.commit("Add the cart", writing: ["cart.txt": "cart\n"], in: repo)
            _ = try await s.disk.git(["push", "-q", "-u", "origin", cart], in: repo)
            _ = try await s.disk.git(["checkout", "-q", "main"], in: repo)
            _ = try await s.disk.git(["branch", coupons], in: repo)
            return (repo, origin)
        }
        let window = try await s.openProject(repo)

        try await s.step("Press ⌘9 (Git Log)") {
            try s.user.press("9", .command, in: window)
        } expect: {
            try s.check(try s.ui.project(at: repo).viewState.isGitLogOpen, "the Git log open", got: "closed")
            _ = try GitLogBranchDeleteScenario.treeRow(cart, in: window, s: s)
        }

        try await s.step("Right-click \(cart) in the branch tree") {
            try s.user.rightClick(try GitLogBranchDeleteScenario.treeRow(cart, in: window, s: s))
        } expect: {
            // The menu of the title bar's ›, but the log shows the branch already.
            for title in ["Checkout", "New branch from \(cart)…", "Diff with '\(cart)'", "Add to favourites"] {
                _ = try s.ui.menuItem(title, in: window)
            }
            let rename = try s.ui.menuItem("Rename…", in: window)
            try s.check(rename.isAccessibilityEnabled(), "Rename… enabled", got: "disabled")
            try s.check(
                (try? s.ui.menuItem("Show in Git log", in: window)) == nil,
                "no Show in Git log",
                got: "it is there"
            )
        }
        await s.shot("log-branch-menu", of: window)

        try await s.step("Click Rename…") {
            try s.user.press(try s.ui.menuItem("Rename…", in: window))
        } expect: {
            let dialog = try s.ui.requireDialog("Rename branch", in: window)
            let field = try s.found(window.firstResponder as? NSTextView, "the name field focused")
            try ScenarioCheckFailure.requireEqual(field.string, cart, "the name field")
            try ScenarioCheckFailure.requireEqual(
                field.selectedRange(),
                NSRange(location: 0, length: (cart as NSString).length),
                "the name selected"
            )
            let box = try s.ui.checkbox("Rename on origin too", in: window, inside: dialog)
            try s.check(box.isOn, "Rename on origin too ticked", got: "unticked")
            let shown = GitLogBranchDeleteScenario.texts(in: dialog)
            try s.check(
                shown.contains("⌘↵ rename · Esc cancel"),
                "the hint “⌘↵ rename · Esc cancel”",
                got: shown.joined(separator: " | ")
            )
            // Nothing to rename while the name is the same.
            let rename = try s.ui.button("Rename", in: window, inside: dialog)
            try s.check(!rename.isEnabled, "Rename disabled", got: "enabled")
        }
        await s.shot("rename-dialog", of: window)

        try await s.step("Type \(coupons)") {
            s.user.type(coupons, in: window)
        } expect: {
            let dialog = try s.ui.requireDialog("Rename branch", in: window)
            let shown = GitLogBranchDeleteScenario.texts(in: dialog)
            let taken = "Taken: \(coupons) is already a local branch"
            try s.check(shown.contains(taken), "“\(taken)”", got: shown.joined(separator: " | "))
            _ = try s.ui.button("Use \(coupons)-2", in: window, inside: dialog)
            let rename = try s.ui.button("Rename", in: window, inside: dialog)
            try s.check(!rename.isEnabled, "Rename disabled", got: "enabled")
        }
        await s.shot("rename-taken", of: window)

        try await s.step("Press ⌘A and type \(basket)") {
            try s.user.press("a", .command, in: window)
            s.user.type(basket, in: window)
        } expect: {
            let dialog = try s.ui.requireDialog("Rename branch", in: window)
            let field = try s.found(window.firstResponder as? NSTextView, "the name field focused")
            try ScenarioCheckFailure.requireEqual(field.string, basket, "the name field")
            let shown = GitLogBranchDeleteScenario.texts(in: dialog)
            try s.check(
                !shown.contains { $0.hasPrefix("Taken:") },
                "no Taken line",
                got: shown.joined(separator: " | ")
            )
            let pushes = "Pushes \(basket) to origin, deletes \(cart) there and tracks the new one."
            try s.check(
                shown.contains { $0.hasPrefix(pushes) },
                "“\(pushes)”",
                got: shown.joined(separator: " | ")
            )
            let rename = try s.ui.button("Rename", in: window, inside: dialog)
            try s.check(rename.isEnabled, "Rename enabled", got: "disabled")
        }

        try await s.step("Press ↵: with Rename on origin too it does not rename") {
            s.user.type("\n", in: window)
        } expect: {
            try s.check(s.ui.dialog("Rename branch", in: window) != nil, "the dialog stays open", got: "closed")
            let branches = try await s.disk.branches(of: repo)
            try s.check(branches.contains(cart), "\(cart) kept", got: branches.joined(separator: ", "))
        }

        var renamed = false
        try await s.step("Press ⌘↵ to rename") {
            try s.user.press("\r", .command, in: window)
        } expect: {
            try s.check(s.ui.dialog("Rename branch", in: window) == nil, "the dialog closed", got: "open")
            let local = try await s.disk.branches(of: repo)
            try s.check(
                local.contains(basket) && !local.contains(cart),
                "\(basket) here, \(cart) gone",
                got: local.joined(separator: ", ")
            )
            let upstream = try? await s.disk.git(["rev-parse", "--abbrev-ref", "\(basket)@{upstream}"], in: repo)
            try ScenarioCheckFailure.requireEqual(upstream, "origin/\(basket)", "the upstream of \(basket)")
            let remote = try await s.disk.branches(of: origin)
            try s.check(
                remote.contains(basket) && !remote.contains(cart),
                "\(basket) on the bare origin, \(cart) gone there",
                got: remote.joined(separator: ", ")
            )
            if s.noticeTells("Was \(cart) · here and on origin", in: window) { renamed = true }
            try s.check(renamed, "the notice “Renamed to \(basket)”", got: "none yet")
            _ = try s.notice("Renamed to \(basket)", in: window)
            _ = try GitLogBranchDeleteScenario.treeRow(basket, in: window, s: s)
        }
        await s.shot("renamed-notice", of: window)

        try await diffWith(basket, repo: repo, window: window, s: s)
        try await retryOnOrigin(repo: repo, origin: origin, window: window, s: s)
        try await renameWorkspaceBranch(repo: repo, window: window, s: s)
    }

    /// Diff with of a branch's right click in the Git log: Review of your branch against it, the Git log still open.
    private static func diffWith(_ branch: String, repo: URL, window: NSWindow, s: ScenarioContext) async throws {
        let project = try s.ui.project(at: repo)
        try await s.step("Right-click \(branch) in the branch tree") {
            try s.user.rightClick(try GitLogBranchDeleteScenario.treeRow(branch, in: window, s: s))
        } expect: {
            _ = try s.ui.menuItem("Diff with '\(branch)'", in: window)
        }
        try await s.step("Click Diff with '\(branch)'") {
            try s.user.press(try s.ui.menuItem("Diff with '\(branch)'", in: window))
        } expect: {
            try s.check(project.viewState.isChangesPanelShown, "the Changes panel", got: "hidden")
            try s.check(project.viewState.isGitLogOpen, "the Git log open", got: "closed")
            let review = try s.found(s.app.store.reviews?.store(for: project), "the project's review")
            try s.check(review.target === project.main, "Review of your branch", got: review.target?.name ?? "none")
            try ScenarioCheckFailure.requireEqual(try s.ui.compareText(in: window), "main vs \(branch)", "the vs side")
        }
        await s.shot("log-diff-with", of: window)
    }

    /// Renames the branch of a new workspace from its `›` in the title bar's branch menu: Rename… is off while the
    /// workspace's claude starts and on once it waits; without an upstream ↵ renames, the workspace keeps its name.
    private static func renameWorkspaceBranch(repo: URL, window: NSWindow, s: ScenarioContext) async throws {
        let project = try s.ui.project(at: repo)
        let (workspace, pane) = try await MergeToolScenario.claudeInNewWorkspace(
            window: window,
            project: project,
            s: s
        )
        let branch = try s.found(workspace.branch, "the workspace's branch")
        let name = workspace.name

        try await openWorkspaceBranch(branch, of: name, window: window, s: s)
        try await s.step("Look at Rename…: off while claude in \(name) starts") {
        } expect: {
            let rename = try s.ui.menuItem("Rename…", in: window)
            try s.check(!rename.isAccessibilityEnabled(), "Rename… disabled", got: "enabled")
            let shown = GitLogBranchDeleteScenario.texts(in: rename)
            try s.check(
                shown.contains("agent is working"),
                "the note “agent is working”",
                got: shown.joined(separator: ", ")
            )
            let checkout = try s.ui.menuItem("Checkout", in: window)
            try s.check(!checkout.isAccessibilityEnabled(), "Checkout disabled", got: "enabled")
        }
        await s.shot("workspace-branch-menu-busy", of: try s.ui.menuItem("Rename…", in: window).window)

        try await s.step("Press Esc") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            let menus = s.ui.views(in: window).count { $0 is PopupMenu }
            try s.check(menus == 1, "the branch menu alone", got: "\(menus) menus")
        }
        try await s.prepare("claude in \(name) starts and waits (SessionStart)") {
            let session = try s.found(pane.sessionID, "the session Drakkar started claude with")
            s.app.store.handle(ClaudeHookEvent(name: .sessionStart, sessionID: session, agentID: pane.agentID))
        }
        try await clickWorkspaceBranch(branch, window: window, s: s)
        try await s.step("Look at Rename…: on now that claude waits") {
        } expect: {
            let rename = try s.ui.menuItem("Rename…", in: window)
            try s.check(rename.isAccessibilityEnabled(), "Rename… enabled", got: "disabled")
        }
        await s.shot("workspace-branch-menu", of: try s.ui.menuItem("Rename…", in: window).window)
        await s.shot("workspace-branch-menu-window", of: window)

        try await s.step("Click Rename…") {
            try s.user.press(try s.ui.menuItem("Rename…", in: window))
        } expect: {
            let dialog = try s.ui.requireDialog("Rename branch", in: window)
            let field = try s.found(window.firstResponder as? NSTextView, "the name field focused")
            try ScenarioCheckFailure.requireEqual(field.string, branch, "the name field")
            try s.check(
                (try? s.ui.checkbox("Rename on origin too", in: window, inside: dialog)) == nil,
                "no Rename on origin too: the branch is not on origin",
                got: "it is there"
            )
            let shown = GitLogBranchDeleteScenario.texts(in: dialog)
            let hint = "↵ rename · Esc cancel"
            try s.check(shown.contains(hint), "the hint “\(hint)”", got: shown.joined(separator: " | "))
            let note = "Checked out in workspace \(name), which keeps its name."
            try s.check(shown.contains { $0.hasPrefix(note) }, "“\(note)”", got: shown.joined(separator: " | "))
        }
        await s.shot("rename-workspace-dialog", of: window)

        var renamed = false
        try await s.step("Type \(checkoutFlow) and press ↵") {
            s.user.type(checkoutFlow + "\n", in: window)
        } expect: {
            try s.check(s.ui.dialog("Rename branch", in: window) == nil, "the dialog closed", got: "open")
            try ScenarioCheckFailure.requireEqual(workspace.branch, checkoutFlow, "the workspace's branch")
            try ScenarioCheckFailure.requireEqual(workspace.name, name, "the workspace's name")
            let onDisk = try await s.disk.currentBranch(of: workspace.path)
            try ScenarioCheckFailure.requireEqual(onDisk, checkoutFlow, "git's branch in the workspace")
            let local = try await s.disk.branches(of: repo)
            try s.check(!local.contains(branch), "\(branch) gone", got: local.joined(separator: ", "))
            if s.noticeTells("Was \(branch) · here only", in: window) { renamed = true }
            try s.check(renamed, "the notice “Renamed to \(checkoutFlow)”", got: "none yet")
        }
        await s.shot("renamed-workspace-notice", of: window)
    }

    /// Opens the title bar's branch menu, unfolds Local and opens the `›` of the workspace's branch `branch`.
    private static func openWorkspaceBranch(
        _ branch: String,
        of workspace: String,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        try await s.step("Click the branch in the title bar") {
            try s.user.press(try s.ui.titleBranch(in: window).button)
        } expect: {
            _ = try s.ui.menuItem("Local", in: window)
        }
        try await s.step("Click Local in the branch menu") {
            try s.user.press(try s.ui.menuItem("Local", in: window))
        } expect: {
            _ = try s.ui.menuItem(String(branch.split(separator: "/").first ?? ""), in: window)
        }
        let folders = branch.split(separator: "/").dropLast()
        for folder in folders {
            try await s.step("Click the folder \(folder)") {
                try s.user.press(try s.ui.menuItem(String(folder), in: window))
            } expect: {
                _ = try s.ui.menuItem(rowTitle(of: branch), in: window)
            }
        }
        try await s.step("Look at \(branch): in workspace \(workspace), with its ›") {
        } expect: {
            let row = try s.ui.menuItem(rowTitle(of: branch), in: window)
            try s.check(row.isAccessibilityEnabled(), "the row enabled", got: "disabled")
            let shown = GitLogBranchDeleteScenario.texts(in: row)
            try s.check(
                shown.contains("in workspace \(workspace)"),
                "the note “in workspace \(workspace)”",
                got: shown.joined(separator: ", ")
            )
        }
        try await clickWorkspaceBranch(branch, window: window, s: s)
    }

    /// Clicks the row of `branch` in the open branch menu: its `›` submenu opens beside it.
    private static func clickWorkspaceBranch(_ branch: String, window: NSWindow, s: ScenarioContext) async throws {
        try await s.step("Click \(branch) in the branch menu") {
            try s.user.press(try s.ui.menuItem(rowTitle(of: branch), in: window))
        } expect: {
            _ = try s.ui.menuItem("New branch from \(branch)…", in: window)
            _ = try s.ui.menuItem("Rename…", in: window)
            let menus = s.ui.views(in: window).count { $0 is PopupMenu }
            try s.check(menus == 2, "the branch menu and its submenu", got: "\(menus) menus")
        }
    }

    /// The title of the row of `branch` in the branch menu: its name in its folder.
    private static func rowTitle(of branch: String) -> String {
        String(branch.split(separator: "/").last ?? Substring(branch))
    }
}
#endif
