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
        var transcript: TranscriptReading
    }

    private struct State {
        var feed = ConversationFeed()
        var latest: Reading?
        var failure: String?
        var pagesAsked = 0
        var work: Task<Void, Never>?
        var isStopped = false
    }

    /// An agent at work writes several times a second: each line of the stream is a message on the device's network.
    static let pause: Duration = .milliseconds(500)
    static let mostPagesAsked = 8

    private let state = Mutex(State())
    private let news: AsyncStream<Void>
    private let told: AsyncStream<Void>.Continuation

    init() {
        (news, told) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
    }

    deinit { told.finish() }

    func offer(_ transcript: TranscriptReading, of session: AgentSession?) {
        state.withLock { $0.latest = Reading(session: session, transcript: transcript) }
        told.yield()
    }

    func offerNothing(of session: AgentSession?) {
        state.withLock { state in
            let shown = state.latest.map(\.session) ?? (state.feed.hasBegun ? .some(state.feed.session) : nil)
            if let shown, shown == session { return }
            state.latest = Reading(session: session, transcript: TranscriptReading(items: []))
        }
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

    func item(_ number: Int, of revision: Int) throws(HostError) -> ConversationItem {
        try state.withLock { $0.feed }.item(number, of: revision)
    }

    /// Cancels `work` once the follow stops, at once when it did already: `work` may wait for a client that reads nothing.
    func ends(_ work: Task<Void, Never>) {
        let isStopped = state.withLock { state in
            state.work = work
            return state.isStopped
        }
        if isStopped { work.cancel() }
    }

    func stop() {
        let work = state.withLock { state in
            state.isStopped = true
            return state.work
        }
        work?.cancel()
        told.finish()
    }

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
                lines = state.feed.lines(to: latest.transcript, of: latest.session)
            }
            while state.pagesAsked > 0, state.feed.knowsEarlier {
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

    /// Its place is free once its work ended, not as a client says stop: else one that reads nothing has any number.
    func ended(_ id: UUID, of connection: FrameConnection) {
        let key = Key(connection: ObjectIdentifier(connection), id: id)
        _ = entries.withLock { $0.removeValue(forKey: key) }
    }
}
