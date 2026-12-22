#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

/// The icons of the Delete dialogs sit in the middle of their column, as the folder's does: the ⑂ of an agent's
/// copy inside the workspace and the ⚠ of LOST WITH IT, in the dialog of one repository and in that of a folder
/// of several.
///
/// Each icon is drawn on its own and its ink measured: the margins left and right of it match.
enum DeleteDialogIconsScenario {
    static let copyName = "agent-e5f6a7b"
    static let note = "notes.txt"
    static let rootName = "stores"

    static let scenario = Scenario(
        block: .workspaces,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/App/AppChrome.swift",
            "Sources/DrakkarUI/Review/DeleteDialog.swift",
            "Sources/DrakkarUI/Workspaces/GroupDeleteDialog.swift",
        ).adding(Scenarios.newWorkspace, Scenarios.deleteWorkspace),
        summary:
            "Delete of a workspace with a subagent's copy and an uncommitted file shows the ⑂ of the copy and the "
            + "⚠ of LOST WITH IT in the middle of the icon column, as the folder's; so does the ⚠ in the Delete of a "
            + "workspace of a folder of several repositories"
    ) { s in
        try await oneRepository(s: s)
        try await folderOfRepositories(s: s)
    }

    // MARK: - One repository

    private static func oneRepository(s: ScenarioContext) async throws {
        let repo = try await s.prepare("Make shop") {
            try await s.disk.makeGitRepository("shop")
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        let question = "Set up workspaces for shop?"

        try await s.step("Press ⌘N (claude in a new workspace)") {
            try s.user.press("n", .command, in: window)
        } expect: {
            _ = try s.ui.requireDialog(question, in: window)
        }
        var workspace: WorkspaceModel?
        try await s.step("Click Nothing to set up", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog(question, in: window)
            try s.user.press(try s.ui.button("Nothing to set up", in: window, inside: dialog))
        } expect: {
            let made = try s.found(project.workspaces.first, "a workspace", got: "none")
            let row = try s.ui.workspaceRow(made.name, in: window)
            try s.check(UIProbe.isOnScreen(row), "the \(made.name) row laid out", got: "not yet")
            workspace = made
        }
        let made = try s.found(workspace, "the new workspace")

        try await s.prepare("A subagent of its claude commits in a copy of \(made.name); claude leaves \(note)") {
            try await makeSubagentCopy(of: made, repo: repo, s: s)
            try s.disk.write("draft\n", to: note, in: made.path)
        }
        try await s.step("Right-click \(made.name)") {
            try s.user.rightClick(try s.ui.workspaceRow(made.name, in: window))
        } expect: {
            _ = try s.ui.menuItem("Delete workspace…", in: window)
        }
        try await s.step("Click Delete workspace…", within: .seconds(30)) {
            try s.user.press(try s.ui.menuItem("Delete workspace…", in: window))
        } expect: {
            let dialog = try s.ui.requireDialog("Delete workspace", in: window)
            _ = try s.ui.label("FIRST, THE AGENT WORKTREES IN IT", in: window, inside: dialog)
            _ = try s.ui.label("LOST WITH IT", in: window, inside: dialog)
            let fork = try icon(PathIconView.self, inRowOf: copyName, in: dialog, s: s)
            let warning = try icon(PathIconView.self, inRowOf: "1 uncommitted file in \(made.name)", in: dialog, s: s)
            let folder = try icon(IconView.self, inRowOf: "folder, all files in it", in: dialog, s: s)
            try requireCentred(folder, "the folder icon", s: s)
            try requireCentred(fork, "the ⑂ of \(copyName)", s: s)
            try requireCentred(warning, "the ⚠ of LOST WITH IT", s: s)
        }
        await s.shot("delete-workspace", of: window)
        try await cancel(window: window, s: s)
    }

    /// Adds a subagent's copy of `workspace` with a commit of its own, as Drakkar's `worktree-create` hook
    /// makes it at its fallback place: the marker names the workspace as its parent.
    private static func makeSubagentCopy(of workspace: WorkspaceModel, repo: URL, s: ScenarioContext) async throws {
        let copy = repo.appending(path: ".claude/worktrees/\(copyName)", directoryHint: .isDirectory)
        let branch = "drakkar/\(copyName)"
        try await s.disk.git(
            ["worktree", "add", "-q", "-b", branch, copy.path(percentEncoded: false), "HEAD"],
            in: workspace.path
        )
        let gitDir = try await s.disk.git(["rev-parse", "--path-format=absolute", "--git-dir"], in: copy)
        let marker = DrakkarWorktreeMarker(
            id: UUID(),
            projectRoot: repo.path(percentEncoded: false),
            name: copyName,
            branch: branch,
            base: try await s.disk.hash(in: workspace.path),
            parent: workspace.path.path(percentEncoded: false),
            parentBranch: workspace.branch,
            createdBy: .subagent,
            agentName: copyName
        )
        try marker.encoded().write(to: URL(filePath: gitDir).appending(path: DrakkarWorktreeMarker.fileName))
        try await s.disk.commit("Add the cart", writing: ["cart.txt": "cart\n"], in: copy)
    }

    // MARK: - A folder of repositories

    private static func folderOfRepositories(s: ScenarioContext) async throws {
        let root = try await s.prepare("Make \(rootName) without git, holding api and web") {
            var made: [URL] = []
            for name in ["api", "web"] {
                made.append(try await s.disk.makeGitRepository("\(rootName)/\(name)"))
            }
            return try s.found(made.first?.deletingLastPathComponent(), "the folder of the repositories")
        }
        var opened: NSWindow?
        try await s.step("Open \(rootName) as Finder hands a folder over") {
            s.user.openFromFinder(root)
        } expect: {
            let project = try s.ui.project(at: root)
            try s.check(project.repository.isMultiRepo, "\(rootName) read as several repositories", got: "no")
            opened = try s.ui.projectWindow(of: root)
        }
        let window = try s.found(opened, "the window of \(rootName)")
        let project = try s.ui.project(at: root)

        let title = "New workspace"
        try await s.step("Press ⌘N (New workspace)") {
            try s.user.press("n", .command, in: window)
        } expect: {
            _ = try s.ui.requireDialog(title, in: window)
        }
        try await s.step("Check api") {
            let dialog = try s.ui.requireDialog(title, in: window)
            try s.user.press(try MultiRepoWorkspaceScenario.projectRow("api", in: dialog, s: s))
        } expect: {
            let dialog = try s.ui.requireDialog(title, in: window)
            let create = try s.ui.button("Create workspace", in: window, inside: dialog)
            try s.check(create.isEnabled, "Create workspace on", got: "off")
        }
        var workspace: WorkspaceModel?
        try await s.step("Click Create workspace", within: .seconds(40)) {
            let dialog = try s.ui.requireDialog(title, in: window)
            try s.user.press(try s.ui.button("Create workspace", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog(title, in: window) == nil, "the form closed", got: "still open")
            let made = try s.found(project.workspaces.first { $0.record.groupID != nil }, "a workspace of the folder")
            try s.check(!project.isPreparing(made), "\(made.name) made", got: "still being made")
            let row = try s.ui.workspaceRow(made.name, in: window)
            try s.check(UIProbe.isOnScreen(row), "the \(made.name) row laid out", got: "not yet")
            workspace = made
        }
        let made = try s.found(workspace, "the new workspace")
        let group = try s.found(project.groups.workspaceGroup(of: made), "the record of \(made.name)")
        let api = try s.found(group.members.first, "api's worktree")

        try await s.prepare("claude leaves \(note) in api") {
            try s.disk.write("draft\n", to: note, in: api.worktree)
        }
        try await s.step("Right-click \(made.name)") {
            try s.user.rightClick(try s.ui.workspaceRow(made.name, in: window))
        } expect: {
            _ = try s.ui.menuItem("Delete workspace…", in: window)
        }
        try await s.step("Click Delete workspace…", within: .seconds(30)) {
            try s.user.press(try s.ui.menuItem("Delete workspace…", in: window))
        } expect: {
            let dialog = try s.ui.requireDialog("Delete workspace", in: window)
            _ = try s.ui.label("API", in: window, inside: dialog)
            _ = try s.ui.label("LOST WITH IT", in: window, inside: dialog)
            let warning = try icon(PathIconView.self, inRowOf: "1 uncommitted file in api", in: dialog, s: s)
            try requireCentred(warning, "the ⚠ of LOST WITH IT", s: s)
        }
        await s.shot("delete-group-workspace", of: window)
        try await cancel(window: window, s: s)
    }

    // MARK: - Checks

    private static func cancel(window: NSWindow, s: ScenarioContext) async throws {
        try await s.step("Click Cancel") {
            let dialog = try s.ui.requireDialog("Delete workspace", in: window)
            try s.user.press(try s.ui.button("Cancel", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog("Delete workspace", in: window) == nil, "the dialog closed", got: "still open")
        }
    }

    /// The icon of the dialog row whose text starts with `text`.
    private static func icon<Icon: NSView>(
        _ type: Icon.Type,
        inRowOf text: String,
        in dialog: NSView,
        s: ScenarioContext
    ) throws -> Icon {
        let label = try s.found(
            UIProbe.subtree(dialog).first {
                !$0.isHiddenOrHasHiddenAncestor && ($0 as? NSTextField)?.stringValue.hasPrefix(text) == true
            },
            "the row “\(text)…”",
            got: UIProbe.subtree(dialog).compactMap { ($0 as? NSTextField)?.stringValue }.joined(separator: " | ")
        )
        return try s.found(
            label.superview?.subviews.lazy.compactMap { $0 as? Icon }.first,
            "an icon in the row “\(text)…”"
        )
    }

    /// Requires the ink of `view`, drawn on its own, to leave as much room left of it as right of it.
    private static func requireCentred(_ view: NSView, _ name: String, s: ScenarioContext) throws {
        let margins = try s.found(inkMargins(of: view), "\(name) drawn", got: "no ink")
        try s.check(
            abs(margins.left - margins.right) <= 0.5,
            "\(name) centred in its \(view.bounds.width)-point column",
            got: "\(margins.left) pt left of it, \(margins.right) pt right"
        )
    }

    /// The room left and right of the ink of `view` as it draws itself, in points.
    private static func inkMargins(of view: NSView) -> (left: CGFloat, right: CGFloat)? {
        guard view.bounds.width > 0, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            return nil
        }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        var columns: [Int] = []
        for x in 0..<bitmap.pixelsWide {
            let inked = (0..<bitmap.pixelsHigh).contains { y in
                (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.25
            }
            if inked { columns.append(x) }
        }
        guard let first = columns.first, let last = columns.last else { return nil }
        let scale = CGFloat(bitmap.pixelsWide) / view.bounds.width
        return (CGFloat(first) / scale, CGFloat(bitmap.pixelsWide - 1 - last) / scale)
    }
}
#endif
