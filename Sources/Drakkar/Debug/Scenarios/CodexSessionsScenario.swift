#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

enum CodexSessionsScenario {
    static let scenario = Scenario(
        block: .sessions,
        covers: ScenarioPaths(
            "Sources/DrakkarModel/Codex/Sessions/",
            "Sources/DrakkarHost/Codex/CodexSessions.swift",
            "Sources/DrakkarHost/Codex/Server/CodexShortServer.swift",
            "Sources/DrakkarHost/Agents/MachineSessions.swift",
            "Sources/DrakkarState/Project/AgentCopies/",
            "Scripts/fake-codex.py",
        ),
        summary:
            "a worktree Codex adds beside the repository stands under its tab; Codex's session is listed under ⌘2 with "
            + "its branchless row, opens as a transcript with its command, takes a new name and goes on in a tab; the "
            + "help with setup starts the main agent, Codex, with its request sent",
        otherAgents: [.codex]
    ) { s in
        let repo = try await s.prepare("Make shop") { try await s.disk.makeGitRepository("shop") }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        let codex = try await CodexTabScenario.open(.codex, banner: "Fake codex", in: project, window: window, s: s)
        try await copyBesideRepository(codex, repo: repo, project: project, window: window, s: s)
        try await listedAndRead(window: window, s: s)
        try await renamedAndContinued(codex, project: project, window: window, s: s)
        try await helpsWithSetup(project: project, window: window, s: s)
    }

    private static let add = "git worktree add -b beside ../beside"
    private static let name = "Copy for the cart"

    private static func copyBesideRepository(
        _ codex: PaneModel,
        repo: URL,
        project: ProjectStore,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        try await s.step("Codex asks to run \(add)") {
            s.user.type("run \(add)\n", in: window)
        } expect: {
            try CodexTabScenario.requireStatus(.needsYou, of: codex, s: s)
        }
        try await s.prepare("The command makes its worktree") {
            let beside = repo.deletingLastPathComponent().appending(path: "beside", directoryHint: .isDirectory)
            _ = try await s.disk.git(
                ["worktree", "add", "-q", "-b", "beside", beside.path(percentEncoded: false)],
                in: repo
            )
        }
        try await s.step("Answer y") {
            s.user.type("y\n", in: window)
        } expect: {
            try CodexTabScenario.requireStatus(.done, of: codex, s: s)
            let tab = try s.found(project.tab(of: codex), "Codex's tab")
            let copy = try s.found(project.agentWorktrees.values.joined().first, "the copy among the agents'")
            try ScenarioCheckFailure.requireEqual(copy.folderName, "beside", "the copy")
            try s.check(project.agentCopies.ownerTab(of: copy) === tab, "it under Codex's tab", got: "elsewhere")
            try ScenarioCheckFailure.requireEqual(copy.ownerName, "Codex", "whose copy it is")
        }
        await s.shot("codex-copy", of: window)
        try await s.step("Type /exit") {
            s.user.type("/exit\n", in: window)
        } expect: {
            try s.check(codex.exit != nil, "Codex ended", got: "running")
        }
    }

    private static func listedAndRead(window: NSWindow, s: ScenarioContext) async throws {
        try await s.step("Press ⌘2 (Sessions)") {
            try s.user.press("2", .command, in: window)
        } expect: {
            _ = try s.ui.label("1 of 1", in: window)
            _ = try s.ui.drawnRow("run \(add)", inListLabeled: "Sessions", in: window)
            _ = try s.ui.sessionButton("View", in: window)
        }
        await s.shot("codex-session-listed", of: window)
        try await s.step("Click View") {
            try s.user.press(try s.ui.sessionButton("View", in: window))
        } expect: {
            try s.check(s.ui.transcript(in: window) != nil, "the transcript on screen", got: s.ui.summary(of: window))
        }
        try await s.step("Press ⌘F in the transcript and type “\(add)”") {
            try s.user.press("f", .command, in: window)
            s.user.type(add, in: window)
        } expect: {
            let transcript = try s.found(s.ui.transcript(in: window), "the transcript")
            try ScenarioCheckFailure.requireEqual(transcript.matchCount, 3, "matches of “\(add)”")
        }
        await s.shot("codex-session-open", of: window)
        try await s.step("Press Esc and click ‹ Sessions") {
            s.user.pressInFocus("\u{1B}", [], in: window)
            try s.user.press(try s.ui.sessionButton("Back to sessions (Esc)", in: window))
        } expect: {
            _ = try s.ui.sessionButton("Rename", in: window)
        }
    }

    private static func renamedAndContinued(
        _ codex: PaneModel,
        project: ProjectStore,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        try await s.step("Click Rename") {
            try s.user.press(try s.ui.sessionButton("Rename", in: window))
        } expect: {
            try s.check(window.firstResponder is NSTextView, "the name focused", got: "\(s.ui.focus(in: window))")
        }
        try await s.step("Type a name and press Return") {
            s.user.type("\(name)\n", in: window)
        } expect: {
            _ = try s.ui.drawnRow(name, inListLabeled: "Sessions", in: window)
        }
        let session = try s.found(codex.sessionID, "its session")
        try await s.step("Click Continue", within: .seconds(30)) {
            try s.user.press(try s.ui.sessionButton("Continue", in: window))
        } expect: {
            let pane = try s.found(project.activeTab?.agentPane, "a tab in front")
            try ScenarioCheckFailure.requireEqual(pane.kind, .codex, "its agent")
            try ScenarioCheckFailure.requireEqual(pane.sessionID, session, "its session")
            let screen = try s.ui.screen(of: pane)
            try s.check(screen.contains(session), "the session in the pane", got: s.tail(screen))
        }
        await s.shot("codex-session-continued", of: window)
    }

    private static func helpsWithSetup(project: ProjectStore, window: NSWindow, s: ScenarioContext) async throws {
        try await s.prepare("Make Codex the main agent") {
            var settings = s.app.store.settings
            settings.chosenMainAgent = .codex
            await s.app.store.appSettings.save(settings)
        }
        try await s.step("Ask for help with the workspace setup", within: .seconds(30)) {
            project.tabState.startSetupAssistant(prompt: "Set up the workspaces")
        } expect: {
            let pane = try s.found(project.activeTab?.agentPane, "a tab in front")
            try ScenarioCheckFailure.requireEqual(pane.kind, .codex, "its agent")
            let screen = try s.ui.screen(of: pane)
            try s.check(
                screen.contains("Fake codex: Set up the workspaces"),
                "an answer to the request",
                got: s.tail(screen)
            )
        }
        await s.shot("codex-setup-help", of: window)
    }
}
#endif
