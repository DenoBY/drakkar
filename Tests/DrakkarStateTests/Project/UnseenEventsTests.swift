import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@Suite("Unseen events")
struct UnseenEventsTests {
    @Test("Done, needs you and the red statuses are events, red ones as error; the others are not")
    func events() {
        #expect(UnseenEvents.event(for: .done) == .done)
        #expect(UnseenEvents.event(for: .needsYou) == .needsYou)
        #expect(UnseenEvents.event(for: .error) == .error)
        #expect(UnseenEvents.event(for: .exited(code: 1)) == .error)
        #expect(UnseenEvents.event(for: .notFound) == .error)
        for status in [AgentStatus.idle, .working, .stopped] {
            #expect(UnseenEvents.event(for: status) == nil)
        }
    }

    @Test("Working and waiting for agents are work again; the events and idle are not")
    func work() {
        #expect(UnseenEvents.isWork(.working))
        #expect(UnseenEvents.isWork(.waiting(agents: 2)))
        for status in [AgentStatus.idle, .stopped, .done, .needsYou, .error, .exited(code: 1), .notFound] {
            #expect(!UnseenEvents.isWork(status))
        }
    }

    @Test("A newer event of a tab replaces the older; clearing one leaves the others")
    func noteAndClear() {
        let one = UUID()
        let other = UUID()
        let pane = UUID()
        var events = UnseenEvents()
        let first = events.note(.needsYou, ofTab: one, pane: pane)
        let same = events.note(.needsYou, ofTab: one, pane: pane)
        let noEvent = events.note(.working, ofTab: one, pane: pane)
        let newer = events.note(.done, ofTab: one, pane: pane)
        #expect(first && !same && !noEvent && newer)
        #expect(events.event(ofTab: one) == .done)
        events.note(.done, ofTab: other, pane: UUID())
        let cleared = events.clear(tab: one)
        let again = events.clear(tab: one)
        #expect(cleared && !again)
        #expect(events.event(ofTab: one) == nil)
        #expect(events.event(ofTab: other) == .done)
    }

    @Test("Clearing a tab's event from a pane leaves one another pane of the tab gave")
    func clearFromPane() {
        let tab = UUID()
        let finished = UUID()
        let failed = UUID()
        var events = UnseenEvents()
        events.note(.done, ofTab: tab, pane: finished)
        events.note(.error, ofTab: tab, pane: failed)
        let byOther = events.clear(tab: tab, from: finished)
        #expect(!byOther)
        #expect(events.event(ofTab: tab) == .error)
        let byOwn = events.clear(tab: tab, from: failed)
        #expect(byOwn)
        #expect(events.isEmpty)
    }

    @Test("Work takes a ring off, but not an answer to the user that stands; a needs you goes with the question")
    func over() {
        for event in [AgentStatus.done, .needsYou, .error, .limit(resetsAt: nil)] {
            #expect(UnseenEvents.isOver(event, at: .working, answerMayBeUnseen: false))
            #expect(UnseenEvents.isOver(event, at: .working, answerMayBeUnseen: true) == (event != .done))
            #expect(
                UnseenEvents.isOver(event, at: .waiting(agents: 1), answerMayBeUnseen: false) == (event == .needsYou)
            )
            #expect(!UnseenEvents.isOver(event, at: .needsYou, answerMayBeUnseen: false))
        }
    }

    @Test("The top event is the most important of the listed tabs: error, then needs you, then done")
    func top() {
        let done = UUID()
        let waiting = UUID()
        let failed = UUID()
        var events = UnseenEvents()
        #expect(events.top { _ in true } == nil)
        events.note(.done, ofTab: done, pane: UUID())
        events.note(.needsYou, ofTab: waiting, pane: UUID())
        #expect(events.top { _ in true } == .needsYou)
        events.note(.exited(code: 2), ofTab: failed, pane: UUID())
        #expect(events.top { _ in true } == .error)
        #expect(events.top { $0 != failed } == .needsYou)
        #expect(events.top { $0 == done } == .done)
        #expect(events.top { _ in false } == nil)
    }
}

@MainActor
@Suite("Unseen rings and notice titles")
struct UnseenRingTests {
    /// A project with two claude tabs in the main checkout and a shell tab in front of them, its window key.
    private struct Agents {
        let project: ProjectStore
        let first: TabModel
        let second: TabModel
        let shell: TabModel

        func pane(_ tab: TabModel) throws -> PaneModel {
            try #require(tab.agentPane)
        }
    }

    private func agents(_ harness: Harness) async throws -> Agents {
        let project = await harness.open()
        let first = project.tabState.newTab(.claude)
        let second = project.tabState.newTab(.claude)
        let shell = project.tabState.newTab(.shell)
        harness.store.appWindows.keyWindowID = harness.store.appWindows.window(of: project)?.id
        for tab in [first, second] {
            let pane = try #require(tab.agentPane)
            #expect(await eventually { pane.command != nil })
            harness.store.handle(
                ClaudeHookEvent(name: .sessionStart, sessionID: pane.hookSession, agentID: pane.agentID)
            )
        }
        return Agents(project: project, first: first, second: second, shell: shell)
    }

    private func send(_ harness: Harness, _ name: ClaudeHookEvent.Name, to pane: PaneModel, error: String? = nil) {
        harness.store.handle(
            ClaudeHookEvent(name: name, sessionID: pane.hookSession, agentID: pane.agentID, error: error)
        )
    }

    private func finish(_ harness: Harness, _ pane: PaneModel) {
        send(harness, .userPromptSubmit, to: pane)
        send(harness, .stop, to: pane)
    }

    @Test("An agent that finishes out of sight rings its tab and the project; one in sight does not")
    func finishOutOfSight() async throws {
        let harness = Harness()
        let agents = try await agents(harness)
        let project = agents.project
        finish(harness, try agents.pane(agents.first))
        #expect(project.unseenEvent(of: agents.first) == .done)
        #expect(project.unseenEvent == .done)
        #expect(project.unseenEvent(of: agents.second) == nil)

        project.tabState.activate(agents.second)
        #expect(project.unseenEvent(of: agents.first) == .done)
        finish(harness, try agents.pane(agents.second))
        #expect(project.unseenEvent(of: agents.second) == nil)
    }

    @Test("The ring goes when its tab is opened")
    func clearedByOpening() async throws {
        let harness = Harness()
        let agents = try await agents(harness)
        let project = agents.project
        let pane = try agents.pane(agents.first)
        send(harness, .userPromptSubmit, to: pane)
        send(harness, .permissionRequest, to: pane)
        #expect(project.unseenEvent(of: agents.first) == .needsYou)
        project.tabState.activate(agents.first)
        #expect(project.unseenEvent(of: agents.first) == nil)
        #expect(project.unseenEvent == nil)
    }

    @Test("The ring goes by itself once its agent works again out of sight")
    func clearedByWorkAgain() async throws {
        let harness = Harness()
        let agents = try await agents(harness)
        let project = agents.project
        let pane = try agents.pane(agents.first)
        send(harness, .userPromptSubmit, to: pane)
        send(harness, .stopFailure, to: pane, error: "server_error")
        #expect(project.unseenEvent(of: agents.first) == .error)
        #expect(project.unseenEvent == .error)
        send(harness, .userPromptSubmit, to: pane)
        #expect(pane.displayStatus == .working)
        #expect(project.unseenEvent(of: agents.first) == nil)
        #expect(project.unseenEvent == nil)

        send(harness, .permissionRequest, to: pane)
        #expect(project.unseenEvent(of: agents.first) == .needsYou)
        send(harness, .postToolUse, to: pane)
        #expect(project.unseenEvent(of: agents.first) == nil)
    }

    @Test("An unseen needs you goes once its agent no longer needs the user, with no answer and no look")
    func needsYouGoesWithTheQuestion() async throws {
        let harness = Harness()
        let agents = try await agents(harness)
        let project = agents.project
        let pane = try agents.pane(agents.first)
        send(harness, .userPromptSubmit, to: pane)
        send(harness, .permissionRequest, to: pane)
        #expect(project.unseenEvent(of: agents.first) == .needsYou)
        let idle = AgentPresence(
            pid: 7,
            sessionID: pane.sessionID ?? "",
            status: .idle,
            statusUpdatedAt: Date().addingTimeInterval(1)
        )
        #expect(await harness.list([idle]))
        #expect(await eventually { pane.displayStatus == .idle })
        #expect(project.unseenEvent(of: agents.first) == nil)
        #expect(project.unseenEvent == nil)
    }

    @Test("A needs you its agent ends with a finish out of sight turns into the finish")
    func needsYouThenDone() async throws {
        let harness = Harness()
        let agents = try await agents(harness)
        let project = agents.project
        let pane = try agents.pane(agents.first)
        send(harness, .userPromptSubmit, to: pane)
        send(harness, .permissionRequest, to: pane)
        send(harness, .stop, to: pane)
        #expect(project.unseenEvent(of: agents.first) == .done)
    }

    @Test("Go to tab in the notice clears the ring; × does not")
    func noticeLinks() async throws {
        let harness = Harness()
        let agents = try await agents(harness)
        let project = agents.project
        finish(harness, try agents.pane(agents.first))
        await harness.noticesTold()
        let closed = try #require(harness.store.notices.first)
        harness.store.dismissNotice(id: closed.id)
        #expect(project.unseenEvent(of: agents.first) == .done)

        finish(harness, try agents.pane(agents.second))
        await harness.noticesTold()
        let notice = try #require(harness.store.notices.first)
        #expect(notice.tabID == agents.second.id)
        harness.store.openNotice(notice)
        #expect(project.unseenEvent(of: agents.second) == nil)
        #expect(project.unseenEvent == .done)
    }

    @Test("A window that is not key, or Drakkar in the background, does not count as seeing the tab")
    func notKeyIsUnseen() async throws {
        let harness = Harness()
        let agents = try await agents(harness)
        let project = agents.project
        harness.store.appWindows.keyWindowID = nil
        project.tabState.activate(agents.first)
        finish(harness, try agents.pane(agents.first))
        #expect(project.unseenEvent(of: agents.first) == .done)
        // The user comes back to the window that shows it.
        harness.store.appWindows.keyWindowID = harness.store.appWindows.window(of: project)?.id
        #expect(project.unseenEvent(of: agents.first) == nil)

        project.tabState.activate(agents.second)
        harness.store.appWindows.isActive = false
        project.tabState.activate(agents.second)
        finish(harness, try agents.pane(agents.second))
        #expect(project.unseenEvent(of: agents.second) == .done)
        harness.store.appWindows.isActive = true
        #expect(project.unseenEvent(of: agents.second) == nil)
    }

    @Test("The project shows its most important unseen event; it goes once no ringed tab is left")
    func projectAggregation() async throws {
        let harness = Harness()
        let agents = try await agents(harness)
        let project = agents.project
        finish(harness, try agents.pane(agents.first))
        let failing = try agents.pane(agents.second)
        send(harness, .userPromptSubmit, to: failing)
        send(harness, .stopFailure, to: failing, error: "server_error")
        #expect(project.unseenEvent(of: agents.second) == .error)
        #expect(project.unseenEvent == .error)

        project.tabState.activate(agents.second)
        #expect(project.unseenEvent == .done)
        project.tabState.activate(agents.shell)
        project.tabState.removeTab(agents.first)
        #expect(project.unseenEvent == nil)
    }

    @Test("An agent that exits out of sight rings red; a finish needs work before it")
    func exitAndIdleFinish() async throws {
        let harness = Harness()
        let agents = try await agents(harness)
        let project = agents.project
        let pane = try agents.pane(agents.first)
        // A stop without a prompt before it is no finish of work.
        send(harness, .stop, to: pane)
        #expect(project.unseenEvent(of: agents.first) == nil)
        #expect(await eventually { pane.command != nil })
        project.panePrograms.paneExited(pane, code: 1)
        #expect(project.unseenEvent(of: agents.first) == .error)
    }

    @Test("An agent that exits with code 0 out of sight rings nothing")
    func cleanExitRingsNothing() async throws {
        let harness = Harness()
        let agents = try await agents(harness)
        let project = agents.project
        let pane = try agents.pane(agents.first)
        #expect(await eventually { pane.command != nil })
        project.panePrograms.paneExited(pane, code: 0)
        #expect(project.unseenEvent(of: agents.first) == nil)
    }

    @Test("A server's place shown in the project's tab sees its agent finish; this Mac's place shown does not")
    func serverPlaceInFront() async throws {
        let server = PlaceStoresTests.Server(workspaces: [])
        let harness = Harness(servers: server.parts)
        let project = await harness.open()
        let result = try await server.add(to: harness, project: project)
        server.answers(harness, result)
        let place = try #require(project.places.stores.first)
        harness.store.appWindows.keyWindowID = harness.store.appWindows.window(of: project)?.id
        let macTab = project.tabState.newTab(.claude)
        let macPane = try #require(macTab.agentPane)
        #expect(await eventually { macPane.command != nil })
        send(harness, .sessionStart, to: macPane)
        let serverTab = place.tabState.newTab(.claude)
        let serverPane = try #require(serverTab.agentPane)
        serverPane.isStarting = false
        send(harness, .sessionStart, to: serverPane)
        let macEntry = try #require(project.strip.tabs.first { $0.tab === macTab })
        let serverEntry = try #require(project.strip.tabs.first { $0.tab === serverTab })

        project.activate(serverEntry)
        #expect(project.shownStore === place)
        finish(harness, serverPane)
        #expect(serverPane.displayStatus == .done)
        #expect(place.unseenEvent(of: serverTab) == nil)
        // This Mac's tab is behind the server's place, though it is its store's tab in front.
        finish(harness, macPane)
        #expect(project.unseenEvent(of: macTab) == .done)

        project.activate(macEntry)
        #expect(project.unseenEvent(of: macTab) == nil)
        finish(harness, serverPane)
        #expect(place.unseenEvent(of: serverTab) == .done)
        #expect(project.stripUnseenEvent == .done)

        project.activate(serverEntry)
        #expect(place.unseenEvent(of: serverTab) == nil)
        await server.client.disconnect()
    }

    /// A restored agent of a server's place out of sight: this Mac's tab is in front of its place.
    private struct RestoredServerAgent {
        let place: ProjectStore
        let tab: TabModel
        let pane: PaneModel

        func event(_ kind: AgentEvent.Kind) -> DrakkarProtocol.AgentNotice {
            .event(
                AgentEvent(
                    agent: .claude,
                    paneID: pane.agentID,
                    sessionID: pane.hookSession,
                    receivedAt: Date(),
                    kind: kind
                )
            )
        }
    }

    private func restoredServerAgent(
        on server: PlaceStoresTests.Server,
        _ harness: Harness
    ) async throws -> RestoredServerAgent {
        let project = await harness.open()
        let result = try await server.add(to: harness, project: project)
        server.answers(harness, result)
        let place = try #require(project.places.stores.first)
        harness.store.appWindows.keyWindowID = harness.store.appWindows.window(of: project)?.id
        let macTab = project.tabState.newTab(.shell)
        let tab = place.tabState.newTab(.claude)
        let pane = try #require(tab.agentPane)
        pane.isStarting = false
        send(harness, .sessionStart, to: pane)
        project.activate(try #require(project.strip.tabs.first { $0.tab === macTab }))
        pane.isQuietAfterRestore = true
        return RestoredServerAgent(place: place, tab: tab, pane: pane)
    }

    @Test("A restored server agent's turn told before the window followed its host: no ring, no answer out of sight")
    func earlierTurnOfRestoredServerAgent() async throws {
        let server = PlaceStoresTests.Server(workspaces: [])
        let harness = Harness(servers: server.parts)
        let agent = try await restoredServerAgent(on: server, harness)
        var following = AgentFollowing(own: "window")
        harness.store.agentRuns.take(
            .earlier(agent.event(.promptSubmitted(by: .user, title: nil))),
            following: &following
        )
        harness.store.agentRuns.take(
            .earlier(agent.event(.turnEnded(lastMessage: nil, work: nil))),
            following: &following
        )
        #expect(agent.pane.displayStatus == .done)
        #expect(agent.place.unseenEvent(of: agent.tab) == nil)
        #expect(agent.pane.isQuietAfterRestore)
        #expect(!agent.pane.answeredSinceSeen)

        harness.store.agentRuns.take(
            .notice(agent.event(.promptSubmitted(by: .user, title: nil))),
            following: &following
        )
        harness.store.agentRuns.take(
            .notice(agent.event(.turnEnded(lastMessage: nil, work: nil))),
            following: &following
        )
        #expect(agent.place.unseenEvent(of: agent.tab) == .done)
        #expect(agent.pane.answeredSinceSeen)
        await server.client.disconnect()
    }

    @Test("A restored server agent at work across the restore rings once its host tells that work ended")
    func workAcrossTheRestore() async throws {
        let server = PlaceStoresTests.Server(workspaces: [])
        let harness = Harness(servers: server.parts)
        let agent = try await restoredServerAgent(on: server, harness)
        var following = AgentFollowing(own: "window")
        harness.store.agentRuns.take(
            .earlier(agent.event(.promptSubmitted(by: .user, title: nil))),
            following: &following
        )
        #expect(agent.pane.isQuietAfterRestore)
        harness.store.agentRuns.take(
            .notice(agent.event(.turnEnded(lastMessage: nil, work: nil))),
            following: &following
        )
        #expect(agent.place.unseenEvent(of: agent.tab) == .done)
        await server.client.disconnect()
    }

    @Test("A copy's row shows the ring of its only tab; with several tabs their rows do")
    func rowOfOneTab() async throws {
        let harness = Harness()
        let project = await harness.open()
        let tab = project.tabState.newTab(.claude)
        let pane = try #require(tab.agentPane)
        #expect(await eventually { pane.command != nil })
        harness.store.handle(ClaudeHookEvent(name: .sessionStart, sessionID: pane.hookSession, agentID: pane.agentID))
        // The window is not key: the user does not see the tab in front.
        harness.store.appWindows.keyWindowID = nil
        finish(harness, pane)
        #expect(project.unseenEvent(ofRow: project.main) == .done)
        project.tabState.newTab(.shell)
        #expect(project.unseenEvent(ofRow: project.main) == nil)
        #expect(project.unseenEvent(of: tab) == .done)
    }

    @Test("Notice titles: project · copy, then the tab's name or session title the copy lacks, else its number")
    func noticeTitles() async throws {
        let harness = Harness()
        let agents = try await agents(harness)
        let project = agents.project
        let place = "\(project.project.name) · \(project.mainName)"
        #expect(project.noticeTitle(of: agents.second) == "\(place) · tab 2")
        project.tabState.rename(agents.first, to: "Fix login redirect")
        #expect(project.noticeTitle(of: agents.first) == "\(place) · Fix login redirect")
        project.tabState.rename(agents.first, to: project.mainName)
        #expect(project.noticeTitle(of: agents.first) == place)
        project.tabState.rename(agents.first, to: "Fix login redirect")
        let pane = try agents.pane(agents.second)
        harness.store.handle(
            ClaudeHookEvent(
                name: .userPromptSubmit,
                sessionID: pane.hookSession,
                agentID: pane.agentID,
                sessionTitle: "Token refresh"
            )
        )
        #expect(project.noticeTitle(of: agents.second) == "\(place) · Token refresh")
        send(harness, .stop, to: pane)
        await harness.noticesTold()
        #expect(harness.store.notices.first?.title == "\(place) · Token refresh")

        let single = Harness()
        let alone = await single.open()
        let tab = alone.tabState.newTab(.claude)
        #expect(alone.noticeTitle(of: tab) == "\(alone.project.name) · \(alone.mainName)")
    }

    @Test("An agent's error out of sight gives a red Failed notice with the error in words")
    func failedNotice() async throws {
        let harness = Harness()
        let agents = try await agents(harness)
        let pane = try agents.pane(agents.first)
        send(harness, .userPromptSubmit, to: pane)
        send(harness, .stopFailure, to: pane, error: "server_error")
        await harness.noticesTold()
        let notice = try #require(harness.store.notices.first)
        #expect(notice.kind == .failed)
        #expect(notice.tabID == agents.first.id)
        #expect(notice.body == "Failed · server error")
        #expect(AppNotices.notificationBody(.failed, detail: "unknown") == "Failed")
        #expect(AppNotices.notificationBody(.failed, detail: nil) == "Failed")
        #expect(AgentTurnWords.failureReason("server_error") == "server error")
    }

    @Test("Turned off, “When an agent finishes” leaves a failure without a notice but rings it")
    func failedNoticeFollowsTheSwitch() async throws {
        let harness = Harness()
        let agents = try await agents(harness)
        var settings = harness.store.settings
        settings.notifications.setShown(false, for: .finished)
        await harness.store.appSettings.save(settings)
        let pane = try agents.pane(agents.first)
        send(harness, .userPromptSubmit, to: pane)
        send(harness, .stopFailure, to: pane, error: "overloaded")
        #expect(harness.store.notices.isEmpty)
        #expect(agents.project.unseenEvent(of: agents.first) == .error)
    }
}
