#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

/// A workspace the user renamed and deleted leaves nothing behind for the next one: its creator hears it was deleted,
/// while its branch waits in the trash a new one of its name is refused naming it, Undo brings it back under the user's
/// name, and once the trash is purged a new workspace takes a folder of its own and goes by its own name in the sidebar
/// and in `list_workspaces`.
enum WorkspaceNameReuseScenario {
    static let old = "blocks"
    static let renamed = "blocks-constructor"
    static let new = "preview"

    static let scenario = Scenario(
        block: .workspaces,
        covers: ScenarioPaths(
            "Sources/DrakkarState/Project/ProjectStore+Worktrees.swift",
            "Sources/DrakkarState/Project/Groups/WorkspaceGroups+Records.swift",
            "Sources/DrakkarState/Project/Groups/ProjectStore+PlainRootRows.swift",
            "Sources/DrakkarState/Project/Setup/WorkspaceSetups+Run.swift",
            "Sources/DrakkarState/Project/Setup/WorkspaceSetups.swift",
            "Sources/DrakkarState/App/TrashKeeper.swift",
            "Sources/DrakkarState/Project/Creation/ProjectStore+ChildWorkspaces.swift",
            "Sources/DrakkarModel/MCP/WorkspaceCreationWords.swift",
            "Sources/DrakkarModel/Worktrees/WorkspaceReport.swift",
            "Sources/DrakkarHost/Agents/WorkspaceWork.swift",
            "Sources/DrakkarHost/HostEngine+Work.swift",
            "Sources/Drakkar/Debug/Scenarios/MultiRepoMCPScenario+Settings.swift",
            "Scripts/fake-claude.sh",
        ).adding(Scenarios.newWorkspace, Scenarios.deleteWorkspace),
        summary:
            "claude in a folder of api and web makes \(old) with create_workspaces; the user renames it "
            + "\(renamed) and deletes it; create_workspaces for \(old) again is refused naming \(renamed) kept in "
            + "the trash for Undo, claude's Stop hook hears \(renamed) was deleted before its agent reported, and "
            + "Undo brings it back as \(renamed); deleted again and purged, the "
            + "\(new) create_workspaces makes takes another folder and is \(new) in the sidebar and list_workspaces"
    ) { s in
        let root = try await s.prepare("Make ivroshe without git, holding api and web") {
            var made: [URL] = []
            for project in ["api", "web"] {
                made.append(try await s.disk.makeGitRepository("ivroshe/\(project)"))
            }
            return try s.found(made.first?.deletingLastPathComponent(), "the folder of the repositories")
        }
        var opened: NSWindow?
        try await s.step("Open ivroshe as Finder hands a folder over") {
            s.user.openFromFinder(root)
        } expect: {
            let project = try s.ui.project(at: root)
            try s.check(project.repository.isMultiRepo, "several repositories", got: "\(project.repository)")
            opened = try s.ui.projectWindow(of: root)
        }
        let window = try s.found(opened, "the window of ivroshe")
        let project = try s.ui.project(at: root)

        var mainClaude: PaneModel?
        try await s.step("Click New claude tab", within: .seconds(30)) {
            try s.user.press(try s.ui.button("New claude tab", in: window))
        } expect: {
            let pane = try s.runningClaude(in: project)
            try s.requireTyping(into: pane, in: window)
            mainClaude = pane
        }
        let main = try s.found(mainClaude, "the folder's claude")

        let first = try await create(old, main: main, project: project, window: window, s: s)
        let folder = first.path
        try await rename(first, window: window, s: s)
        try await delete(renamed, project: project, window: window, s: s)
        try await focus(main, project: project, window: window, s: s)
        try await s.step("claude asks create_workspaces for \(old) again", within: .seconds(30)) {
            // Another task: the same call again would get the workspace it made, as a retry does.
            let task =
                #"{"tasks":[{"task":"Blocks again","name":"\#(old)","type":"feature","projects":["api","web"]}]}"#
            s.user.type("mcp \(DrakkarMCPTools.createWorkspaces) \(task)\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: main).replacingOccurrences(of: "\n", with: "")
            try s.check(
                screen.contains(
                    "Branch feature/\(old) in api belongs to workspace \(renamed), deleted moments ago and kept in the "
                        + "trash for the user's Undo for "
                ),
                "the refusal naming \(renamed) in the trash",
                got: s.tail(screen)
            )
            try s.check(
                !project.workspaces.contains { $0.name == old || $0.name == renamed },
                "nothing made",
                got: "\(project.workspaces.map(\.name))"
            )
        }
        try await s.step("claude's turn ends: its Stop hook hears \(renamed) was deleted, not that it failed") {
            s.user.type("stop\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: main).replacingOccurrences(of: "\n", with: "")
            try s.check(
                screen.contains("Workspace \(renamed) was deleted before its agent reported."),
                "the creator woken with the deletion",
                got: s.tail(screen)
            )
            try s.check(!screen.contains("ended in error"), "no error report", got: s.tail(screen))
        }
        try await s.step("Click Undo", within: .seconds(40)) {
            try s.user.press(try s.ui.button("Undo", in: window))
        } expect: {
            _ = try s.ui.workspaceRow(renamed, in: window)
            try s.check(
                project.workspaces.contains { $0.name == renamed && MultiRepoScenario.same($0.path, folder) },
                "\(renamed) back at its folder",
                got: "\(project.workspaces.map(\.name))"
            )
        }

        try await s.prepare("Undo lasts 3 s") { s.app.store.trashUndoWindow = .seconds(3) }
        try await delete(renamed, project: project, window: window, s: s)
        let api = root.appending(path: "api", directoryHint: .isDirectory)
        try await s.step("Wait for the trash to be purged", within: .seconds(40)) {
        } expect: {
            let branch = try await s.disk.git(["branch", "--list", "feature/\(old)"], in: api)
            try s.check(branch.isEmpty, "feature/\(old) gone with the purge", got: branch)
        }

        let second = try await create(new, main: main, project: project, window: window, s: s)
        try s.check(
            !MultiRepoScenario.same(second.path, folder),
            "\(new) made in a folder of its own",
            got: "\(second.path)"
        )
        try await s.step("Look at the sidebar") {
        } expect: {
            _ = try s.ui.workspaceRow(new, in: window)
            try s.check(
                (try? s.ui.workspaceRow(renamed, in: window)) == nil,
                "no row \(renamed)",
                got: "\(project.workspaces.map(\.name))"
            )
        }
        try await MultiRepoMCPScenario.clickFolderRow(main: main, project: project, window: window, s: s)
        try await s.step("claude asks list_workspaces", within: .seconds(30)) {
            s.user.type("mcp \(DrakkarMCPTools.listWorkspaces) {}\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: main).replacingOccurrences(of: "\n", with: "")
            let answer = screen.components(separatedBy: "mcp \(DrakkarMCPTools.listWorkspaces)").last ?? ""
            try s.check(answer.contains(#""workspace":"\#(new)""#), "\(new) listed", got: s.tail(screen))
            try s.check(!answer.contains(renamed), "no \(renamed) listed", got: s.tail(screen))
        }
    }

    /// The folder's claude makes `name` of api and web with `create_workspaces`.
    static func create(
        _ name: String,
        main: PaneModel,
        project: ProjectStore,
        window: NSWindow,
        s: ScenarioContext
    ) async throws -> WorkspaceModel {
        try await focus(main, project: project, window: window, s: s)
        let before = Set(project.workspaces.map { ObjectIdentifier($0) })
        var made: WorkspaceModel?
        try await s.step("claude asks create_workspaces for \(name) in api and web", within: .seconds(40)) {
            let task = #"{"tasks":[{"task":"Blocks","name":"\#(name)","type":"feature","projects":["api","web"]}]}"#
            s.user.type("mcp \(DrakkarMCPTools.createWorkspaces) \(task)\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: main).replacingOccurrences(of: "\n", with: "")
            try s.check(screen.contains(#""workspace":"\#(name)""#), "the answer naming \(name)", got: s.tail(screen))
            let workspace = try s.found(
                project.workspaces.first { !before.contains(ObjectIdentifier($0)) && $0.groupID != nil },
                "a new workspace of several repositories",
                got: "\(project.workspaces.map(\.name))"
            )
            try s.check(!project.isPreparing(workspace), "\(name) made", got: "still being made")
            try s.check(workspace.name == name, "it goes by \(name)", got: workspace.name)
            _ = try s.ui.workspaceRow(name, in: window)
            made = workspace
        }
        return try s.found(made, "the workspace \(name)")
    }

    /// Brings the folder's claude in front with the keyboard in it.
    static func focus(_ main: PaneModel, project: ProjectStore, window: NSWindow, s: ScenarioContext)
        async throws
    {
        if project.activeTab?.agentPane !== main {
            try await MultiRepoMCPScenario.clickFolderRow(main: main, project: project, window: window, s: s)
        }
        guard (try? s.requireTyping(into: main, in: window)) == nil else { return }
        try await s.step("Click the folder's claude") {
            window.makeFirstResponder(try s.ui.terminal(of: main))
        } expect: {
            try s.requireTyping(into: main, in: window)
        }
    }

    /// Rename… in the row's menu, `name` typed.
    static func rename(
        _ workspace: WorkspaceModel,
        to name: String = renamed,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        try await s.step("Right-click the \(workspace.name) row") {
            try s.user.rightClick(try s.ui.workspaceRow(workspace.name, in: window))
        } expect: {
            _ = try s.ui.menuItem("Rename…", in: window)
        }
        try await s.step("Click Rename…") {
            try s.user.press(try s.ui.menuItem("Rename…", in: window))
        } expect: {
            let editing = window.firstResponder as? NSTextView
            try s.check(editing?.isFieldEditor == true, "the name field editing", got: "\(String(describing: editing))")
        }
        try await s.step("Type \(name) and press Return") {
            s.user.type("\(name)\n", in: window)
        } expect: {
            _ = try s.ui.workspaceRow(name, in: window)
            try s.check(workspace.name == name, "renamed", got: workspace.name)
        }
    }

    /// Delete workspace… in the row's menu, confirmed.
    static func delete(
        _ name: String,
        project: ProjectStore,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        let title = "Delete workspace"
        try await s.step("Right-click the \(name) row") {
            try s.user.rightClick(try s.ui.workspaceRow(name, in: window))
        } expect: {
            _ = try s.ui.menuItem("Delete workspace…", in: window)
        }
        try await s.step("Click Delete workspace…", within: .seconds(30)) {
            try s.user.press(try s.ui.menuItem("Delete workspace…", in: window))
        } expect: {
            _ = try s.ui.requireDialog(title, in: window)
        }
        try await s.step("Confirm the deletion", within: .seconds(40)) {
            let dialog = try s.ui.requireDialog(title, in: window)
            let plain = try? s.ui.button("Delete workspace", in: window, inside: dialog)
            try s.user.press(try plain ?? s.ui.button("Delete anyway", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog(title, in: window) == nil, "the dialog closed", got: "still open")
            try s.check((try? s.ui.workspaceRow(name, in: window)) == nil, "no row \(name)", got: "the row")
            _ = try s.ui.label("\(name) deleted", in: window)
        }
    }
}
#endif
