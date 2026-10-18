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
            "⌘N asks Set up workspaces for shop?, Nothing to set up makes it; the workspace edits its own CLAUDE.md: "
            + "Review lists it under AGENT FILES; Carry agent files takes it to main"
    ) { s in
        let repo = try await s.prepare("Make shop that keeps \(file) out of git, with a \(file)") {
            let repo = try await s.disk.makeGitRepository("shop")
            try await s.disk.commit("Ignore agent files", writing: [".gitignore": "CLAUDE.md\n.claude/\n"], in: repo)
            try s.disk.write(original, to: file, in: repo)
            return repo
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)

        try await s.step("Press ⌘N (claude in a new workspace)") {
            try s.user.press("n", .command, in: window)
        } expect: {
            // Never set up: the first New workspace asks first. git ignores nothing new workspaces miss,
            // only the agent files, which they get.
            let dialog = try s.ui.requireDialog(question, in: window)
            let missing = s.ui.views(in: window).compactMap { $0 as? NSTextField }.filter {
                $0.isDescendant(of: dialog) && $0.stringValue.hasPrefix("Not copied yet")
            }
            try s.check(missing.isEmpty, "no “Not copied yet” line", got: missing.map(\.stringValue).joined())
        }

        var workspace: WorkspaceModel?
        try await s.step("Click Nothing to set up", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog(question, in: window)
            try s.user.press(try s.ui.button("Nothing to set up", in: window, inside: dialog))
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
    }

    /// The question before the first workspace of a project never set up.
    private static let question = "Set up workspaces for shop?"
}
