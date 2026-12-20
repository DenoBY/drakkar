import DrakkarHost
import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// An agent whose turn ended at the usage limit of the subscription: `limit · 20:20`, grey, neither busy nor failed.
@MainActor
@Suite("Usage limit status")
struct UsageLimitStatusTests {
    /// 2026-11-07 at `hour`:`minute` plus `days`, local time; the 9th is a Monday.
    private func date(day: Int = 7, _ hour: Int, _ minute: Int = 0) throws -> Date {
        try #require(
            Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute))
        )
    }

    private func usage(fiveHour: Int, resetsAt: Date) -> AgentUsage {
        AgentUsage(fiveHour: AgentUsage.Limit(percent: fiveHour, resetsAt: resetsAt))
    }

    /// A claude tab whose agent works on the session Drakkar started it with.
    private func working(_ harness: Harness, in project: ProjectStore) async throws -> PaneModel {
        try await working(harness, in: project, tab: project.tabState.newTab(.claude))
    }

    private func working(_ harness: Harness, in project: ProjectStore, tab: TabModel) async throws -> PaneModel {
        let pane = try #require(tab.agentPane)
        #expect(await eventually { pane.command != nil })
        // Hooks of another session would not reach the pane.
        _ = try #require(pane.sessionID)
        harness.store.handle(ClaudeHookEvent(name: .sessionStart, sessionID: pane.hookSession, agentID: pane.agentID))
        harness.store.handle(
            ClaudeHookEvent(name: .userPromptSubmit, sessionID: pane.hookSession, agentID: pane.agentID)
        )
        return pane
    }

    private func limit(_ harness: Harness, _ pane: PaneModel) {
        harness.store.handle(
            ClaudeHookEvent(
                name: .stopFailure,
                sessionID: pane.hookSession,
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
        #expect(limit.category > AgentStatus.done.category)
        #expect(limit.category < AgentStatus.waiting(agents: 1).category)
    }

    @Test("An agent at the usage limit takes the time its status line shows used up, with no failure to report")
    func ownUsage() async throws {
        let harness = Harness()
        let project = await harness.open()
        let pane = try await working(harness, in: project)
        let reset = Date().addingTimeInterval(7200)
        harness.store.playUsage(usage(fiveHour: 100, resetsAt: reset), ofAgent: pane.agentID)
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
        harness.store.playUsage(usage(fiveHour: 100, resetsAt: reset), ofAgent: nil)
        // An update without limits, such as an API key's, keeps what the last one with limits told.
        harness.store.playUsage(AgentUsage(model: "Opus 5.5"), ofAgent: nil)
        limit(harness, pane)
        #expect(pane.displayStatus == .limit(resetsAt: reset))

        harness.store.handle(
            ClaudeHookEvent(name: .userPromptSubmit, sessionID: pane.hookSession, agentID: pane.agentID)
        )
        #expect(pane.displayStatus == .working)
        harness.store.playUsage(usage(fiveHour: 80, resetsAt: reset), ofAgent: pane.agentID)
        limit(harness, pane)
        #expect(pane.displayStatus == .limit(resetsAt: nil))
    }

    @Test("At its time the limit is over: the agent is idle, with no notice and no ring of its own")
    func resetOnTime() async throws {
        let harness = Harness(turns: .harness(checkInterval: .milliseconds(20)))
        let project = await harness.open()
        let clock = harness.clock.stop()
        let tab = project.tabState.newTab(.claude)
        let pane = try await working(harness, in: project, tab: tab)
        project.tabState.newTab(.shell)
        harness.store.appWindows.isActive = false
        let reset = clock.date.addingTimeInterval(3600)
        harness.store.playUsage(usage(fiveHour: 100, resetsAt: reset), ofAgent: pane.agentID)
        limit(harness, pane)
        #expect(pane.displayStatus == .limit(resetsAt: reset))
        #expect(project.unseenEvent(of: tab) == .limit(resetsAt: nil))
        #expect(await eventually { harness.notifier.posted.withLock { $0.count } == 1 })

        try await Task.sleep(for: .milliseconds(60))
        #expect(pane.displayStatus == .limit(resetsAt: reset))
        clock.date = reset
        #expect(await eventually { pane.displayStatus == .idle })
        #expect(project.unseenEvent(of: tab) == .limit(resetsAt: nil))
        try await Task.sleep(for: .milliseconds(60))
        #expect(harness.notifier.posted.withLock { $0.count } == 1)
    }

    @Test("A later limit that starts over sooner ends on its own time, not when the check of the one before wakes")
    func newerLimitOnTime() async throws {
        let harness = Harness()
        // The host reads a limit's time at the moment it takes the hook: on the real clock a loaded run took it after
        // the limit started over, and the limit had no time left to end on.
        let clock = harness.clock.stop()
        let project = await harness.open()
        let pane = try await working(harness, in: project)
        harness.store.playUsage(usage(fiveHour: 100, resetsAt: clock.date.addingTimeInterval(3600)), ofAgent: nil)
        limit(harness, pane)
        harness.store.handle(
            ClaudeHookEvent(name: .userPromptSubmit, sessionID: pane.hookSession, agentID: pane.agentID)
        )
        let soon = clock.date.addingTimeInterval(0.3)
        harness.store.playUsage(usage(fiveHour: 100, resetsAt: soon), ofAgent: nil)
        limit(harness, pane)
        #expect(pane.displayStatus == .limit(resetsAt: soon))
        await harness.hooks.engine.withLock { $0 }?.waitForQueued()
        clock.date = soon.addingTimeInterval(1)
        #expect(await eventually { pane.displayStatus == .idle })
    }

    @Test("A hook read after the limit it ran into started over keeps the limit's time, as of when the hook came")
    func limitAsOfTheHooksArrival() async throws {
        let harness = Harness()
        let clock = harness.clock.stop()
        let project = await harness.open()
        let pane = try await working(harness, in: project)
        let came = clock.date
        let reset = came.addingTimeInterval(10)
        harness.store.playUsage(usage(fiveHour: 100, resetsAt: reset), ofAgent: pane.agentID)
        // A loaded window reads the hook after the limit started over.
        clock.date = reset.addingTimeInterval(5)
        var hook = ClaudeHookEvent(
            name: .stopFailure,
            sessionID: pane.hookSession,
            agentID: pane.agentID,
            error: "rate_limit",
            lastAssistantMessage: "Half done."
        )
        hook.receivedAt = came
        harness.store.handle(hook)
        #expect(pane.displayStatus == .limit(resetsAt: reset))
    }

    @Test("A limit without a time lasts until the agent's next event; the user's prompt ends any limit")
    func untilNextEvent() async throws {
        let harness = Harness(turns: .harness(checkInterval: .milliseconds(20)))
        let project = await harness.open()
        let pane = try await working(harness, in: project)
        limit(harness, pane)
        try await Task.sleep(for: .milliseconds(60))
        #expect(pane.displayStatus == .limit(resetsAt: nil))
        harness.store.handle(
            ClaudeHookEvent(name: .userPromptSubmit, sessionID: pane.hookSession, agentID: pane.agentID)
        )
        #expect(pane.displayStatus == .working)
    }

    @Test("The limit rings grey once: the same limit again is no news, after other work it is")
    func ring() {
        let limit = AgentStatus.limit(resetsAt: Date())
        #expect(UnseenEvents.event(for: limit) == .limit(resetsAt: nil))
        #expect(UnseenEvents.event(for: limit, from: .working) == .limit(resetsAt: nil))
        #expect(UnseenEvents.event(for: limit, from: .limit(resetsAt: nil)) == nil)
        #expect(UnseenEvents.event(for: .idle, from: limit) == nil)
        #expect(UnseenEvents.event(for: .done, from: limit) == nil)
        var events = UnseenEvents()
        let tab = UUID()
        events.note(.done, ofTab: tab, pane: UUID())
        events.note(limit, ofTab: UUID(), pane: UUID())
        #expect(events.top { _ in true } == .limit(resetsAt: nil))
        events.note(.needsYou, ofTab: tab, pane: UUID())
        #expect(events.top { _ in true } == .needsYou)
    }

    @Test("The agent's own limit out of sight gives one grey Usage limit notice with the time it starts over")
    func notice() async throws {
        let harness = Harness()
        let project = await harness.open()
        let pane = try await working(harness, in: project, tab: project.tabState.newTab(.claude))
        project.tabState.newTab(.shell)
        harness.store.appWindows.isActive = false
        let reset = Date().addingTimeInterval(7200)
        harness.store.playUsage(usage(fiveHour: 100, resetsAt: reset), ofAgent: pane.agentID)
        limit(harness, pane)
        let body = "Usage limit · " + UsageText.resetPhrase(reset, now: Date())
        #expect(await eventually { harness.notifier.posted.withLock { $0.map(\.body) } == [body] })
        #expect(harness.notifier.posted.withLock { $0.first?.kind } == .limit)
        #expect(AgentStateNotice.Kind.limit.category == .needsYou)
        #expect(AgentStateNotice.Kind.limit.countsInBadge)
    }

    @Test("A limit with no time says Usage limit alone")
    func noticeWithoutTime() async throws {
        let harness = Harness()
        let project = await harness.open()
        let pane = try await working(harness, in: project, tab: project.tabState.newTab(.claude))
        project.tabState.newTab(.shell)
        harness.store.appWindows.isActive = false
        limit(harness, pane)
        #expect(await eventually { harness.notifier.posted.withLock { $0.map(\.body) } == ["Usage limit"] })
    }

    @Test("The notice's words: Usage limit and when it resets, at a time today, on a day within a week")
    func noticeWords() throws {
        #expect(AppNotices.notificationBody(.limit, detail: "resets at 20:20") == "Usage limit · resets at 20:20")
        #expect(AppNotices.notificationBody(.limit, detail: nil) == "Usage limit")
        let now = try date(18)
        #expect(UsageText.resetPhrase(try date(20, 20), now: now) == "resets at 20:20")
        #expect(UsageText.resetPhrase(try date(day: 9, 9), now: now) == "resets Mon 09:00")
    }
}
