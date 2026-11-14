#if DEBUG
import AppKit
import DrakkarCore
import DrakkarState
import DrakkarUI
import Foundation

/// The claude of a workspace is about to edit a file of the main checkout: Drakkar's `PreToolUse` hook
/// refuses it with the reason claude reads, and lets an edit in the workspace through; the main
/// checkout's claude edits there freely.
///
/// The stand-in claude sends the hook itself (`edit <tool> <path>` in `Scripts/fake-claude.sh`), with the
/// pane's hook address, token and agent id, so the whole path runs: HookServer, the edit scope, the
/// reply. The scenario's repository lies in a temporary folder, writable to agents but for the
/// project's own folders.
enum EditScopeScenario {
    static let file = "checkout.txt"

    static let scenario = Scenario(
        block: .mcp,
        covers: ScenarioPaths(
            "Sources/DrakkarHost/Agents/EditScopes.swift",
            "Sources/DrakkarHost/Agents/EditScopeFacts.swift",
            "Sources/DrakkarHost/Agents/EditScopeCheck.swift",
            "Sources/DrakkarHost/Claude/EditGuard.swift",
            "Sources/DrakkarServices/HookServer/HookServer.swift",
            "Sources/DrakkarState/Agents/AgentPlacements.swift",
            "Sources/DrakkarModel/Worktrees/AgentEditScope.swift",
        ).adding(Scenarios.tabs, Scenarios.newWorkspace),
        summary:
            "The main checkout's claude may write \(file) in the main checkout; the claude of a new workspace is "
            + "refused that write with “outside workspace … read-only from here”, and one outside any temporary folder, "
            + "and may write \(file) in its own folder"
    ) { s in
        let repo = try await s.prepare("Make the repository shop on main") {
            try await s.disk.makeGitRepository("shop")
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        let inMain = repo.appending(path: file).path(percentEncoded: false)

        var mainClaude: PaneModel?
        try await s.step("Choose File › New Claude Tab", within: .seconds(30)) {
            try s.user.choose("File", "New Claude Tab", in: window)
        } expect: {
            let pane = try s.runningClaude(in: project)
            try s.requireTyping(into: pane, in: window)
            mainClaude = pane
        }
        let main = try s.found(mainClaude, "the main checkout's claude")
        try await s.step("The main checkout's claude writes \(file) there", within: .seconds(30)) {
            s.user.type("edit Write \(inMain)\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: main)
            try s.check(screen.contains(FakeClaude.editAllowed), "the write allowed", got: s.tail(screen))
        }

        let (workspace, pane) = try await MergeToolScenario.claudeInNewWorkspace(
            window: window,
            project: project,
            s: s
        )
        let name = workspace.name
        try await s.step("The workspace's claude writes \(file) in the main checkout", within: .seconds(30)) {
            s.user.type("edit Write \(inMain)\n", in: window)
        } expect: {
            // The reason is one long line, wrapped by the terminal.
            let screen = try s.ui.screen(of: pane).replacingOccurrences(of: "\n", with: "")
            try s.check(screen.contains(FakeClaude.editRefused), "the write refused", got: s.tail(screen))
            try s.check(screen.contains("outside workspace \(name)"), "the reason names \(name)", got: s.tail(screen))
            try s.check(screen.contains("read-only from here"), "the reason says read-only", got: s.tail(screen))
        }
        // Only the hook is sent: nothing is written there.
        let elsewhere = "/Users/Shared/drakkar-edit-scope/\(file)"
        try await s.step("The workspace's claude writes \(file) outside any temporary folder", within: .seconds(30)) {
            s.user.type("edit Write \(elsewhere)\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: pane).replacingOccurrences(of: "\n", with: "")
            try s.check(
                screen.contains("\(elsewhere) is outside workspace \(name)"),
                "the write refused",
                got: s.tail(screen)
            )
        }
        let inWorkspace = workspace.path.appending(path: file).path(percentEncoded: false)
        try await s.step("The workspace's claude writes \(file) in its own folder", within: .seconds(30)) {
            s.user.type("edit Write \(inWorkspace)\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: pane)
            try s.check(screen.contains(FakeClaude.editAllowed), "the write allowed", got: s.tail(screen))
        }
    }
}
#endif
