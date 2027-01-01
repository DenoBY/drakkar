import DrakkarModel
import DrakkarProtocol
import Synchronization

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A group of methods the engine serves, such as `git.*`.
protocol CallService: Sendable {
    /// The group, the part of a method's name before its first dot.
    var group: String { get }

    /// Runs a call of the group.
    ///
    /// - Parameter call: The call.
    /// - Returns: How to answer it.
    /// - Throws: `HostError` or `RPCErrorObject` for the client; `CancellationError` when the client cancelled.
    func answer(_ call: HostCall) async throws -> CallReply
}

/// How a call is answered.
enum CallReply: Sendable {
    /// In the RPC answer.
    case value(any Codable & Sendable)
    /// On a stream the RPC answer names (`StreamedAnswer`): a result that can outgrow an RPC frame.
    case streamed(any Encodable & Sendable)
    /// On a stream the RPC answer names that stays open: `run` writes to it until it returns, the client
    /// stops it, or the connection ends, which cancel it.
    case live(@Sendable (LiveStream) async -> Void)
}

/// A call a client made, as a service sees it.
struct HostCall: Sendable {
    let method: String
    /// The whole request.
    let message: [UInt8]
    let connection: FrameConnection
    /// The connection of the client that made the call, as its handshake named it.
    let origin: String
    let peer: HostEngine.Peer
    /// What the call tells the subscribers of topics once it has run.
    let notices = ChangeNotices()

    /// Tells the subscribers of `topic` that the call changed what `key` names.
    ///
    /// - Parameters:
    ///   - topic: The topic.
    ///   - key: What changed, such as a repository's path.
    ///   - naming: Whether the event names the client that made the change, so the others read it again.
    func changed(_ topic: EventTopic, key: String, naming: Bool = false) {
        notices.post(ChangeNotice(topic: topic, key: key, origin: naming ? origin : nil))
    }

    /// Decodes the call's params.
    ///
    /// - Throws: `RPCErrorObject` with `invalidParams` when they do not fit `type`.
    func params<Params: Codable & Sendable>(_ type: Params.Type) throws(RPCErrorObject) -> Params {
        try RPCCoding.decode(RPCRequest<Params>.self, from: message).params
    }

    /// Reads what the client uploads for the call on `stream`, to its `end`, and decodes it.
    ///
    /// - Throws: `HostError.offline` when the connection ends first, `CancellationError` when the call is
    ///   cancelled, `RPCErrorObject` with `invalidParams` when the bytes do not decode as `type`.
    func upload<Upload: Decodable>(_ stream: UInt32, as type: Upload.Type) async throws -> Upload {
        let bytes = try await upload(stream)
        do {
            return try RPCCoding.decoder.decode(type, from: Data(bytes))
        } catch {
            throw RPCErrorObject(code: RPCErrorObject.invalidParams, message: "invalid upload")
        }
    }

    /// Reads the bytes the client uploads for the call on `stream`, to its `end`, as they are: the bytes of a
    /// file go up raw.
    ///
    /// - Parameters:
    ///   - stream: The client's stream the bytes come on.
    ///   - limit: The most bytes the call takes.
    ///   - patience: How long the stream may bring nothing, `nil` for as long as the connection lives.
    /// - Returns: The bytes, in the order they came.
    /// - Throws: `HostError.offline` when the connection ends first, `CancellationError` when the call is cancelled,
    ///   `HostError.refused(.tooLarge)` once more than `limit` bytes came, `HostError.refused(.uploadStalled)` once
    ///   `patience` ran out.
    func upload(_ stream: UInt32, atMost limit: Int = .max, patience: Duration? = nil) async throws -> [UInt8] {
        let inbound = await connection.inboundStream(stream)
        let watch = UploadWatch()
        let watching = patience.map { [connection] patience in
            // swiftlint:disable:next unowned_task - the timer of this wait
            Task { await watch.drop(stream, of: connection, onceSilentFor: patience) }
        }
        defer { watching?.cancel() }
        var bytes: [UInt8] = []
        var ended = false
        do {
            for try await chunk in inbound {
                watch.heard()
                // Leaving the stream counts the rest as processed: the client's window does not stay short.
                guard chunk.bytes.count <= limit - bytes.count else { throw HostError.refused(.tooLarge) }
                bytes += chunk.bytes
                await inbound.processed(chunk)
                if chunk.flags.contains(.end) { ended = true }
            }
        } catch let error as HostError {
            throw error
        } catch {
            throw HostError.offline
        }
        // An iteration cancelled stops early without throwing: what came is not the whole upload.
        try Task.checkCancellation()
        guard ended else { throw watch.isStalled ? HostError.refused(.uploadStalled) : HostError.offline }
        return bytes
    }
}

private final class UploadWatch: Sendable {
    private struct State {
        var heardAt = ContinuousClock.now
        var isStalled = false
    }

    private let state = Mutex(State())

    var isStalled: Bool { state.withLock { $0.isStalled } }

    func heard() {
        state.withLock { $0.heardAt = .now }
    }

    func drop(_ stream: UInt32, of connection: FrameConnection, onceSilentFor patience: Duration) async {
        while !isStalled {
            let heardAt = state.withLock { $0.heardAt }
            guard (try? await Task.sleep(until: heardAt + patience)) != nil else { return }
            state.withLock { $0.isStalled = $0.heardAt == heardAt }
        }
        await connection.discard(stream)
    }
}

/// A stream the host keeps sending on after the answer that opened it, such as a watch of a folder.
final class LiveStream: Sendable {
    let id: UInt32
    private let connection: FrameConnection
    private let offset = Mutex<UInt64>(0)
    private let finished = Atomic(false)
    /// A beat each time the connection dropped the stream's queue, for a stream that drops when lagging.
    let lags: AsyncStream<Void>
    private let lagged: AsyncStream<Void>.Continuation

    init(id: UInt32, connection: FrameConnection) {
        self.id = id
        self.connection = connection
        (lags, lagged) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
    }

    deinit {
        lagged.finish()
    }

    /// Makes the stream one whose queue drops when the client falls behind, as a terminal's does.
    ///
    /// Its owner then sends a snapshot of a newer epoch. Call it before the first chunk.
    func dropsWhenLagging() async {
        await connection.open(id, policy: .dropsWhenLagging)
    }

    /// Sends a chunk as it is, its stream set to this one, without waiting: for a stream that drops when lagging.
    func send(_ chunk: DataChunk) {
        var chunk = chunk
        chunk.stream = id
        // A connection that ended stops the stream's run.
        try? connection.send(chunk)
    }

    func flush() async {
        try? await connection.flush(id)
    }

    /// Tells the stream's owner that the connection dropped its queue.
    func lag() {
        lagged.yield()
    }

    /// Sends `bytes`, waiting while the client has more than a window unconfirmed.
    ///
    /// - Throws: When the connection ended, or `CancellationError` when the stream was stopped.
    func write(_ bytes: [UInt8]) async throws {
        for piece in stride(from: 0, to: bytes.count, by: DataChunk.maximumBytes) {
            let slice = Array(bytes[piece..<min(piece + DataChunk.maximumBytes, bytes.count)])
            let at = offset.withLock { offset in
                defer { offset += UInt64(slice.count) }
                return offset
            }
            try await connection.write(DataChunk(stream: id, offset: at, flags: [], bytes: slice))
        }
    }

    var isFinished: Bool { finished.load(ordering: .acquiring) }

    /// Ends the stream: its `end` goes out without waiting, so a stopped stream ends at once.
    func finish() {
        finished.store(true, ordering: .releasing)
        let at = offset.withLock { $0 }
        try? connection.send(DataChunk(stream: id, offset: at, flags: .end, bytes: []))
    }
}

/// An event a change tells the subscribers of its topic.
struct ChangeNotice: Sendable {
    let topic: EventTopic
    let key: String
    /// The connection of the client that made the change, `nil` for an event that does not name it.
    let origin: String?
}

/// The events a call posts while it runs, which the engine publishes once it has run: once for all its repeats,
/// as only the first run posts any.
final class ChangeNotices: Sendable {
    private let notices = Mutex<[ChangeNotice]>([])

    func post(_ notice: ChangeNotice) {
        notices.withLock { $0.append(notice) }
    }

    /// The events posted so far.
    var posted: [ChangeNotice] {
        notices.withLock { $0 }
    }
}
