#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

enum CodexTrustScenario {
    private static let question = "Trust this folder?"
    private static let banner = "Fake codex"

    static let scenario = Scenario(
        block: .workspaces,
        covers: ScenarioPaths(
            "Sources/DrakkarHost/Codex/AgentFiles/",
            "Sources/DrakkarHost/Codex/Server/CodexLiveSource.swift",
            "Sources/DrakkarModel/Agents/AgentTurn.swift",
            "Sources/DrakkarState/Agents/AgentRuns+Start.swift",
            "Sources/DrakkarState/Agents/ProjectStore+AgentText.swift",
            "Scripts/fake-codex.py",
        ),
        summary: "Codex has no answer about the folder: its tab asks Trust this folder? and needs the user, a note of "
            + "Review stays there and answers nothing; Down and ↵ go on without trust, and the next tab does not ask; "
            + "in another project ↵ trusts it; a workspace an agent makes in a third runs Codex without a question",
        otherAgents: [.codex]
    ) { s in
        let (refused, trusted, made) = try await s.prepare("Make three repositories Codex was never told of") {
            let home = s.root.url.appending(path: "home/.codex", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
            try Data("{}".utf8).write(to: home.appending(path: "fake-trust.json"))
            return (
                try await s.disk.makeGitRepository("backend"), try await s.disk.makeGitRepository("shop"),
                try await s.disk.makeGitRepository("cart")
            )
        }

        let window = try await s.openProject(refused)
        let project = try s.ui.project(at: refused)
        let codex = try await ask(in: project, window: window, s: s)
        await s.shot("codex-trust-question", of: window)
        let review = try s.found(s.app.store.reviews?.store(for: project), "its review")
        try await s.step("Send Codex a note of Review") {
            review.review(project.main)
            _ = review.notebook.addNote(
                path: "README.md",
                line: 1,
                onRemovedLine: false,
                code: "backend",
                text: "1",
                at: ReviewNotesPlace(copy: project.main)
            )
            await review.notebook.sendNotes(to: codex)
        } expect: {
            try s.check(review.notebook.notesMarkdown != nil, "the note kept in Review", got: "taken")
            try requireScreen(question, of: codex, s: s)
        }
        try await s.step("Press Down") {
            try s.requireTyping(into: codex, in: window)
            s.user.pressInFocus(String(Arrow.down), [], in: window)
        } expect: {
            try requireScreen("› 2. Continue without trust", of: codex, s: s)
        }
        try await s.step("Press ↵", within: .seconds(30)) {
            s.user.pressInFocus("\r", [], in: window)
        } expect: {
            try requireScreen(banner, of: codex, s: s)
            try s.check(codex.displayStatus != .needsYou, "a started Codex", got: codex.statusWord)
        }
        try await requireTrust("untrusted", of: codex, window: window, s: s)
        let next = try await CodexTabScenario.open(.codex, banner: banner, in: project, window: window, s: s)
        try await requireTrust("untrusted", of: next, window: window, s: s)

        let shopWindow = try await s.openProject(trusted)
        let shop = try s.ui.project(at: trusted)
        let trusting = try await ask(in: shop, window: shopWindow, s: s)
        try await s.step("Press ↵", within: .seconds(30)) {
            try s.requireTyping(into: trusting, in: shopWindow)
            s.user.pressInFocus("\r", [], in: shopWindow)
        } expect: {
            try requireScreen(banner, of: trusting, s: s)
        }
        try await requireTrust("trusted", of: trusting, window: shopWindow, s: s)

        let cartWindow = try await s.openProject(made)
        let cart = try s.ui.project(at: made)
        let (workspace, _) = try await MergeToolScenario.claudeInNewWorkspace(window: cartWindow, project: cart, s: s)
        var child: PaneModel?
        try await s.step("claude makes a workspace with Codex in it", within: .seconds(30)) {
            let task = #"{"tasks":[{"task":"Add a cart","name":"cart","type":"feature","agent":"codex"}]}"#
            s.user.type("mcp \(DrakkarMCPTools.createWorkspaces) \(task)\n", in: cartWindow)
        } expect: {
            let made = try s.found(
                cart.workspaces.first { $0 !== workspace && $0.record.createdBy == .agent },
                "the workspace cart"
            )
            let pane = try s.found(cart.tabs(for: made).first?.agentPane, "its agent")
            try ScenarioCheckFailure.requireEqual(pane.kind, .codex, "its agent")
            try requireScreen("Fake codex: ", of: pane, s: s)
            child = pane
        }
        let quiet = try s.found(child, "the Codex of cart")
        let screen = try s.ui.screen(of: quiet)
        try s.check(!screen.contains(question), "no question", got: s.tail(screen))
    }

    private static func ask(in project: ProjectStore, window: NSWindow, s: ScenarioContext) async throws -> PaneModel {
        let codex = try await CodexTabScenario.open(.codex, banner: question, in: project, window: window, s: s)
        try await s.step("Look at the tab that asks") {
        } expect: {
            try requireScreen(PathKey.real(project.project.root), of: codex, s: s)
            try requireScreen("› 1. Trust and continue", of: codex, s: s)
            try CodexTabScenario.requireStatus(.needsYou, of: codex, s: s)
            try ScenarioCheckFailure.requireEqual(codex.statusWord, "needs you", "its word")
            try ScenarioCheckFailure.requireEqual(codex.activity, "Asks you · \(question)", "what it asks")
        }
        return codex
    }

    private static func requireTrust(
        _ trust: String,
        of codex: PaneModel,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        try await s.step("Ask Codex what it knew of the folder as it started") {
            try s.requireTyping(into: codex, in: window)
            s.user.type("trust\n", in: window)
        } expect: {
            try requireScreen("Trust: \(trust)", of: codex, s: s)
        }
    }

    private static func requireScreen(_ text: String, of pane: PaneModel, s: ScenarioContext) throws {
        let screen = try s.ui.screen(of: pane)
        try s.check(screen.contains(text), "“\(text)” in the pane", got: s.tail(screen))
    }
}
#endif
