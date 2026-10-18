import AppKit
import DrakkarCore
import DrakkarState
import DrakkarUI
import Foundation

/// A workspace's own edit of an agent file git ignores (`CLAUDE.md`): Review lists it under AGENT FILES,
/// apart from CHANGED FILES, and Carry agent files copies it into the main checkout with the notice
/// "Agent files updated: 1" (`Git.dc.html`, "Агентские файлы идут с merge").
enum AgentFilesScenario {
    static let file = "CLAUDE.md"
    static let original = "# Shop\n\n## Tests\n- Run the tests before you say done.\n"
    static let edited = "# Shop\n\n## Tests\n- Run the tests while you work.\n"

    static let scenario = Scenario(
        summary:
            "A workspace edits its own CLAUDE.md: Review lists it under AGENT FILES; Carry agent files takes it to main"
    ) { s in
        let repo = try await s.prepare("Make shop that keeps \(file) out of git, with a \(file)") {
            let repo = try await s.disk.makeGitRepository("shop")
            try await s.disk.commit("Ignore agent files", writing: [".gitignore": "CLAUDE.md\n.claude/\n"], in: repo)
            try s.disk.write(original, to: file, in: repo)
            return repo
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)

        var workspace: WorkspaceModel?
        try await s.step("Press ⌘N (claude in a new workspace)", within: .seconds(30)) {
            try s.user.press("n", .command, in: window)
        } expect: {
            let made = try s.found(project.workspaces.first, "a workspace", got: "none")
            try s.check(made.syncsAgentFiles, "its own agent files, synced", got: "not synced yet")
            try ScenarioCheckFailure.requireEqual(try s.disk.read(file, in: made.path), original, "its \(file)")
            workspace = made
        }
        let made = try s.found(workspace, "the new workspace")

        try await s.prepare("claude in the workspace edits its \(file)") {
            try s.disk.write(edited, to: file, in: made.path)
        }

        try await s.step("Press ⌘3 (Review of the workspace)") {
            try s.user.press("3", .command, in: window)
        } expect: {
            try s.check(project.mode == .review, "the Review mode", got: "\(project.mode)")
            _ = try s.ui.label("AGENT FILES", in: window)
            _ = try s.ui.button("Carry agent files", in: window)
            _ = try s.ui.changedFileRow(file, in: window)
            let diff = try s.ui.diffView(in: window)
            let shown = try s.found(diff.document, "a file in the diff")
            try ScenarioCheckFailure.requireEqual(shown.diff.change.path, file, "the file in the diff")
        }
        await s.shot("agent-files", of: window)

        var sawNotice = false
        try await s.step("Click Carry agent files") {
            try s.user.press(try s.ui.button("Carry agent files", in: window))
        } expect: {
            if !s.ui.labels("Agent files updated: 1", in: window).isEmpty { sawNotice = true }
            try ScenarioCheckFailure.requireEqual(try s.disk.read(file, in: repo), edited, "main's \(file)")
            try s.check(sawNotice, "the notice “Agent files updated: 1”", got: "none yet")
            try s.check(
                s.ui.labels("AGENT FILES", in: window).isEmpty,
                "AGENT FILES gone: nothing left to carry",
                got: "still shown"
            )
        }
        await s.shot("carried", of: window)

        try await deleteWithEdits(made, repo: repo, window: window, s: s)
    }

    static let editedAgain = "# Shop\n\n## Tests\n- Run the tests twice.\n"

    /// Delete of the workspace after its agent edited `CLAUDE.md` again: the edit is not carried, so LOST
    /// WITH IT lists it and Delete waits for "Delete this work too" (`ReviewHunkRollback.dc.html`).
    private static func deleteWithEdits(_ made: WorkspaceModel, repo: URL, window: NSWindow, s: ScenarioContext)
        async throws
    {
        try await s.prepare("claude in the workspace edits its \(file) again") {
            try s.disk.write(editedAgain, to: file, in: made.path)
        }

        try await s.step("Press ⌘1 (Workspaces)") {
            try s.user.press("1", .command, in: window)
        } expect: {
            _ = try s.ui.workspaceRow(made.name, in: window)
        }

        try await s.step("Right-click \(made.name)") {
            try s.user.rightClick(try s.ui.workspaceRow(made.name, in: window))
        } expect: {
            _ = try s.ui.menuItem("Delete workspace…", in: window)
        }

        try await s.step("Click Delete workspace…") {
            try s.user.press(try s.ui.menuItem("Delete workspace…", in: window))
        } expect: {
            let dialog = try s.ui.requireDialog("Delete workspace", in: window)
            _ = try s.ui.label("LOST WITH IT", in: window, inside: dialog)
            _ = try s.ui.label("1 agent file not carried to main: \(file)", in: window, inside: dialog)
            let tick = try s.ui.checkbox("Delete this work too", in: window, inside: dialog)
            try s.check(!tick.isOn, "“Delete this work too” off", got: "on")
            let run = try s.ui.button("Delete workspace", in: window, inside: dialog)
            try s.check(!run.isEnabled, "Delete workspace off until the tick", got: "enabled")
        }
        await s.shot("delete-agent-files", of: window)

        try await s.step("Tick Delete this work too and confirm", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog("Delete workspace", in: window)
            try s.user.press(try s.ui.checkbox("Delete this work too", in: window, inside: dialog))
            try s.user.press(try s.ui.button("Delete workspace", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog("Delete workspace", in: window) == nil, "the dialog closed", got: "still open")
            try s.check(!s.disk.exists(made.path), "the workspace folder gone", got: "it is still there")
            // Not carried: main keeps the version it took before.
            try ScenarioCheckFailure.requireEqual(try s.disk.read(file, in: repo), edited, "main's \(file)")
        }
    }
}
