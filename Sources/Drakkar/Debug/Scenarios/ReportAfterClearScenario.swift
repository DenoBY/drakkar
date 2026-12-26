#if DEBUG
import AppKit
import DrakkarCore
import DrakkarHost
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

enum ReportAfterClearScenario {
    static let scenario = Scenario(
        block: .mcp,
        covers: ScenarioPaths(
            "Sources/DrakkarModel/Agents/AgentRequester.swift",
            "Sources/DrakkarState/Agents/AgentRuns+WorkspaceHolds.swift",
            "Sources/DrakkarHost/Agents/WorkspaceWork.swift",
            "Sources/DrakkarHost/Agents/EngineWork.swift",
            "Sources/DrakkarHost/Workspaces/WorktreeMarkers.swift",
            "Scripts/fake-claude.sh",
        ).adding(Scenarios.tabs, Scenarios.newWorkspace),
        summary:
            "claude in main creates the workspace cart; the user clears it by accident with /clear, goes on with its "
            + "conversation from Sessions in a second tab and closes the cleared one: cart's report wakes the second "
            + "tab; with that tab closed too cart's next report waits, and ⇧⌘T brings the conversation back and tells "
            + "it"
    ) { s in
        let repo = try await s.prepare("Make the repository shop on main") {
            try await s.disk.makeGitRepository("shop")
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        let creator = try await MergeSafetyScenario.claudeInMain(window: window, project: project, s: s)
        let clearedTab = try s.found(project.tab(of: creator), "the creator's tab")
        let asked = try s.found(creator.sessionID, "the creator's session")
        try await s.prepare("The user gives claude a task (UserPromptSubmit); its transcript is on disk") {
            WorkspaceWaitScenario.send(.userPromptSubmit, from: creator, s: s)
            let claude = ClaudeFolders(root: s.root.home.appending(path: "claude", directoryHint: .isDirectory))
            try WorkspaceScenario.writeTranscript(asked, cwd: repo, in: claude)
        }

        var child: PaneModel?
        try await s.step("claude calls create_workspaces for cart", within: .seconds(30)) {
            let task = #"{"tasks":[{"task":"Add a cart","name":"cart","type":"feature"}]}"#
            s.user.type("mcp \(DrakkarMCPTools.createWorkspaces) \(task)\n", in: window)
        } expect: {
            let cart = try s.found(
                project.workspaces.first { $0.record.createdBy == .agent },
                "the child workspace cart"
            )
            child = try s.found(project.tabs(for: cart).first?.agentPane, "cart's claude")
            try ScenarioCheckFailure.requireEqual(creator.holdingWorkspaces, 1, "workspaces holding the creator")
        }
        let cartAgent = try s.found(child, "cart's claude")

        try await s.prepare("The user types /clear by accident (Stop, SessionEnd, SessionStart); cart's claude works") {
            WorkspaceWaitScenario.send(.userPromptSubmit, from: cartAgent, s: s)
            WorkspaceWaitScenario.send(.stop, from: creator, s: s)
            WorkspaceWaitScenario.send(.sessionEnd, from: creator, reason: "clear", s: s)
            WorkspaceWaitScenario.send(
                .sessionStart,
                from: creator,
                session: UUID().uuidString.lowercased(),
                source: "clear",
                s: s
            )
        }
        try await s.step("Press ⌘2 (Sessions)") {
            try s.user.press("2", .command, in: window)
        } expect: {
            _ = try s.ui.sessionButton("Continue", in: window)
        }
        var second: (tab: TabModel, agent: PaneModel)?
        try await s.step("Click Continue: the conversation goes on in a second tab", within: .seconds(30)) {
            try s.user.press(try s.ui.sessionButton("Continue", in: window))
        } expect: {
            let tab = try s.found(project.activeTab, "a tab in front")
            try s.check(tab !== clearedTab, "a second tab", got: "the cleared one")
            let agent = try s.found(tab.agentPane, "claude in it")
            try ScenarioCheckFailure.requireEqual(agent.sessionID, asked, "its session")
            try s.check(try s.ui.screen(of: agent).contains(FakeClaude.banner), "the stand-in up", got: "not yet")
            try s.requireTyping(into: agent, in: window)
            second = (tab, agent)
        }
        let (secondTab, resumed) = try s.found(second, "the second tab and its claude")
        try await s.step("claude's session goes on") {
            s.user.type("start\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: resumed)
            try s.check(screen.contains(FakeClaude.context), "its SessionStart answered", got: screen)
            try ScenarioCheckFailure.requireEqual(creator.holdingWorkspaces, 0, "workspaces holding the cleared claude")
        }

        try await s.step("Click the cleared tab in the tab strip") {
            try s.user.press(try AgentStatusScenario.stripTab(clearedTab, of: project, in: window, s: s))
        } expect: {
            try s.check(project.activeTab === clearedTab, "the cleared tab in front", got: "another tab")
            try s.requireTyping(into: creator, in: window)
        }
        try await s.step("Press ⌘W", within: .seconds(30)) {
            try s.user.press("w", .command, in: window)
        } expect: {
            try s.check(!project.openTabs.contains { $0 === clearedTab }, "the cleared tab closed", got: "still open")
        }
        try await s.step("Click the second tab in the tab strip") {
            try s.user.press(try AgentStatusScenario.stripTab(secondTab, of: project, in: window, s: s))
        } expect: {
            try s.check(project.activeTab === secondTab, "the second tab in front", got: "another tab")
            try s.requireTyping(into: resumed, in: window)
        }

        try await s.prepare("The user goes on with the conversation (UserPromptSubmit)") {
            WorkspaceWaitScenario.send(.userPromptSubmit, from: resumed, s: s)
        }
        try await s.step("claude's turn ends: its Stop hook waits for cart's report") {
            s.user.type("stop\n", in: window)
        } expect: {
            try s.check(s.app.store.agentRuns.waitsForReports(resumed), "the hook waiting", got: "not waiting")
        }
        try await s.prepare("claude ends its turn while cart's claude works (Stop)") {
            WorkspaceWaitScenario.send(.stop, from: resumed, s: s)
        }
        try await s.step("Look at the second tab's row") {
        } expect: {
            _ = try s.ui.label("waiting · 1 workspace", in: window)
        }
        try await s.prepare("Claude Code takes its time to wake claude; cart's claude finishes its task (Stop)") {
            await WorkspaceWaitScenario.slowReportWakes(s: s)
            WorkspaceWaitScenario.send(.stop, from: cartAgent, message: "Cart added; 12 tests pass.", s: s)
        }
        try await s.step("Look at the second tab's terminal") {
        } expect: {
            let screen = try s.ui.screen(of: resumed)
            try s.check(
                screen.contains(FakeClaude.woken) && screen.contains("Workspace cart finished:")
                    && screen.contains("Cart added; 12 tests pass."),
                "the conversation that created cart woken with its report",
                got: screen
            )
            try ScenarioCheckFailure.requireEqual(
                resumed.displayStatus,
                AgentStatus.waiting(agents: 0, workspaces: 1),
                "its status before the wake"
            )
        }
        await s.shot("report-in-second-tab", of: window)

        try await s.prepare("The woken claude ends its turn (UserPromptSubmit, Stop)") {
            WorkspaceWaitScenario.send(.userPromptSubmit, from: resumed, s: s)
            WorkspaceWaitScenario.send(.stop, from: resumed, s: s)
        }
        try await s.step("Look at the second tab") {
        } expect: {
            try ScenarioCheckFailure.requireEqual(resumed.displayStatus, AgentStatus.done, "its claude's status")
        }
        try await s.step("Press ⌘W: the conversation is open nowhere", within: .seconds(30)) {
            try s.user.press("w", .command, in: window)
        } expect: {
            try s.check(!project.openTabs.contains { $0 === secondTab }, "the second tab closed", got: "still open")
        }
        try await s.prepare("The user continues cart, and its claude finishes again (UserPromptSubmit, Stop)") {
            await workAndFinish(cartAgent, saying: "Prices fixed too.", s: s)
        }
        var back: PaneModel?
        try await s.step("Press ⇧⌘T", within: .seconds(30)) {
            try s.user.press("t", [.command, .shift], in: window)
        } expect: {
            let agent = try s.found(project.activeTab?.agentPane, "claude in the tab in front")
            try ScenarioCheckFailure.requireEqual(agent.sessionID, asked, "its session")
            try s.check(try s.ui.screen(of: agent).contains(FakeClaude.banner), "the stand-in up", got: "not yet")
            try s.requireTyping(into: agent, in: window)
            back = agent
        }
        let returned = try s.found(back, "the claude that came back")
        try await s.step("claude's session goes on: it is told what it missed") {
            s.user.type("start\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: returned)
            try s.check(
                screen.contains("Workspace cart finished:") && screen.contains("Prices fixed too."),
                "the report it missed in its context",
                got: screen
            )
        }
    }

    @MainActor
    private static func workAndFinish(_ agent: PaneModel, saying message: String, s: ScenarioContext) async {
        WorkspaceWaitScenario.send(.userPromptSubmit, from: agent, s: s)
        // The prompt queues the count that sees the agent at work: a turn over before it is no work to report.
        for _ in 1...2 { await s.app.launched.thisMac.engine.waitForQueued() }
        WorkspaceWaitScenario.send(.stop, from: agent, message: message, s: s)
    }
}
#endif
