#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

/// A command claude removes: it stays in its field and keeps running until the user's Allow.
extension WorkspaceSettingsScenario {
    /// The head of the box over a teardown claude removed on this Mac.
    private static let removedTeardown = "The agent removed the teardown. This applies only after you allow it."
    /// The head of the box over a setup claude changed and a teardown it removed.
    private static let changedAndRemoved =
        "The agent changed the setup and removed the teardown. This applies only after you allow it:"

    /// Runs the removals in a project of its own.
    ///
    /// claude removes the teardown with `save_workspace_settings`; its field still has it, a workspace deleted
    /// meanwhile runs it when the trash is emptied, and after Allow the next one does not. Then, in
    /// `.drakkar/workspace/workspace.json`, claude changes the setup and removes the teardown: git sees the changed
    /// setup, the teardown stays in the file, and Allow takes it out.
    static func removedCommands(s: ScenarioContext) async throws {
        let repo = try await s.prepare("Make halt, a repository of its own") {
            try await s.disk.makeGitRepository("halt")
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        let mark = repo.appending(path: "teardown-ran")
        let teardown = "touch '\(mark.path(percentEncoded: false))'"
        try await s.prepare("Set up halt with a teardown; Undo lasts 3 s") {
            let shown = project.settings.snapshot()
            try s.check(
                project.settings.saveWorkspaceSettings(setup: nil, teardown: teardown, copy: shown.copy, shown: shown),
                "the teardown saved",
                got: "refused"
            )
            project.settings.markWorkspaceSetupAnswered()
            s.app.store.trashUndoWindow = .seconds(3)
            s.ui.exposeSwiftUIAccessibility()
        }
        let kept = try await newWorkspace(project: project, window: window, s: s)
        let pane = try s.found(project.tabState.tab(for: kept)?.agentPane, "the workspace's claude pane")
        try await s.step("Wait for that claude to start", within: .seconds(30)) {
        } expect: {
            _ = try s.found(pane.command?.environment, "the claude pane's environment")
        }

        try await s.prepare("That claude calls save_workspace_settings with an empty teardown") {
            let reply = try await callTool(
                WorkspaceSettingsMCPTools.saveWorkspaceSettings,
                ["teardown": ""],
                as: pane,
                s: s
            )
            try s.check(reply.contains("keeps running until the user's Allow"), "that it keeps running", got: reply)
        }
        try await openSheet(in: window, s: s)
        try await s.step("Look at the box and the Teardown field") {
        } expect: {
            try requireSheet(removedTeardown, in: window, s: s)
            try s.check(!s.ui.showsText("Teardown · removed", in: window), "no list in the box", got: "a line")
            let editors = s.ui.accessibleElements(in: window).compactMap { $0.object as? NSTextView }
            try s.check(
                editors.contains { $0.string == teardown },
                "the old teardown in its field",
                got: editors.map(\.string).joined(separator: " | ")
            )
            let field = try s.found(editors.first { $0.string == teardown }, "the Teardown field")
            let manager = try s.found(field.layoutManager, "its layout")
            let container = try s.found(field.textContainer, "its container")
            manager.ensureLayout(for: container)
            let used = manager.usedRect(for: container).height
            try s.check(
                used <= field.visibleRect.height + 1,
                "the whole command visible in its field",
                got: "\(used) of text in \(field.visibleRect.height) shown"
            )
        }
        await s.shot("removed-teardown", of: window)
        try await pressDone(in: window, s: s)

        let first = try await deleteNewWorkspace(project: project, repo: repo, window: window, s: s)
        try await s.step("Wait for Undo to end: the teardown still runs", within: .seconds(30)) {
        } expect: {
            try s.check(s.disk.exists(mark), "the mark the teardown leaves", got: "none")
            try s.check(!s.disk.exists(first), "the folder erased", got: "still in the trash")
        }

        try await openSheet(in: window, s: s)
        try await s.step("Click Allow") {
            try s.user.press(try s.ui.accessibleButton("Allow", in: window))
        } expect: {
            try s.check(!s.ui.showsText(removedTeardown, in: window), "the yellow box gone", got: "still there")
            let settings = project.settings.snapshot()
            try s.check(settings.pending == nil, "nothing waiting", got: "still waiting")
            try s.check(settings.teardown == nil, "no teardown", got: settings.teardown ?? "")
        }
        try await pressDone(in: window, s: s)
        try FileManager.default.removeItem(at: mark)

        let second = try await deleteNewWorkspace(project: project, repo: repo, window: window, s: s)
        try await s.step("Wait for Undo to end: no teardown runs now", within: .seconds(30)) {
        } expect: {
            try s.check(!s.disk.exists(second), "the folder erased", got: "still in the trash")
            try s.check(!s.disk.exists(mark), "no mark", got: "the teardown ran")
        }
        try await mixInProjectFile(project: project, repo: repo, pane: pane, window: window, s: s)
    }

    /// claude changes the setup and removes the teardown in the committed `.drakkar/workspace/workspace.json`.
    private static func mixInProjectFile(
        project: ProjectStore,
        repo: URL,
        pane: PaneModel,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        let file = WorkspaceConfig.relativePath
        let config = { try WorkspaceConfig.decode(Data(try s.disk.read(file, in: repo).utf8)) }
        try await s.prepare("Commit .drakkar/workspace/workspace.json with a setup and a teardown") {
            try await s.disk.commit(
                "Set up",
                writing: [file: #"{"setup": "touch .old", "teardown": "touch .bye"}"#],
                in: repo
            )
        }
        try await s.prepare("That claude changes the setup and removes the teardown") {
            let reply = try await callTool(
                WorkspaceSettingsMCPTools.saveWorkspaceSettings,
                ["setup": "touch .new", "teardown": ""],
                as: pane,
                s: s
            )
            try s.check(
                reply.contains("nothing to commit for it yet"),
                "that the removal is not in the file",
                got: reply
            )
        }
        try await s.step("Look at the file and git status") {
        } expect: {
            let status = try await s.disk.porcelainStatus(of: repo)
            try s.check(status.contains(file), "the file changed for git", got: status)
            let read = try config()
            try ScenarioCheckFailure.requireEqual(read.setup, "touch .new", "the setup in the file")
            try ScenarioCheckFailure.requireEqual(read.teardown, "touch .bye", "the teardown in the file")
        }
        try await openSheet(in: window, showing: changedAndRemoved, s: s)
        try await s.step("Look at the box") {
        } expect: {
            try requireSheet("Teardown · removed", in: window, s: s)
        }
        await s.shot("mix-in-file", of: window)
        try await s.step("Click Allow") {
            try s.user.press(try s.ui.accessibleButton("Allow", in: window))
        } expect: {
            try s.check(!s.ui.showsText(changedAndRemoved, in: window), "the yellow box gone", got: "still there")
            let read = try config()
            try ScenarioCheckFailure.requireEqual(read.setup, "touch .new", "the setup in the file")
            try s.check(read.teardown == nil, "no teardown in the file", got: read.teardown ?? "")
            let settings = project.settings.snapshot()
            try s.check(settings.pending == nil && settings.isApproved, "allowed", got: "still waiting")
        }
        await s.shot("mix-allowed", of: window)
    }

    private static func pressDone(in window: NSWindow, s: ScenarioContext) async throws {
        try await s.step("Click Done") {
            try s.user.press(try s.ui.accessibleButton("Done", in: window))
        } expect: {
            try s.check(!s.ui.showsText("Only you see these settings.", in: window), "the sheet closed", got: "open")
        }
    }

    /// ⌘N: a new workspace, set up, with its row on screen.
    private static func newWorkspace(
        project: ProjectStore,
        window: NSWindow,
        s: ScenarioContext
    ) async throws -> WorkspaceModel {
        let known = Set(project.workspaces.map(\.path))
        var made: WorkspaceModel?
        try await s.step("Press ⌘N (claude in a new workspace)", within: .seconds(30)) {
            try s.user.press("n", .command, in: window)
        } expect: {
            let workspace = try s.found(project.workspaces.first { !known.contains($0.path) }, "the new workspace")
            try s.check(!project.isPreparing(workspace), "the workspace set up", got: "still preparing")
            let row = try s.ui.workspaceRow(workspace.name, in: window)
            try s.check(UIProbe.isOnScreen(row), "the \(workspace.name) row laid out", got: "not yet")
            made = workspace
        }
        return try s.found(made, "the new workspace")
    }

    /// With the sheet open and the agent's setup edited, a new workspace asks "Run this setup?" about the
    /// agent's text; Allow saves the user's edit, closes the question and that workspace runs the edit, the
    /// replaced text never approved.
    static func questionFollowsAllow(s: ScenarioContext) async throws {
        let repo = try await s.prepare("Make quest, a repository of its own") {
            try await s.disk.makeGitRepository("quest")
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        let agentSetup = "touch agent-ran"
        try await s.prepare("Nothing to set up yet; the accessibility tree a screen reader would use") {
            project.settings.markWorkspaceSetupAnswered()
            s.ui.exposeSwiftUIAccessibility()
        }
        let first = try await newWorkspace(project: project, window: window, s: s)
        let pane = try s.found(project.tabState.tab(for: first)?.agentPane, "the workspace's claude pane")
        try await s.step("Wait for that claude to start", within: .seconds(30)) {
        } expect: {
            _ = try s.found(pane.command?.environment, "the claude pane's environment")
        }
        try await s.prepare("That claude calls save_workspace_settings with a setup") {
            let reply = try await callTool(
                WorkspaceSettingsMCPTools.saveWorkspaceSettings,
                ["setup": agentSetup],
                as: pane,
                s: s
            )
            try s.check(reply.contains("Saved on this Mac."), "that it saved", got: reply)
        }
        try await openSheet(in: window, s: s)
        // SwiftUI puts the editor's text view in the window a pass after the sheet shows.
        try await s.step("Look at the Setup field") {
        } expect: {
            _ = try setupEditor(in: window, s: s)
        }
        try await s.step("Click the Setup field") {
            try s.user.focus(try setupEditor(in: window, s: s))
        } expect: {
            let editor = try setupEditor(in: window, s: s)
            try s.check(window.firstResponder === editor, "the Setup field focused", got: s.ui.focus(in: window))
        }
        try await s.step("Type its own second command") {
            s.user.type(" ; touch mine-ran", in: window)
        } expect: {
            try requireSheet("Your edit: Allow saves it", in: window, s: s)
        }
        let question = "Run this setup?"
        let known = Set(project.workspaces.map(\.path))
        let asked = try s.found(project.settings.snapshot().approvable, "the commands asked about")
        try await s.prepare("Meanwhile an agent's request makes a workspace") {
            await project.creations.newWorkspace(agent: .claude)
        }
        var made: WorkspaceModel?
        try await s.step("Look at the question over the sheet") {
        } expect: {
            _ = try s.ui.requireDialog(question, in: window)
            made = try s.found(project.workspaces.first { !known.contains($0.path) }, "the new workspace")
        }
        let workspace = try s.found(made, "the new workspace")
        try await s.step("Click Allow", within: .seconds(30)) {
            try s.user.press(try s.ui.accessibleButton("Allow", in: window))
        } expect: {
            try s.check(s.ui.dialog(question, in: window) == nil, "the question closed", got: "still open")
            try s.check(project.setups.approval == nil, "no question left", got: "one")
            let ran = workspace.path.appending(path: "mine-ran")
            try s.check(s.disk.exists(ran), "the user's edit ran", got: "not yet")
            let stored = try await storedPreferences(s)
            try s.check(!stored.approvedCommands.contains(asked), "the replaced text not approved", got: "approved")
        }
    }

    /// Makes a workspace and deletes it, as the user does.
    ///
    /// - Returns: Its folder in the trash, gone once the teardown had its turn.
    private static func deleteNewWorkspace(
        project: ProjectStore,
        repo: URL,
        window: NSWindow,
        s: ScenarioContext
    ) async throws -> URL {
        let workspace = try await newWorkspace(project: project, window: window, s: s)
        let name = workspace.name
        try await s.step("Right-click the \(name) row") {
            try s.user.rightClick(try s.ui.workspaceRow(name, in: window))
        } expect: {
            _ = try s.ui.menuItem("Delete workspace…", in: window)
        }
        try await s.step("Click Delete workspace…") {
            try s.user.press(try s.ui.menuItem("Delete workspace…", in: window))
        } expect: {
            _ = try s.ui.requireDialog("Delete workspace", in: window)
        }
        var trashed: URL?
        try await s.step("Confirm the deletion", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog("Delete workspace", in: window)
            try s.user.press(try TeardownAtPurgeScenario.confirmButton(in: dialog, window: window, s: s))
        } expect: {
            try s.check(!s.disk.exists(workspace.path), "the worktree folder gone", got: "it is still there")
            trashed = try TeardownAtPurgeScenario.trashEntry(of: workspace, repo: repo, s: s)
            _ = try s.found(trashed, "the trashed folder")
        }
        return try s.found(trashed, "the trashed folder")
    }
}
#endif
