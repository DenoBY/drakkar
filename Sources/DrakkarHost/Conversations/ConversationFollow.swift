import DrakkarModel
import DrakkarProtocol
import Synchronization

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// One conversation a client follows: its latest reading and the pages asked for, written on the client's stream in one
/// order, so a page always fits what the client has.
final class ConversationFollow: Sendable {
    private struct Reading {
        var session: AgentSession?
        var items: [TranscriptItem]
    }

    private struct State {
        var feed = ConversationFeed()
        var latest: Reading?
        var failure: String?
        var pagesAsked = 0
    }

    /// An agent at work writes several times a second: each line of the stream is a message of the phone's network.
    static let pause: Duration = .milliseconds(500)
    static let mostPagesAsked = 8

    private let state = Mutex(State())
    private let news: AsyncStream<Void>
    private let told: AsyncStream<Void>.Continuation

    init() {
        (news, told) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
    }

    deinit { told.finish() }

    func offer(_ items: [TranscriptItem], of session: AgentSession?) {
        state.withLock { $0.latest = Reading(session: session, items: items) }
        told.yield()
    }

    func fail(_ reason: String) {
        state.withLock { $0.failure = reason }
        told.yield()
    }

    func askEarlier() throws(HostError) {
        let isTaken = state.withLock { state in
            guard state.pagesAsked < Self.mostPagesAsked else { return false }
            state.pagesAsked += 1
            return true
        }
        guard isTaken else { throw .refused(.tooMuchAtOnce) }
        told.yield()
    }

    func item(_ number: Int, of revision: Int) throws(HostError) -> TranscriptItem {
        try state.withLock { $0.feed }.item(number, of: revision)
    }

    func stop() { told.finish() }

    func run(_ write: (ConversationLine) async -> Bool) async {
        for await _ in news {
            for line in nextLines() {
                guard await write(line) else { return }
                if case .failed = line { return }
            }
        }
    }

    private func nextLines() -> [ConversationLine] {
        state.withLock { state in
            var lines: [ConversationLine] = []
            if let latest = state.latest {
                state.latest = nil
                lines = state.feed.lines(to: latest.items, of: latest.session)
            }
            while state.pagesAsked > 0, state.feed.revision > 0 {
                state.pagesAsked -= 1
                lines.append(state.feed.earlier())
            }
            if let failure = state.failure { lines.append(.failed(failure)) }
            return lines
        }
    }
}

final class ConversationFollows: Sendable {
    private struct Key: Hashable {
        let connection: ObjectIdentifier
        let id: UUID
    }

    private final class Entry: Sendable {
        weak let follow: ConversationFollow?

        init(_ follow: ConversationFollow) { self.follow = follow }
    }

    private let entries = Mutex<[Key: Entry]>([:])

    func begin(_ id: UUID, of connection: FrameConnection, atMost limit: Int) throws(HostError) -> ConversationFollow {
        let key = Key(connection: ObjectIdentifier(connection), id: id)
        let follow = ConversationFollow()
        let refusal: HostError? = entries.withLock { entries in
            // An answer nobody took leaves no stream to end it.
            entries = entries.filter { $0.value.follow != nil }
            guard entries[key] == nil else { return .conflict }
            guard entries.keys.count(where: { $0.connection == key.connection }) < limit else {
                return .refused(.tooMuchAtOnce)
            }
            entries[key] = Entry(follow)
            return nil
        }
        if let refusal { throw refusal }
        return follow
    }

    func find(_ id: UUID, of connection: FrameConnection) throws(HostError) -> ConversationFollow {
        let key = Key(connection: ObjectIdentifier(connection), id: id)
        guard let follow = entries.withLock({ $0[key]?.follow }) else { throw .notFound }
        return follow
    }

    func end(_ id: UUID, of connection: FrameConnection) {
        let key = Key(connection: ObjectIdentifier(connection), id: id)
        entries.withLock { $0.removeValue(forKey: key) }?.follow?.stop()
    }
}
