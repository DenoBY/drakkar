import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// What this Mac knows of each machine's notices: listings in any order, a journal lost, a place kept across runs.
@Suite("Notices of a machine, as listed")
struct NoticeLedgerTests {
    let journal = UUID()

    func notice(_ seq: UInt64, _ subject: String = "agent:a", at time: Int64 = 1000) -> HostNotice {
        HostNotice(seq: seq, at: Timestamp(rawValue: time), kind: .done, subject: subject)
    }

    func listing(
        _ notices: [HostNotice],
        dismissed: [UUID] = [],
        at seq: UInt64,
        complete: Bool = false,
        journal: UUID? = nil
    ) -> HostNoticeList.Listing {
        HostNoticeList.Listing(
            notices: notices,
            dismissed: dismissed,
            summary: NoticeSummary(of: notices),
            position: NoticePosition(journal: journal ?? self.journal, seq: seq),
            complete: complete
        )
    }

    @Test("A listing after the place known adds what was posted and drops what was dismissed")
    func incremental() throws {
        var ledger = NoticeLedger()
        let first = notice(1)
        let second = notice(2, "agent:b")
        let startTaken = ledger.take(listing([first, second], at: 2, complete: true))
        let start = try #require(startTaken)
        #expect(start.complete)
        #expect(start.posted == [first, second])
        let third = notice(4, "agent:c")
        let nextTaken = ledger.take(listing([third], dismissed: [first.id], at: 4))
        let next = try #require(nextTaken)
        #expect(!next.complete)
        #expect(next.posted == [third])
        #expect(next.dismissed == [first])
        #expect(ledger.notices == [second, third])
        #expect(ledger.position == NoticePosition(journal: journal, seq: 4))
    }

    @Test("A listing ending before the place known came late and changes nothing; dismissing the unknown is none")
    func lateListing() throws {
        var ledger = NoticeLedger()
        _ = ledger.take(listing([notice(1), notice(3, "agent:b")], at: 3, complete: true))
        let late = ledger.take(listing([notice(2, "agent:c")], at: 2))
        #expect(late == nil)
        let unknownTaken = ledger.take(listing([], dismissed: [UUID()], at: 5))
        let unknown = try #require(unknownTaken)
        #expect(unknown.isEmpty)
        #expect(ledger.notices.count == 2)
    }

    @Test("A complete listing, or one of a new journal, replaces what was known")
    func completeReset() throws {
        var ledger = NoticeLedger()
        let kept = notice(1)
        let gone = notice(2, "agent:b")
        _ = ledger.take(listing([kept, gone], at: 2, complete: true))
        let new = notice(7, "agent:c")
        let resetTaken = ledger.take(listing([kept, new], at: 7, complete: true))
        let reset = try #require(resetTaken)
        #expect(reset.complete)
        #expect(reset.posted == [new])
        #expect(reset.dismissed == [gone])
        let other = UUID()
        let fresh = notice(1, "agent:d")
        let lostTaken = ledger.take(listing([fresh], at: 1, journal: other))
        let lost = try #require(lostTaken)
        #expect(lost.complete)
        #expect(lost.posted == [fresh])
        #expect(Set(lost.dismissed.map(\.id)) == [kept.id, new.id])
    }

    @Test("The place kept from the last run lists only what came after it")
    func positionAcrossRuns() throws {
        var ledger = NoticeLedger(position: NoticePosition(journal: journal, seq: 5))
        let later = notice(6)
        let changeTaken = ledger.take(listing([later], at: 6))
        let change = try #require(changeTaken)
        #expect(!change.complete)
        #expect(change.posted == [later])
    }

    @Test("What a host posted before the connection's handshake was missed; after it, it is seen as it comes")
    func missedOrLive() {
        let before = notice(1, at: 900)
        let after = notice(2, "agent:b", at: 1000)
        let delivery = NoticeFeed.delivery(
            of: NoticeLedger.Change(posted: [before, after]),
            connectedAt: Timestamp(rawValue: 1000)
        )
        #expect(delivery.missed == [before])
        #expect(delivery.live == [after])
    }

    @Test("After a drop shorter than a minute, what the host posted meanwhile comes as it comes, not missed")
    func shortDrop() {
        let first = Timestamp(rawValue: 1000)
        let second = Timestamp(rawValue: 2000)
        let third = Timestamp(rawValue: 3000)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var drops = DropWatch()
        drops.saw(first, at: start)
        #expect(!drops.isAfterShortDrop(first))
        drops.saw(first, at: start.addingTimeInterval(30))
        drops.saw(second, at: start.addingTimeInterval(70))
        #expect(drops.isAfterShortDrop(second))
        drops.saw(third, at: start.addingTimeInterval(200))
        #expect(!drops.isAfterShortDrop(third))

        let during = notice(1, at: 1500)
        let delivery = NoticeFeed.delivery(
            of: NoticeLedger.Change(posted: [during]),
            connectedAt: second,
            afterShortDrop: true
        )
        #expect(delivery.live == [during])
        #expect(delivery.missed.isEmpty)
    }
}

/// The agents' notices of this Mac's host in the window: shown as the window showed its own, and one answered on
/// any client gone on every client.
@MainActor
@Suite("Notices of the hosts in the window", .hangGuard)
struct HostNoticeRelayTests {
    /// A harness whose notices stay in the stack: on the real clock a loaded machine lets one expire, missed, before
    /// the test looks.
    private func stoppedHarness() -> Harness {
        let harness = Harness()
        let start = ContinuousClock.now
        harness.store.noticeCenter.clock = NoticeClock(
            now: { start },
            sleep: { _ in try await Task.sleep(for: .seconds(3600)) }
        )
        return harness
    }

    private func otherClient(of harness: Harness) async throws -> HostClient {
        let thisMac = harness.thisMac
        let client = HostClient(
            identity: HostClient.Identity(
                build: thisMac.build,
                client: ClientInfo(kind: .mac, id: "other", name: "Other"),
                requiresExactBuild: true
            )
        )
        _ = try await client.connect(over: await thisMac.connect())
        return client
    }

    /// An agent out of sight: its project, its tab and its pane.
    private struct Hidden {
        let project: ProjectStore
        let tab: TabModel
        let pane: PaneModel
    }

    /// A claude tab whose agent started, behind a shell tab in front of it.
    private func hiddenAgent(_ harness: Harness) async throws -> Hidden {
        let project = await harness.open()
        let tab = project.tabState.newTab(.claude)
        let pane = try #require(tab.agentPane)
        try #require(await eventually { pane.command != nil })
        harness.store.handle(ClaudeHookEvent(name: .sessionStart, sessionID: pane.hookSession, agentID: pane.agentID))
        project.tabState.newTab(.shell)
        harness.store.appWindows.keyWindowID = harness.store.appWindows.window(of: project)?.id
        return Hidden(project: project, tab: tab, pane: pane)
    }

    private func ask(_ harness: Harness, _ pane: PaneModel) {
        harness.store.handle(
            ClaudeHookEvent(name: .permissionRequest, sessionID: pane.hookSession, agentID: pane.agentID)
        )
    }

    @Test("A notice dismissed on another client leaves this window, not missed")
    func dismissedElsewhere() async throws {
        let harness = stoppedHarness()
        let pane = try await hiddenAgent(harness).pane
        ask(harness, pane)
        await harness.noticesTold()
        #expect(harness.store.notices.count == 1)
        let other = try await otherClient(of: harness)
        let standing = try await HostNotices(client: other).list(after: nil).notices
        #expect(standing.map(\.kind) == [.needsYou])
        try await HostNotices(client: other).dismiss(standing.map(\.id))
        #expect(await eventually { harness.store.notices.isEmpty })
        #expect(harness.store.noticeCenter.missedCount == 0)
        await other.disconnect()
    }

    @Test("A chat read on another client loses its ring here; one whose notice was only closed here keeps it")
    func readElsewhere() async throws {
        let harness = stoppedHarness()
        let hidden = try await hiddenAgent(harness)
        let project = hidden.project
        let other = try await otherClient(of: harness)
        func finishTurn() async throws {
            for name in [ClaudeHookEvent.Name.userPromptSubmit, .stop] {
                harness.store.handle(
                    ClaudeHookEvent(name: name, sessionID: hidden.pane.hookSession, agentID: hidden.pane.agentID)
                )
            }
            await harness.noticesTold()
            try #require(project.unseenEvent(of: hidden.tab) == .done)
        }
        try await finishTurn()
        harness.store.dismissNotice(id: try #require(harness.store.notices.first).id)
        #expect(await eventually { (try? await HostNotices(client: other).list(after: nil))?.notices.isEmpty == true })
        await harness.noticesTold()
        #expect(project.unseenEvent(of: hidden.tab) == .done)

        try await finishTurn()
        let standing = try await HostNotices(client: other).list(after: nil).notices
        try await HostNotices(client: other).dismiss(standing.map(\.id))
        #expect(await eventually { project.unseenEvent(of: hidden.tab) == nil })
        await other.disconnect()
    }

    @Test("A notice closed here, or whose tab the user opened, is dismissed on every client")
    func answeredHere() async throws {
        let harness = stoppedHarness()
        let hidden = try await hiddenAgent(harness)
        let project = hidden.project
        let tab = hidden.tab
        let pane = hidden.pane
        let other = try await otherClient(of: harness)
        ask(harness, pane)
        await harness.noticesTold()
        let shown = try #require(harness.store.notices.first)
        harness.store.dismissNotice(id: shown.id)
        #expect(await eventually { (try? await HostNotices(client: other).list(after: nil))?.notices.isEmpty == true })

        harness.store.handle(ClaudeHookEvent(name: .postToolUse, sessionID: pane.hookSession, agentID: pane.agentID))
        harness.store.handle(ClaudeHookEvent(name: .stop, sessionID: pane.hookSession, agentID: pane.agentID))
        await harness.noticesTold()
        #expect(harness.store.notices.map(\.kind) == [.finished])
        project.tabState.activate(tab)
        #expect(await eventually { (try? await HostNotices(client: other).list(after: nil))?.notices.isEmpty == true })
        await other.disconnect()
    }

    @Test("A turn done in sight is not shown and goes on every client; a question stays there until answered")
    func seenAtOnce() async throws {
        let harness = stoppedHarness()
        let hidden = try await hiddenAgent(harness)
        let project = hidden.project
        let tab = hidden.tab
        let pane = hidden.pane
        let other = try await otherClient(of: harness)
        let standing = { try? await HostNotices(client: other).list(after: nil).notices.map(\.kind) }
        func hear(_ name: ClaudeHookEvent.Name) async {
            harness.store.handle(ClaudeHookEvent(name: name, sessionID: pane.hookSession, agentID: pane.agentID))
            await harness.noticesTold()
        }
        project.tabState.activate(tab)
        ask(harness, pane)
        await harness.noticesTold()
        #expect(harness.store.notices.isEmpty)
        #expect(await standing() == [.needsYou])
        await hear(.postToolUse)
        #expect(await eventually { await standing() == [] })
        await hear(.stop)
        #expect(harness.store.notices.isEmpty)
        #expect(await eventually { await standing() == [] })
        await other.disconnect()
    }

    @Test("A server's agent with no pane here is shown by its notice's words; its troubles go to the machines")
    func agentWithoutPane() {
        let harness = stoppedHarness()
        let server = HostID(rawValue: "server-1")
        let servers = ServerNotices()
        harness.store.appNotices.hostNotices.delegate = servers
        var waiting = HostNotice(at: Timestamp(rawValue: 1), kind: .needsYou, subject: "agent:a")
        waiting.agentID = UUID().uuidString
        waiting.agent = .claude
        waiting.title = "ring-buffer"
        waiting.body = "Allow Bash?"
        harness.store.appNotices.hostNotices.take(NoticeFeed.Delivery(live: [waiting]), of: server)
        let shown = harness.store.noticeCenter.firstNotice { content in
            if case .agent(let state) = content { return state.kind == .needsYou && state.place == "ring-buffer" }
            return false
        }
        #expect(shown != nil)
        #expect(servers.posted == [waiting])
        // This Mac's own agents always have their panes: an unknown one is not shown.
        var own = waiting
        own.id = UUID()
        harness.store.appNotices.hostNotices.take(
            NoticeFeed.Delivery(live: [own]),
            of: harness.store.services.thisMacId
        )
        #expect(harness.store.noticeCenter.history.count { if case .agent = $0.content { true } else { false } } == 1)
    }

    @Test("What a server posted while this Mac was away is one summary; this Mac's own old news none")
    func away() {
        let harness = stoppedHarness()
        let servers = ServerNotices()
        harness.store.appNotices.hostNotices.delegate = servers
        let server = HostID(rawValue: "server-1")
        let waiting = HostNotice(at: Timestamp(rawValue: 1), kind: .needsYou, subject: "agent:a")
        let done = HostNotice(at: Timestamp(rawValue: 2), kind: .done, subject: "agent:b")
        harness.store.appNotices.hostNotices.take(NoticeFeed.Delivery(missed: [waiting, done]), of: server)
        harness.store.appNotices.hostNotices.take(
            NoticeFeed.Delivery(missed: [done]),
            of: harness.store.services.thisMacId
        )
        harness.store.appNotices.hostNotices.take(NoticeFeed.Delivery(missed: [done], complete: true), of: server)
        #expect(servers.away.count == 1)
        #expect(servers.away.first?.0 == server)
        #expect(servers.away.first?.1 == NoticeSummary(events: 2, waiting: 1))
    }

    @Test("How far this Mac read a machine's notices is kept in its cache for the next run")
    func positionKept() async throws {
        let harness = stoppedHarness()
        let pane = try await hiddenAgent(harness).pane
        ask(harness, pane)
        await harness.noticesTold()
        let id = harness.store.services.thisMacId
        let kept = try #require(harness.store.machines.caches[id]?.notices)
        let other = try await otherClient(of: harness)
        let head = try await HostNotices(client: other).list(after: nil).position
        #expect(kept == NoticePlace(journal: head.journal, seq: head.seq))
        await other.disconnect()
    }
}

/// What the servers' notices told the machine list.
@MainActor
private final class ServerNotices: HostNoticeRelayDelegate {
    private(set) var posted: [HostNotice] = []
    private(set) var away: [(HostID, NoticeSummary)] = []

    func noticesChanged(of host: HostID, posted: [HostNotice], dismissed: [HostNotice]) {
        self.posted += posted
    }

    func cameBack(host: HostID, _ summary: NoticeSummary) {
        away.append((host, summary))
    }
}
