#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarState
import DrakkarUI
import Foundation

enum AnswerElsewhereScenario {
    static let scenario = Scenario(
        block: .workspaces,
        covers: ScenarioPaths(
            "Sources/DrakkarHost/Agents/PendingAsks/",
            "Sources/DrakkarHost/Agents/HookDelivery.swift",
            "Sources/DrakkarHost/Claude/PendingAsks/",
            "Sources/DrakkarHost/Claude/ClaudeHookReader.swift",
            "Sources/DrakkarHost/Claude/ClaudeHostAdapter.swift",
            "Sources/DrakkarHost/HostEngine+Hooks.swift",
            "Sources/DrakkarHost/HostEngine+Peer.swift",
            "Sources/DrakkarHost/Notices/AgentNotices.swift",
            "Sources/DrakkarModel/Agents/PendingAsk.swift",
            "Sources/DrakkarModel/Agents/PendingAsk+Listed.swift",
            "Sources/DrakkarModel/Agents/PendingAsk+Words.swift",
            "Sources/DrakkarModel/Agents/PendingAskAnswer.swift",
            "Sources/DrakkarModel/Agents/HookRoute.swift",
            "Sources/DrakkarModel/Agents/HookLimits.swift",
            "Sources/DrakkarModel/Claude/Hooks/ClaudeHookSettings.swift",
            "Sources/DrakkarProtocol/Agents/PendingAskCalls.swift",
            "Sources/DrakkarState/Agents/PendingAsksStore.swift",
            "Sources/Drakkar/Debug/Scenarios/ScenarioAnswerer.swift",
        ).adding(Scenarios.agentNotices),
        summary:
            "A second client of the app's engine answers what claude asks. Out of sight: Allow takes needs you and its "
            + "notice while the command still runs, Deny ends the turn; a background subagent's question, which its terminal "
            + "does not show, goes on at Allow before any hook of it, Deny refuses its command alone, Go to tab "
            + "leaves the question to the terminal, where y answers it. In sight: a subagent's question is in the "
            + "terminal at once with no notice; y and Esc in the terminal close the ask for the client. The client goes away: "
            + "the question it held shows in the terminal"
    ) { s in
        let stage = try await stage(s)
        try await answeredOutOfSight(stage)
        try await subagentAnsweredOutOfSight(stage)
        try await subagentLeftToTheTerminal(stage)
        try await answeredInTheTerminal(stage)
        try await clientGone(stage)
    }

    private static func stage(_ s: ScenarioContext) async throws -> AnswerElsewhereStage {
        try await s.prepare("claude keeps its registry of sessions where this Drakkar reads it") {
            let config = s.root.home.appending(path: "claude", directoryHint: .isDirectory).path(percentEncoded: false)
            var settings = s.app.store.settings
            settings.agentPaths[.claude] = try FakeClaude.program(
                at: s.root.url.appending(path: "registered-claude"),
                variables: ["CLAUDE_CONFIG_DIR": config]
            )
            await s.app.store.appSettings.save(settings)
        }
        let tabs = try await QuitBusyScenario.twoClaudeTabs(in: "shop", s: s)
        try await s.prepare("The user looks at the window") { AgentStatusScenario.look(at: tabs.project, s: s) }
        return try await AnswerElsewhereStage(s, window: tabs.window, project: tabs.project, agent: tabs.claudes[0])
    }

    private static func answeredOutOfSight(_ stage: AnswerElsewhereStage) async throws {
        let s = stage.s
        let long = "hold ../pushed"
        let allowed = try await stage.askOutOfSight("run \(long)", about: long)
        try ScenarioCheckFailure.requireEqual(allowed.title, "Claude wants to run a command", "what the client reads")
        try stage.requireScreen(FakeClaude.question(long))
        try await stage.answer(.allow, to: allowed) {
            try stage.requireScreen(FakeClaude.running(long))
            try stage.requireStatus(.working)
        }
        try await s.step("The command ends") {
            try stage.open("pushed")
        } expect: {
            try stage.requireScreen(FakeClaude.ran(long))
            try stage.requireStatus(.done)
        }
        let denied = try await stage.askOutOfSight("run git push", about: "git push")
        try await stage.answer(.deny, to: denied) {
            let answer = try stage.screen(after: "run git push")
            try s.check(answer.contains(FakeClaude.interrupted), "the turn over", got: s.tail(answer))
            try stage.requireStatus(.idle)
        }
    }

    private static func subagentAnsweredOutOfSight(_ stage: AnswerElsewhereStage) async throws {
        let s = stage.s
        let long = "hold ../tested"
        let allowed = try await stage.askOutOfSight("child \(long)", about: long)
        try ScenarioCheckFailure.requireEqual(
            allowed.title,
            "Claude’s subagent wants to run a command",
            "what the client reads"
        )
        try stage.requireNotOnScreen(FakeClaude.question(long))
        try await stage.answer(.allow, to: allowed) {
            try stage.requireScreen(FakeClaude.running(long))
            try stage.requireStatus(.waiting(agents: 1))
        }
        try await s.step("The subagent's command ends") {
            try stage.open("tested")
        } expect: {
            try stage.requireScreen(FakeClaude.ran(long))
            try stage.requireStatus(.done)
        }
        let line = "child git fetch"
        let denied = try await stage.askOutOfSight(line, about: "git fetch")
        try await stage.answer(.deny, to: denied) {
            let answer = try stage.screen(after: line)
            try s.check(
                answer.contains(FakeClaude.refused) && answer.contains(FakeClaude.reply) && !answer.contains("ended."),
                "the command refused and the turn gone on",
                got: s.tail(answer)
            )
            try stage.requireStatus(.done)
        }
    }

    private static func subagentLeftToTheTerminal(_ stage: AnswerElsewhereStage) async throws {
        let s = stage.s
        let left = try await stage.askOutOfSight("child git push", about: "git push")
        await s.shot("subagent-asks", of: stage.window)
        try await s.step("Click Go to tab") {
            let notice = try stage.notice(about: "git push")
            try s.user.press(try s.ui.button("Go to tab", in: stage.window, inside: notice))
        } expect: {
            try s.check(stage.project.activeTab === stage.tab, "the agent's tab in front", got: "another")
            try s.requireTyping(into: stage.agent, in: stage.window)
            try stage.requireScreen(FakeClaude.question("git push"))
            try stage.requireStatus(.needsYou)
            try stage.answerer.requireClosed(left)
        }
        await s.shot("subagent-question-in-its-terminal", of: stage.window)
        try await answerYes(after: "child git push", ran: "git push", stage)

        let asked = stage.answerer.asks.count
        try await s.step("Write “child git pull” to the agent in sight") {
            s.user.type("child git pull\n", in: stage.window)
        } expect: {
            try stage.requireScreen(FakeClaude.question("git pull"))
            try stage.requireStatus(.needsYou)
            let ask = try s.found(stage.answerer.asks.dropFirst(asked).first, "the ask")
            try stage.answerer.requireClosed(ask)
        }
        try await stage.requireNoNotice()
        try await answerYes(after: "child git pull", ran: "git pull", stage)
    }

    private static func answeredInTheTerminal(_ stage: AnswerElsewhereStage) async throws {
        let s = stage.s
        let long = "hold ../built"
        let allowed = try await stage.askInSight("run \(long)", about: long)
        try await requireWaitTold(stage)
        try await s.step("Answer y in the terminal") {
            s.user.type("y\n", in: stage.window)
        } expect: {
            try stage.requireScreen(FakeClaude.running(long))
            try stage.answerer.requireClosed(allowed)
            try stage.requireStatus(.working)
        }
        var late: PendingAskOutcome?
        try await s.step("They allow it too, too late") {
            late = try await stage.answerer.answer(.allow, to: allowed)
        } expect: {
            try ScenarioCheckFailure.requireEqual(late, .alreadyAnswered, "what came of the answer")
        }
        try await s.step("The command ends") {
            try stage.open("built")
        } expect: {
            try stage.requireScreen(FakeClaude.ran(long))
            try stage.requireStatus(.done)
        }
        let denied = try await stage.askInSight("run git tag", about: "git tag")
        try await requireWaitTold(stage)
        try await s.step("Press Esc in the terminal") {
            s.user.pressInFocus("\u{1B}", [], in: stage.window)
            s.user.type("\n", in: stage.window)
        } expect: {
            let answer = try stage.screen(after: "run git tag")
            try s.check(answer.contains(FakeClaude.interrupted), "the turn over", got: s.tail(answer))
            try stage.answerer.requireClosed(denied)
            try stage.requireStatus(.idle)
        }
    }

    private static func clientGone(_ stage: AnswerElsewhereStage) async throws {
        let s = stage.s
        try await s.step("Press ⇧⌘] (Next Tab)") {
            try s.user.press("}", .command, in: stage.window)
        } expect: {
            try s.check(stage.project.activeTab !== stage.tab, "the other tab in front", got: "the agent's")
        }
        _ = try await stage.askOutOfSight("child git gc", about: "git gc")
        try stage.requireNotOnScreen(FakeClaude.question("git gc"))
        try await s.step("Who answers from elsewhere goes away") {
            await stage.answerer.leave()
        } expect: {
            try stage.requireScreen(FakeClaude.question("git gc"))
            try stage.requireStatus(.needsYou)
            _ = try stage.notice(about: "git gc")
        }
        try await stage.goToAgent()
        try await answerYes(after: "child git gc", ran: "git gc", stage)
    }

    /// Drakkar reads the registry a third of a second late: an answer faster than a person's would leave it a wait never seen.
    private static func requireWaitTold(_ stage: AnswerElsewhereStage) async throws {
        try await stage.s.step("Wait until claude's registry tells that it waits") {
        } expect: {
            let engine = stage.s.app.launched.thisMac.engine
            let status = await engine.liveStatus(ofSession: stage.agent.sessionID ?? "", by: .claude)
            try ScenarioCheckFailure.requireEqual(status, .waiting, "claude in its registry")
        }
    }

    private static func answerYes(after line: String, ran command: String, _ stage: AnswerElsewhereStage) async throws {
        let s = stage.s
        try await s.step("Answer y in the terminal") {
            s.user.type("y\n", in: stage.window)
        } expect: {
            let answer = try stage.screen(after: line)
            try s.check(answer.contains(FakeClaude.ran(command)), FakeClaude.ran(command), got: s.tail(answer))
            try stage.requireStatus(.done)
        }
    }
}
#endif
