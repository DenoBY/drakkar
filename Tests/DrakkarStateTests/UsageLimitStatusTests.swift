import DrakkarCore
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

/// An agent whose turn ended at the usage limit of the subscription: `limit · 20:20`, grey, neither busy nor failed.
@MainActor
@Suite("Usage limit status")
struct UsageLimitStatusTests {
    /// 2026-11-07 at `hour`:`minute` plus `days`, local time; the 9th is a Monday.
    private func date(day: Int = 7, _ hour: Int, _ minute: Int = 0) throws -> Date {
        try #require(Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute)))
    }

    private func usage(fiveHour: Int, resetsAt: Date) -> AgentUsage {
        AgentUsage(fiveHour: AgentUsage.Limit(percent: fiveHour, resetsAt: resetsAt))
    }

    /// A claude tab whose agent works on session `s`.
    private func working(_ harness: Harness, in project: ProjectStore) async throws -> PaneModel {
        let tab = project.newTab(.claude)
        let pane = try #require(tab.agentPane)
        #expect(await eventually { pane.command != nil })
        harness.store.handle(ClaudeHookEvent(name: .sessionStart, sessionID: "s", agentID: pane.agentID))
        harness.store.handle(ClaudeHookEvent(name: .userPromptSubmit, sessionID: "s", agentID: pane.agentID))
        return pane
    }

    private func limit(_ harness: Harness, _ pane: PaneModel) {
        harness.store.handle(
            ClaudeHookEvent(
                name: .stopFailure,
                sessionID: "s",
                agentID: pane.agentID,
                error: "rate_limit",
                lastAssistantMessage: "Half done."
            )
        )
    }

    @Test("The word is limit and the time it starts over, the day too beyond today; no time, the word alone")
    func word() throws {
        let now = try date(18)
        let today = AgentStatus.limit(resetsAt: try date(20, 20)).wordParts(now: now)
        #expect(today == StatusWordParts(word: "limit", time: "20:20"))
        #expect(today.joined == "limit · 20:20")
        let weekly = AgentStatus.limit(resetsAt: try date(day: 9, 9)).wordParts(now: now)
        #expect(weekly.joined == "limit · Mon 09:00")
        #expect(AgentStatus.limit(resetsAt: nil).word == "limit")
    }

    @Test("The usage limit is neither busy nor a failure, and the workspaces the agent created do not cover it")
    func kind() {
        let limit = AgentStatus.limit(resetsAt: nil)
        #expect(!limit.isBusy)
        #expect(!limit.isFailure)
        #expect(limit.isLimit)
        #expect(!AgentStatus.done.isLimit)
        #expect(limit.holding(workspaces: 2) == limit)
        #expect(limit.rollupRank > AgentStatus.done.rollupRank)
        #expect(limit.rollupRank < AgentStatus.waiting(agents: 1).rollupRank)
    }

    @Test("An agent at the usage limit takes the time its status line shows used up, with no failure to report")
    func ownUsage() async throws {
        let harness = Harness()
        let project = await harness.open()
        let pane = try await working(harness, in: project)
        let reset = Date().addingTimeInterval(7200)
        _ = harness.store.statusLine(usage(fiveHour: 100, resetsAt: reset), fromAgent: pane.agentID)
        limit(harness, pane)
        #expect(pane.displayStatus == .limit(resetsAt: reset))
        #expect(pane.statusDetail == nil)
        #expect(pane.lastTurnEnd?.message == "Half done.")
        #expect(pane.lastTurnEnd?.failure == nil)
    }

    @Test("Without a status line of its own the agent goes by any agent's last; a limit not used up tells no time")
    func accountUsage() async throws {
        let harness = Harness()
        let project = await harness.open()
        let pane = try await working(harness, in: project)
        let reset = Date().addingTimeInterval(7200)
        _ = harness.store.statusLine(usage(fiveHour: 100, resetsAt: reset), fromAgent: nil)
        // An update without limits, such as an API key's, keeps what the last one with limits told.
        _ = harness.store.statusLine(AgentUsage(model: "Opus 5.5"), fromAgent: nil)
        limit(harness, pane)
        #expect(pane.displayStatus == .limit(resetsAt: reset))

        harness.store.handle(ClaudeHookEvent(name: .userPromptSubmit, sessionID: "s", agentID: pane.agentID))
        #expect(pane.displayStatus == .working)
        _ = harness.store.statusLine(usage(fiveHour: 80, resetsAt: reset), fromAgent: pane.agentID)
        limit(harness, pane)
        #expect(pane.displayStatus == .limit(resetsAt: nil))
    }
}
