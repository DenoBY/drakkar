import DrakkarModel
import DrakkarProtocol
import Foundation
import Testing

struct EventJournalTests {
    static let host = HostID(rawValue: "h1")

    static let unread = HostEventBody.unknown(kind: "x", payload: .null)

    func journal(capacity: Int = 100, events count: Int, head: UInt64 = 0) throws -> EventJournal {
        var journal = EventJournal(hostId: Self.host, runId: UUID(), capacity: capacity, head: head)
        for index in 0..<count {
            try journal.append(
                topic: index.isMultiple(of: 2) ? .agents : .inbox,
                key: "k\(index)",
                body: .unknown(kind: "changed", payload: .number(Double(index))),
                at: Timestamp(rawValue: Int64(index))
            )
        }
        return journal
    }

    @Test func seqGrowsByOneAcrossTopics() throws {
        let journal = try journal(events: 5)
        #expect(journal.events.map(\.seq) == [1, 2, 3, 4, 5])
        #expect(journal.head == 5)
        #expect(journal.events.allSatisfy { $0.hostId == Self.host })
    }

    @Test func replayGivesTheTopicsAfterSince() throws {
        let journal = try journal(events: 6)
        #expect(
            journal.replay(since: 2, topics: [.agents])
                == .tail(journal.events.filter { $0.seq > 2 && $0.topic == .agents })
        )
        #expect(journal.replay(since: 2, topics: [.agents, .inbox]).tail?.map(\.seq) == [3, 4, 5, 6])
        #expect(journal.replay(since: 6, topics: [.agents]) == .tail([]))
    }

    @Test func clientWithNothingGetsASnapshot() throws {
        #expect(try journal(events: 3).replay(since: nil, topics: [.agents]) == .snapshotNeeded)
    }

    @Test func gapPastTheKeptEventsGetsASnapshot() throws {
        let journal = try journal(capacity: 4, events: 10)
        #expect(journal.events.map(\.seq) == [7, 8, 9, 10])
        #expect(journal.replay(since: 5, topics: [.agents]) == .snapshotNeeded)
        #expect(journal.replay(since: 6, topics: [.agents, .inbox]).tail?.map(\.seq) == [7, 8, 9, 10])
    }

    @Test func seqFromTheFutureGetsASnapshot() throws {
        #expect(try journal(events: 3).replay(since: 9, topics: [.agents]) == .snapshotNeeded)
    }

    @Test func restartedJournalGoesOnAfterItsHead() throws {
        var journal = try journal(events: 0, head: 40)
        #expect(journal.replay(since: 40, topics: [.agents]) == .tail([]))
        #expect(journal.replay(since: 39, topics: [.agents]) == .snapshotNeeded)
        #expect(
            try journal.append(topic: .agents, key: "k", body: Self.unread, at: Timestamp(rawValue: 0)).seq == 41
        )
    }

    @Test func longRunKeepsExactlyCapacity() throws {
        let journal = try journal(capacity: 3, events: 1000)
        #expect(journal.events.map(\.seq) == [998, 999, 1000])
    }
}

struct EventCursorTests {
    static let host = HostID(rawValue: "h1")

    static let run = UUID()

    func event(_ seq: UInt64, host: HostID = host, run: UUID = run) throws -> HostEvent {
        try HostEvent(
            hostId: host,
            seq: seq,
            topic: .agents,
            key: "a",
            body: .unknown(kind: "status", payload: .null),
            at: Timestamp(rawValue: 0),
            runId: run
        )
    }

    func result(head: UInt64, events: [UInt64], snapshot: Bool = false) throws -> EventsSubscribeResult {
        try EventsSubscribeResult(
            hostId: Self.host,
            head: head,
            snapshots: snapshot ? [TopicSnapshot(topic: .agents, payload: .object([:]))] : nil,
            events: events.map { try event($0) },
            runId: Self.run
        )
    }

    @Test func firstReplayIsASnapshotThenLiveEvents() throws {
        var cursor = EventCursor()
        cursor.connected(to: Self.host, run: nil)
        #expect(cursor.since == nil)
        cursor.replayRequested()
        let deliveries = try cursor.apply(result(head: 10, events: [], snapshot: true))
        #expect(
            deliveries == [
                .snapshot(
                    EventPosition(hostId: Self.host, runId: Self.run, seq: 10),
                    [TopicSnapshot(topic: .agents, payload: .object([:]))]
                )
            ]
        )
        #expect(try cursor.receive(event(12)) == [.event(event(12))])
        #expect(cursor.since == 12)
    }

    @Test func liveEventsDuringTheReplayWaitAndRepeatsDrop() throws {
        var cursor = EventCursor()
        cursor.connected(to: Self.host, run: nil)
        cursor.replayRequested()
        #expect(try cursor.receive(event(13)).isEmpty)
        #expect(try cursor.receive(event(12)).isEmpty)
        let deliveries = try cursor.apply(result(head: 12, events: [11, 12]))
        #expect(try deliveries == [11, 12, 13].map { try .event(event($0)) })
        #expect(try cursor.receive(event(13)).isEmpty)
        #expect(try cursor.receive(event(14)) == [.event(event(14))])
    }

    @Test func liveEventsCoveredBySnapshotDrop() throws {
        var cursor = EventCursor()
        cursor.connected(to: Self.host, run: nil)
        cursor.replayRequested()
        _ = try cursor.receive(event(9))
        _ = try cursor.receive(event(11))
        let deliveries = try cursor.apply(result(head: 10, events: [], snapshot: true))
        #expect(deliveries.count == 2)
        #expect(try deliveries.last == .event(event(11)))
    }

    @Test func reconnectResumesFromLastSeq() throws {
        var cursor = EventCursor()
        cursor.connected(to: Self.host, run: nil)
        cursor.replayRequested()
        _ = try cursor.apply(result(head: 5, events: [], snapshot: true))
        _ = try cursor.receive(event(6))
        cursor.connected(to: Self.host, run: nil)
        #expect(cursor.since == 6)
    }

    @Test func anotherHostStartsFromNothing() throws {
        var cursor = EventCursor()
        cursor.connected(to: Self.host, run: nil)
        cursor.replayRequested()
        _ = try cursor.apply(result(head: 5, events: [], snapshot: true))
        cursor.connected(to: HostID(rawValue: "h2"), run: nil)
        #expect(cursor.since == nil)
        #expect(try cursor.receive(event(7)).isEmpty)
    }

    @Test func anotherRunOfTheHostStartsFromNothing() throws {
        let first = Self.run
        let second = UUID()
        var cursor = EventCursor()
        cursor.connected(to: Self.host, run: first)
        cursor.replayRequested()
        _ = try cursor.apply(result(head: 5, events: [], snapshot: true))
        #expect(try cursor.receive(event(6, run: first)) == [.event(event(6, run: first))])
        cursor.connected(to: Self.host, run: second)
        #expect(cursor.since == nil)
        #expect(try cursor.receive(event(7, run: first)).isEmpty)
    }

    @Test func aPositionResumesOnlyInItsRun() throws {
        let run = UUID()
        var same = EventCursor(after: EventPosition(hostId: Self.host, runId: run, seq: 6))
        same.connected(to: Self.host, run: run)
        #expect(same.since == 6)
        var restarted = EventCursor(after: EventPosition(hostId: Self.host, runId: run, seq: 6))
        restarted.connected(to: Self.host, run: UUID())
        #expect(restarted.since == nil)
        // A position whose run is not known counts in the run the connection reached.
        var unknown = EventCursor(after: EventPosition(hostId: Self.host, seq: 6))
        unknown.connected(to: Self.host, run: run)
        #expect(unknown.since == 6)
        #expect(unknown.runId == run)
    }

    @Test func deliveriesTellTheirRun() throws {
        let run = UUID()
        var cursor = EventCursor()
        cursor.connected(to: Self.host, run: run)
        cursor.replayRequested()
        var replay = try result(head: 5, events: [], snapshot: true)
        replay.runId = run
        let snapshot = cursor.apply(replay)
        #expect(snapshot.map(\.position) == [EventPosition(hostId: Self.host, runId: run, seq: 5)])
        let live = try cursor.receive(event(6, run: run))
        #expect(live.map(\.position) == [EventPosition(hostId: Self.host, runId: run, seq: 6)])
    }

    @Test func journalAndCursorReplayAGapExactly() throws {
        var journal = EventJournal(hostId: Self.host, runId: Self.run, capacity: 100)
        var cursor = EventCursor()
        cursor.connected(to: Self.host, run: nil)
        cursor.replayRequested()
        _ = cursor.apply(
            EventsSubscribeResult(hostId: Self.host, head: journal.head, snapshots: [], events: [], runId: Self.run)
        )
        var seen: [UInt64] = []
        for index in 0..<20 {
            let event = try journal.append(
                topic: .agents,
                key: "a",
                body: EventJournalTests.unread,
                at: Timestamp(rawValue: 0)
            )
            // The connection drops between the 8th and the 15th event.
            if index < 8 || index >= 15 { seen += cursor.receive(event).compactMap(\.seq) }
            if index == 14 {
                cursor.replayRequested()
                guard case .tail(let tail) = journal.replay(since: cursor.since, topics: [.agents]) else {
                    Issue.record("the journal still has the gap")
                    return
                }
                seen += cursor.apply(
                    EventsSubscribeResult(
                        hostId: Self.host,
                        head: journal.head,
                        snapshots: nil,
                        events: tail,
                        runId: Self.run
                    )
                )
                .compactMap(\.seq)
            }
        }
        #expect(seen == Array(1...20))
    }
}

extension JournalReplay {
    var tail: [HostEvent]? {
        if case .tail(let events) = self { events } else { nil }
    }
}

extension EventDelivery {
    var seq: UInt64? {
        if case .event(let event) = self { event.seq } else { nil }
    }
}
