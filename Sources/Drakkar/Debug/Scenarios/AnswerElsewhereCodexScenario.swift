#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarState
import DrakkarUI
import Foundation

enum AnswerElsewhereCodexScenario {
    static let scenario = Scenario(
        block: .workspaces,
        covers: ScenarioPaths(
            "Sources/DrakkarHost/Agents/PendingAsks/",
            "Sources/DrakkarHost/Codex/PendingAsks/",
            "Sources/DrakkarHost/Codex/Server/",
            "Sources/DrakkarHost/Codex/CodexHookReader.swift",
            "Sources/DrakkarHost/Codex/CodexHostAdapter.swift",
            "Sources/DrakkarHost/Codex/AgentFiles/CodexScripts.swift",
            "Sources/DrakkarHost/HostEngine+Peer.swift",
            "Sources/DrakkarHost/Notices/AgentNotices.swift",
            "Sources/DrakkarModel/Agents/PendingAsk.swift",
            "Sources/DrakkarModel/Agents/PendingAsk+Words.swift",
            "Sources/DrakkarModel/Agents/PendingAskAnswer.swift",
            "Sources/DrakkarModel/Agents/TerminalKey.swift",
            "Sources/DrakkarModel/Codex/Hooks/CodexHookEvent.swift",
            "Sources/DrakkarProtocol/Agents/AgentViewCalls.swift",
            "Sources/DrakkarProtocol/Agents/PendingAskCalls.swift",
            "Sources/DrakkarState/Agents/AgentRuns+Typing.swift",
            "Sources/DrakkarState/Agents/PendingAsksStore.swift",
            "Sources/DrakkarTerminal/TerminalEvent.swift",
            "Sources/DrakkarTerminal/TerminalInput.swift",
            "Sources/DrakkarTerminal/TerminalView+Keyboard.swift",
            "Sources/Drakkar/Debug/Scenarios/ScenarioAnswerer.swift",
            "Scripts/fake-codex.sh",
            "Scripts/fake-codex.py",
        ).adding(Scenarios.agentNotices),
        summary:
            "A second client of the app's engine answers what Codex asks. Out of sight: Allow takes needs you and its "
            + "notice, Deny ends the turn; y in the window closes the ask for the client. Allow for a subagent opens the "
            + "tab's window again without its old question: the same tab, name and status, and it takes the next prompt; "
            + "with a letter left at the prompt the window stays. The menu of a plan: ↓ leaves the ask open, 3 and 1 "
            + "close it once and 1 starts the turn; the client starts a plan and the window opens again. The client "
            + "goes away: the ask is let go, and y answers it in the window",
        otherAgents: [.codex]
    ) { s in
        let stage = try await stage(s)
        try await answeredOutOfSight(stage)
        try await subagentAnswered(stage)
        try await textLeftInTheWindow(stage)
        try await planAnsweredInTheWindow(stage)
        try await planStartedElsewhere(stage)
        try await clientGone(stage)
    }

    private static func stage(_ s: ScenarioContext) async throws -> AnswerElsewhereStage {
        let repo = try await s.prepare("Make shop") { try await s.disk.makeGitRepository("shop") }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        let codex = try await CodexTabScenario.open(.codex, banner: "Fake codex", in: project, window: window, s: s)
        _ = try await CodexTabScenario.open(.claude, banner: FakeClaude.banner, in: project, window: window, s: s)
        try await s.prepare("The user looks at the window") { AgentStatusScenario.look(at: project, s: s) }
        return try await AnswerElsewhereStage(s, window: window, project: project, agent: codex)
    }

    private static func answeredOutOfSight(_ stage: AnswerElsewhereStage) async throws {
        let s = stage.s
        let allowed = try await stage.askOutOfSight("run git push", about: "git push")
        try ScenarioCheckFailure.requireEqual(allowed.title, "Codex wants to run a command", "what the client reads")
        await s.shot("codex-asks-out-of-sight", of: stage.window)
        try await stage.answer(.allow, to: allowed) {
            try stage.requireScreen("Ran git push.")
            try stage.requireStatus(.done)
        }
        let denied = try await stage.askOutOfSight("run git tag", about: "git tag")
        try await stage.answer(.deny, to: denied) {
            try stage.requireScreen("Interrupted.")
            try stage.requireStatus(.idle)
        }
        try await stage.goToAgent()
        let answered = try await stage.askInSight("run git fetch", about: "git fetch")
        try await s.step("Answer y in the window") {
            s.user.type("y\n", in: stage.window)
        } expect: {
            try stage.answerer.requireClosed(answered)
            try stage.requireScreen("Ran git fetch.")
            try stage.requireStatus(.done)
        }
    }

    private static func subagentAnswered(_ stage: AnswerElsewhereStage) async throws {
        let s = stage.s
        let (name, tabs) = (stage.project.tabState.title(of: stage.tab), stage.project.openTabs.count)
        try await waitForPromptThatFollowsDone(stage)
        let ask = try await stage.askInSight("child ls", about: "ls")
        try await stage.answer(.allow, to: ask) {
            try stage.requireScreen("Child ran ls.")
            try requireNewWindow(after: "child ls", stage)
            try stage.requireStatus(.done)
        }
        await s.shot("codex-window-opened-again", of: stage.window)
        try await s.step("Write “hello” to the new window") {
            s.user.type("hello\n", in: stage.window)
        } expect: {
            try stage.requireScreen("Fake codex: hello")
            try stage.requireStatus(.done)
            try s.check(stage.agent.exit == nil, "a running agent", got: "ended")
            try ScenarioCheckFailure.requireEqual(stage.project.tabState.title(of: stage.tab), name, "the tab's name")
            try ScenarioCheckFailure.requireEqual(stage.project.openTabs.count, tabs, "the tabs")
            let ended = s.ui.labels("Session ended", in: stage.window)
            try s.check(ended.isEmpty, "no “Session ended”", got: "one")
        }
    }

    private static func textLeftInTheWindow(_ stage: AnswerElsewhereStage) async throws {
        let s = stage.s
        let line = "child once ../asks pwd"
        try await waitForPromptThatFollowsDone(stage)
        try await s.step("Write “\(line)”") {
            s.user.type(line + "\n", in: stage.window)
        } expect: {
            try stage.requireStatus(.working)
        }
        var ask: PendingAsk?
        try await s.step("Type h; then the subagent asks") {
            s.user.type("h", in: stage.window)
            try stage.open("asks")
        } expect: {
            try stage.requireStatus(.needsYou)
            ask = try stage.answerer.openAsk(about: "pwd")
        }
        try await stage.answer(.allow, to: try s.found(ask, "the ask")) {
            try stage.requireScreen("Child ran pwd.")
            try stage.requireStatus(.done)
        }
        try await s.step("Wait longer than a window takes to open again") {
            try await Task.sleep(for: .seconds(2))
        } expect: {
            try requireSameWindow(after: line, stage)
        }
        try await s.step("Type i and Return: the old question takes the line") {
            s.user.type("i\n", in: stage.window)
        } expect: {
            try stage.requireScreen("Closed an old question: Allow pwd?")
        }
        try await waitForPromptThatFollowsDone(stage)
        try await s.step("Write “hello again”: nothing is left in the window") {
            s.user.type("hello again\n", in: stage.window)
        } expect: {
            try stage.requireScreen("Fake codex: hello again")
            try requireNewWindow(after: "hello again", stage)
            try stage.requireStatus(.done)
        }
    }

    private static func planAnsweredInTheWindow(_ stage: AnswerElsewhereStage) async throws {
        let s = stage.s
        let stayed = try await plan("Tidy the shop", stage)
        try await s.step("Press ↓ in “Implement this plan?”") {
            s.user.pressInFocus(String(Arrow.down), [], in: stage.window)
        } expect: {
            // On the window's own connection, so what the key sent came before.
            _ = try await s.app.store.machines.thisMac.client.pendingAsk(stayed.id)
            let open = try stage.answerer.openAsk(about: "Tidy the shop")
            try ScenarioCheckFailure.requireEqual(open.id, stayed.id, "the ask")
        }
        try await s.step("Press 3 (No, stay in Plan mode)") {
            s.user.type("3", in: stage.window)
        } expect: {
            try stage.answerer.requireClosed(stayed)
            try stage.requireNotOnScreen("Stays in Plan mode.")
        }
        try await s.step("Press Return, which the stand-in waits for") {
            s.user.type("\n", in: stage.window)
        } expect: {
            try stage.requireScreen("Stays in Plan mode.")
        }
        let started = try await plan("Paint the shop", stage)
        try await s.step("Press 1 (Yes), then Return") {
            s.user.type("1\n", in: stage.window)
        } expect: {
            let answer = try stage.screen(after: "Implement this plan?")
            try s.check(answer.contains("Fake codex: Implement the plan."), "the turn of the plan", got: s.tail(answer))
            try stage.answerer.requireClosed(started)
            try stage.requireStatus(.done)
        }
    }

    private static func planStartedElsewhere(_ stage: AnswerElsewhereStage) async throws {
        let ask = try await plan("Sell the shop", stage)
        try ScenarioCheckFailure.requireEqual(ask.title, "Codex has a plan", "what the client reads")
        try await stage.answer(.startPlan(mode: nil), to: ask) {
            let answer = try stage.screen(after: "Implement this plan?")
            try stage.s.check(
                answer.contains("Fake codex: Implement the plan."),
                "the turn of the plan",
                got: stage.s.tail(answer)
            )
            try requireNewWindow(after: "plan Sell the shop", stage)
            try stage.requireStatus(.done)
        }
    }

    private static func clientGone(_ stage: AnswerElsewhereStage) async throws {
        let s = stage.s
        let ask = try await stage.askInSight("run git gc", about: "git gc")
        try await s.step("Who answers from elsewhere goes away") {
            await stage.answerer.leave()
        } expect: {
            let held = try? await s.app.store.machines.thisMac.client.pendingAsk(ask.id)
            try s.check(held == nil, "the ask let go", got: "still held")
            try stage.requireStatus(.needsYou)
        }
        try await s.step("Answer y in the window") {
            s.user.type("y\n", in: stage.window)
        } expect: {
            try stage.requireScreen("Ran git gc.")
            try stage.requireStatus(.done)
        }
    }

    // MARK: - Parts

    private static func waitForPromptThatFollowsDone(_ stage: AnswerElsewhereStage) async throws {
        try await stage.s.step("Wait for the prompt") {
        } expect: {
            let screen = try stage.s.ui.screen(of: stage.agent)
            let last = screen.split(separator: "\n").last?.trimmingCharacters(in: .whitespaces)
            try stage.s.check(last == "›", "the prompt", got: stage.s.tail(screen))
        }
    }

    private static func plan(_ text: String, _ stage: AnswerElsewhereStage) async throws -> PendingAsk {
        var ask: PendingAsk?
        try await waitForPromptThatFollowsDone(stage)
        try await stage.s.step("Write “plan \(text)”") {
            stage.s.user.type("plan \(text)\n", in: stage.window)
        } expect: {
            let answer = try stage.screen(after: "plan \(text)")
            let isMenuThere = answer.contains("Implement this plan?")
            try stage.s.check(isMenuThere, "the menu of the plan", got: stage.s.tail(answer))
            ask = try stage.answerer.openAsk(about: text)
        }
        return try stage.s.found(ask, "the ask")
    }

    /// A new window goes on where the last one left its prompt.
    private static func bannersOnScreen(after line: String, _ stage: AnswerElsewhereStage) throws -> Int {
        let screen = try stage.s.ui.screen(of: stage.agent)
        let rows = screen.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let typed = rows.lastIndex { $0.contains(line) && !$0.contains("Fake codex: ") }
        let place = try stage.s.found(typed, "“\(line)” typed in the pane", got: stage.s.tail(screen))
        return rows[place...].count { $0.hasSuffix("Fake codex") }
    }

    private static func requireNewWindow(after line: String, _ stage: AnswerElsewhereStage) throws {
        let banners = try bannersOnScreen(after: line, stage)
        try ScenarioCheckFailure.requireEqual(banners, 1, "windows opened after “\(line)”")
    }

    private static func requireSameWindow(after line: String, _ stage: AnswerElsewhereStage) throws {
        let banners = try bannersOnScreen(after: line, stage)
        try ScenarioCheckFailure.requireEqual(banners, 0, "windows opened after “\(line)”")
    }
}
#endif
