import Synchronization

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The changes a client's store sends its host: each goes out under a `requestKey` it keeps until the host
/// confirms it, so one whose outcome is unknown goes out again and still runs once.
///
/// A change that did not reach the host (`offline`) or that the host may have run (`outcomeUnknown`) stays
/// unconfirmed: it goes out again before the next change and when the store is read, and is laid over what is
/// read. Once the host may have forgotten its `requestKey` (``HostClient/changeRetryLimit`` after it was first
/// tried, or another run of the host than the one it went out to), or the host refused it, it is dropped, and the
/// store is read again as after another client's change. While no host is connected, none is another run.
///
/// A change is kept as the caller made it; `prepare` turns it into what goes out, before each sending and each
/// overlay, so what the host told meanwhile, such as a task's new number, applies to the changes still waiting.
final class StoreChanges<Call: Codable & Sendable, Answer: Codable & Sendable>: Sendable {
    /// Told of what the host answered to the change of a key.
    typealias Answered = @Sendable (_ key: String, _ answer: Answer) -> Void

    /// A change not confirmed yet, with what a repeat must carry for the host to run it once.
    struct Change: Sendable {
        var key: String
        var call: Call
        var requestKey = UUID()
        /// When it was first tried.
        var tried: ContinuousClock.Instant?
        /// The run of the host it went out to; `nil` while it never went out.
        var run: UUID?
    }

    private let client: HostClient
    private let method: @Sendable (Call) -> String
    private let prepare: @Sendable (Call, String) -> Call
    private let failed: CallFailure
    private let answered: Answered
    private let unconfirmed = Mutex<[Change]>([])
    private let rereads = Mutex<[UUID: AsyncStream<String?>.Continuation]>([:])

    /// Sends the changes through `client`.
    ///
    /// - Parameters:
    ///   - client: The machine's client.
    ///   - method: The method of a call.
    ///   - prepare: What a change of a key goes out as, given what the host answered before; the change as it is by
    ///     default.
    ///   - failed: Told of a change dropped and of a read that failed.
    ///   - answered: Told of what the host answered to a change.
    init(
        client: HostClient,
        method: @escaping @Sendable (Call) -> String,
        prepare: @escaping @Sendable (Call, String) -> Call = { call, _ in call },
        failed: @escaping CallFailure,
        answered: @escaping Answered = { _, _ in }
    ) {
        self.client = client
        self.method = method
        self.prepare = prepare
        self.failed = failed
        self.answered = answered
    }

    /// Sends the change `call` of `key` once the changes before it are confirmed.
    func send(_ call: Call, key: String) async {
        unconfirmed.withLock { $0.append(Change(key: key, call: call)) }
        await sendUnconfirmed()
    }

    /// Sends the unconfirmed changes again in their order, up to one that stays unconfirmed.
    func sendUnconfirmed() async {
        while let change = unconfirmed.withLock({ $0.first }) {
            guard await send(change) else { return }
        }
    }

    /// The unconfirmed changes of `key`, or of every key for `nil`, in their order and as they go out: what is read
    /// is behind them.
    func unconfirmed(of key: String?) -> [Call] {
        let changes = unconfirmed.withLock { $0.filter { key == nil || $0.key == key } }
        return changes.map { prepare($0.call, $0.key) }
    }

    /// Takes the unconfirmed changes out, in their order, for another client's store to send
    /// (``send(taken:)``): none goes out here again.
    func takeUnconfirmed() -> [Change] {
        unconfirmed.withLock { changes in
            defer { changes = [] }
            return changes
        }
    }

    /// Sends the changes another client's store of the same host took out, after those here, under their own
    /// `requestKey`: one the host ran already is answered from its memory, not run over a later change.
    func send(taken: [Change]) async {
        unconfirmed.withLock { $0 += taken }
        await sendUnconfirmed()
    }

    /// Reads a value of the store from the host's stream.
    ///
    /// - Returns: The value; `nil` when the call failed, which `failed` is told.
    func load<Params: Codable & Sendable, Value: Decodable>(
        _ params: Params,
        _ method: String,
        as type: Value.Type
    ) async -> Value? {
        do throws(HostError) {
            let opened = try await client.open(RPCMethod<Params, StreamedAnswer>(method, changesState: false), params)
            return try await StreamedAnswer.read(type, from: opened.stream)
        } catch {
            if error != .cancelled { failed(method, error) }
            return nil
        }
    }

    /// Returns the keys of a topic's events another client caused, and of the changes dropped here: the host
    /// tells who changed what.
    ///
    /// - Parameters:
    ///   - topic: The topic.
    ///   - keyOf: The key an event tells of, `nil` for an event of the topic that is not the store's.
    /// - Returns: The keys in the host's order; `nil` when the host cannot tell which keys changed, as when the
    ///   subscription starts or after a gap in its journal: then any may have.
    func changes(
        of topic: EventTopic,
        keyOf: @escaping @Sendable (HostEvent) -> String? = { $0.key }
    ) -> AsyncStream<String?> {
        let client = client
        let own = client.connectionID.uuidString
        let id = UUID()
        let (stream, continuation) = AsyncStream<String?>.makeStream()
        rereads.withLock { $0[id] = continuation }
        let task = Task {
            for await delivery in client.follow([topic], afterLag: .whereItStopped) {
                switch delivery {
                case .snapshot:
                    // A change made before the subscription, or in a gap of the journal, is not told.
                    continuation.yield(nil)
                case .event(let event):
                    if !Self.isOwn(event, of: own), let key = keyOf(event) { continuation.yield(key) }
                }
            }
            continuation.finish()
        }
        continuation.onTermination = { [weak self] _ in
            task.cancel()
            _ = self?.rereads.withLock { $0.removeValue(forKey: id) }
        }
        return stream
    }

    private static func isOwn(_ event: HostEvent, of connection: String) -> Bool {
        guard let origin = origin(of: event) else { return false }
        return origin == connection || ChangeOrigin.isDevice(origin, on: connection)
    }

    /// The connection of the client whose change `event` tells, `nil` when it names none.
    private static func origin(of event: HostEvent) -> String? {
        switch event.body {
        case .changed(_, _, let origin): origin
        case .workspaceListed(_, let told): told.origin
        default: nil
        }
    }

    /// Sends one change, once, to its end, as a change is never cancelled.
    ///
    /// - Returns: True once it is confirmed or dropped; false while it stays unconfirmed.
    private func send(_ change: Change) async -> Bool {
        let now = ContinuousClock.now
        let tried = change.tried ?? now
        if now - tried > client.changeRetryLimit {
            await drop(change, .outcomeUnknown)
            return true
        }
        if let sent = change.run {
            // Without a connection the host's run is not known: the change waits for one.
            guard let run = await client.run else { return false }
            if run != sent {
                await drop(change, .outcomeUnknown)
                return true
            }
        }
        let client = client
        let call = prepare(change.call, change.key)
        let method = method(call)
        let result: Result<Answer, HostError> = await Task {
            do throws(HostError) {
                let rpc = RPCMethod<Call, Answer>(method, changesState: true)
                return .success(try await client.call(rpc, call, requestKey: change.requestKey))
            } catch {
                return .failure(error)
            }
        }.value
        switch result {
        case .success(let answer):
            unconfirmed.withLock { $0.removeAll { $0.requestKey == change.requestKey } }
            await client.forget(change: change.requestKey)
            answered(change.key, answer)
            return true
        case .failure(.offline):
            update(change) { $0.tried = tried }
            return false
        case .failure(.outcomeUnknown):
            let sent = await client.run(reachedBy: change.requestKey)
            update(change) { kept in
                kept.tried = tried
                kept.run = sent ?? kept.run
            }
            return false
        case .failure(let error):
            await drop(change, error)
            return true
        }
    }

    private func update(_ change: Change, _ body: (inout Change) -> Void) {
        unconfirmed.withLock { changes in
            guard let index = changes.firstIndex(where: { $0.requestKey == change.requestKey }) else { return }
            body(&changes[index])
        }
    }

    /// Drops a change the host refused or may have forgotten, and has its key read again.
    private func drop(_ change: Change, _ error: HostError) async {
        await client.forget(change: change.requestKey)
        let found = unconfirmed.withLock { changes in
            let count = changes.count
            changes.removeAll { $0.requestKey == change.requestKey }
            return changes.count != count
        }
        guard found else { return }
        failed(method(change.call), error)
        for continuation in rereads.withLock({ Array($0.values) }) { continuation.yield(change.key) }
    }
}
