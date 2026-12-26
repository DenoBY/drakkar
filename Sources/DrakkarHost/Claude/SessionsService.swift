import DrakkarModel
import DrakkarProtocol
import Synchronization

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The `sessions.*` group: the sessions of the host's agents on its own disk (``MachineSessions``).
///
/// A live stream sends only the latest state: what changes while the client has a window unconfirmed gives way
/// to what comes after it.
struct SessionsService: CallService {
    let sessions: any SessionStore
    /// The folders the agents worked in, newest first.
    let projects: @Sendable (_ worktreesRoot: URL?) async -> [AgentProject]
    /// The agents with sessions in the folders or deeper.
    let agents: @Sendable (_ folders: [URL]) async -> [AgentKind]
    let watches: Watches
    /// What the live streams follow the disk with; `nil` on a machine that cannot, which refuses them.
    let watcher: (any FolderWatcher)?
    /// Moves the sessions of a workspace that moves to another machine.
    let mover: any AgentSessionMoving

    var group: String { "sessions" }

    func answer(_ call: HostCall) async throws -> CallReply {
        let request = try call.params(SessionsCall.self)
        guard request.method == call.method else {
            throw RPCErrorObject(code: RPCErrorObject.invalidParams, message: "params of another method")
        }
        if let live = try await liveReply(to: request) { return live }
        switch request {
        case .list(let scope):
            return .streamed(await sessions.sessions(in: scope))
        case .transcript(let file, let agent):
            return .streamed(
                try await Self.answering {
                    try await sessions.transcript(at: file, of: agent)
                }
            )
        case .live:
            return .streamed(await sessions.liveSessions())
        case .stop(let id):
            await watches.stop(id)
            return .value(Empty())
        case .rename(let session, let title):
            try await Self.answering {
                try await sessions.rename(session, to: title)
            }
            return .value(Empty())
        case .hasTranscript, .title, .saveIndex, .projects, .agents:
            return await lookup(request)
        case .export, .import, .release, .abort:
            return try await move(request)
        case .watch, .follow, .watchLive:
            throw RPCErrorObject(code: RPCErrorObject.methodNotFound, message: call.method)
        }
    }

    /// The answer to a call of a workspace's move.
    private func move(_ request: SessionsCall) async throws -> CallReply {
        do {
            switch request {
            case .export(let move, let workspace, let workspaceID):
                return .streamed(try await mover.export(move, workspace: workspace, workspaceID: workspaceID))
            case .import(let move, let workspace, let workspaceID, let files):
                return .streamed(
                    try await mover.import(move, workspace: workspace, workspaceID: workspaceID, files: files)
                )
            case .release(let move):
                try await mover.release(move)
            case .abort(let move):
                try await mover.abort(move)
            default:
                throw RPCErrorObject(code: RPCErrorObject.invalidParams, message: "not a call of a move")
            }
            return .value(Empty())
        } catch let refusal as MoveRefusal {
            throw HostError.move(refusal)
        }
    }

    /// The answer to a call that looks something up or writes the index.
    private func lookup(_ request: SessionsCall) async -> CallReply {
        switch request {
        case .hasTranscript(let sessionID):
            .value(await sessions.hasTranscript(ofSession: sessionID))
        case .title(let sessionID, let directory):
            .value(await sessions.title(ofSession: sessionID, in: directory))
        case .projects(let worktreesRoot):
            .streamed(await projects(worktreesRoot))
        case .agents(let folders):
            .value(await agents(folders))
        default:
            await saveIndex()
        }
    }

    private func saveIndex() async -> CallReply {
        await sessions.saveIndex()
        return .value(Empty())
    }

    /// Runs `work`, a failure of the store as the client reads it.
    private static func answering<Value>(_ work: () async throws -> Value) async throws -> Value {
        // Workaround: the closure throws untyped, as Swift 6.4.2 on Linux crashes in IRGen on a closure with typed
        // throws here. Remove when the Linux job, on 6.4.x or later, builds `throws(SessionStoreError)` in its place.
        do {
            return try await work()
        } catch let error as SessionStoreError {
            throw HostError.sessions(error)
        }
    }

    /// The live stream a call opens; `nil` for a call answered once.
    ///
    /// - Throws: `refused(notOnThisMachine)` while the machine cannot watch its disk: a stream that never told of
    ///   a change would look like sessions that never change.
    private func liveReply(to request: SessionsCall) async throws(HostError) -> CallReply? {
        switch request {
        case .watch, .follow, .watchLive:
            guard let watcher, watcher.canWatch else { throw .refused(.notOnThisMachine) }
        default:
            return nil
        }
        switch request {
        case .watch(let scope, let id):
            let updates = sessions.sessionUpdates(in: scope)
            return await live(id) { stream in
                await Self.forwardLatest(updates, to: stream, state: ()) { _, summaries in [summaries] }
            }
        case .follow(let file, let agent, let id):
            let follow = sessions.followTranscript(at: file, of: agent)
            return await live(id) { stream in
                await Self.forward(follow, of: file, to: stream)
            }
        case .watchLive(let id):
            let updates = sessions.liveSessionUpdates()
            return await live(id) { stream in
                await Self.forwardLatest(updates, to: stream, state: ()) { _, presence in [presence] }
            }
        default:
            return nil
        }
    }

    /// A live stream that `work` writes until `sessions.stop` with `id` or the end of the connection.
    private func live(_ id: UUID, _ work: @escaping @Sendable (LiveStream) async -> Void) async -> CallReply {
        // Known before the answer goes: a stop that comes before the stream starts still stops it.
        await watches.expect(id)
        let watches = watches
        return .live { stream in
            let task = Task { await work(stream) }
            guard await watches.add(id, task) else {
                task.cancel()
                await task.value
                return
            }
            await withTaskCancellationHandler {
                await task.value
            } onCancel: {
                task.cancel()
            }
            await watches.remove(id, task)
        }
    }

    /// Sends a transcript as it is followed, a ``TranscriptLine`` a line, and a failure as its last line.
    private static func forward(
        _ follow: AsyncThrowingStream<[TranscriptItem], any Error>,
        of file: URL,
        to stream: LiveStream
    ) async {
        let (items, continuation) = AsyncStream.makeStream(of: Result<[TranscriptItem], SessionStoreError>.self)
        let reader = Task {
            do {
                for try await update in follow { continuation.yield(.success(update)) }
            } catch let error as SessionStoreError {
                continuation.yield(.failure(error))
            } catch {
                let reason = ErrorText.of(error)
                continuation.yield(.failure(.readFailed(path: file.path(percentEncoded: false), reason: reason)))
            }
            continuation.finish()
        }
        await forwardLatest(items, to: stream, state: [TranscriptItem]()) { sent, update -> [TranscriptLine] in
            switch update {
            case .success(let latest):
                defer { sent = latest }
                // A long transcript goes in parts: one line of all of it could outgrow what a client takes at once.
                return TranscriptLine.lines(from: sent, to: latest)
            case .failure(let error):
                return [.failed(error)]
            }
        }
        reader.cancel()
    }

    /// Sends the values of `values` on `stream`, a JSON line or a few each, until either ends.
    private static func forwardLatest<Value: Sendable, State, Line: Encodable>(
        _ values: AsyncStream<Value>,
        to stream: LiveStream,
        state: State,
        lines: (inout State, Value) -> [Line]
    ) async {
        await forwardLatest(values, state: state, lines: lines) { await write($0, to: stream) }
        stream.finish()
    }

    /// Hands the lines of each value of `values` to `write` until either ends.
    ///
    /// A value that comes while `write` is still waiting, such as for the client's window, takes the place of
    /// those not written yet: the client gets the latest.
    ///
    /// - Parameters:
    ///   - values: The values.
    ///   - state: What `lines` keeps from one value to the next, such as what the client has.
    ///   - lines: The lines of a value, given what was written before.
    ///   - write: Writes lines; false once they can no longer go.
    static func forwardLatest<Value: Sendable, State, Line>(
        _ values: AsyncStream<Value>,
        state: State,
        lines: (inout State, Value) -> [Line],
        write: ([Line]) async -> Bool
    ) async {
        let latest = Mutex<Value?>(nil)
        let (signals, signal) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let reader = Task {
            for await value in values {
                latest.withLock { $0 = value }
                signal.yield()
            }
            signal.finish()
        }
        var state = state
        for await _ in signals {
            guard
                let value = latest.withLock({ taken in
                    defer { taken = nil }; return taken
                })
            else { continue }
            guard await write(lines(&state, value)) else { break }
        }
        reader.cancel()
    }

    /// Writes `lines` on `stream`, a JSON value a line.
    ///
    /// - Returns: False once the stream is gone, or a line could not be written.
    private static func write<Line: Encodable>(_ lines: [Line], to stream: LiveStream) async -> Bool {
        let encoder = RPCCoding.encoder
        for line in lines {
            // A line left out would leave the client with a state the host does not have.
            guard let encoded = try? encoder.encode(line) else { return false }
            do {
                try await stream.write(Array(encoded) + [UInt8(ascii: "\n")])
            } catch {
                return false
            }
        }
        return true
    }
}
