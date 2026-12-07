import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension SessionsCall: NamedCall {}

/// ``SessionStore`` of a machine: `sessions.*` on its host, which reads Claude Code's files on its own disk.
///
/// A live stream outlives the connection: when it drops, the stream opens again once the host is back and
/// starts with what is there then.
package struct HostSessionStore: SessionStore {
    private let client: HostClient
    private let failed: CallFailure

    /// Reaches the machine through `client`.
    ///
    /// - Parameters:
    ///   - client: The machine's client.
    ///   - failed: Told of a call that failed and that the store answers without, such as with no sessions.
    package init(client: HostClient, failed: @escaping CallFailure = { _, _ in }) {
        self.client = client
        self.failed = failed
    }

    package var renameNote: String { ClaudeSessionFacts.renameNote }

    package func copyFolders(inProject root: URL) -> [URL] {
        ClaudeSessionFacts.copyFolders(inProject: root)
    }

    package func sessions(in scope: SessionScope) async -> [SessionSummary] {
        await read(.list(scope: scope), as: [SessionSummary].self) ?? []
    }

    package func sessionUpdates(in scope: SessionScope) -> AsyncStream<[SessionSummary]> {
        let id = UUID()
        return HostLiveLines.lines(
            of: SessionsCall.watch(scope: scope, id: id),
            stop: SessionsCall.stop(id: id),
            as: [SessionSummary].self,
            on: client,
            buffering: .bufferingNewest(1)
        )
    }

    package func transcript(at file: URL) async throws(SessionStoreError) -> [TranscriptItem] {
        let call = SessionsCall.transcript(file: file)
        do throws(HostError) {
            let opened = try await client.open(
                RPCMethod<SessionsCall, StreamedAnswer>(call.method, changesState: false),
                call
            )
            return try await StreamedAnswer.read([TranscriptItem].self, from: opened.stream)
        } catch {
            throw Self.storeError(error, path: file)
        }
    }

    package func followTranscript(at file: URL) -> AsyncThrowingStream<[TranscriptItem], any Error> {
        let id = UUID()
        // Every line: each builds on the ones before.
        let lines = HostLiveLines.lines(
            of: SessionsCall.follow(file: file, id: id),
            stop: SessionsCall.stop(id: id),
            as: TranscriptLine.self,
            on: client,
            buffering: .unbounded
        )
        // The lines are laid before the buffer: the consumer gets the latest transcript.
        return AsyncThrowingStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let task = Task {
                // Each opening of the stream, after a drop too, starts with the whole transcript.
                var items: [TranscriptItem] = []
                for await line in lines {
                    if case .failed(let error) = line {
                        return continuation.finish(throwing: error)
                    }
                    guard let next = line.applied(to: items) else {
                        let reason = "The transcript could not be followed."
                        return continuation.finish(
                            throwing: SessionStoreError.readFailed(
                                path: file.path(percentEncoded: false),
                                reason: reason
                            )
                        )
                    }
                    items = next
                    if line.isWhole { continuation.yield(items) }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    package func liveSessions() async -> [AgentPresence] {
        await read(.live, as: [AgentPresence].self) ?? []
    }

    package func liveSessionUpdates() -> AsyncStream<[AgentPresence]> {
        let id = UUID()
        return HostLiveLines.lines(
            of: SessionsCall.watchLive(id: id),
            stop: SessionsCall.stop(id: id),
            as: [AgentPresence].self,
            on: client,
            buffering: .bufferingNewest(1)
        )
    }

    package func rename(_ session: SessionSummary, to title: String) async throws(SessionStoreError) {
        let call = SessionsCall.rename(session: session, title: title)
        // A change runs to its end, whatever the caller does.
        let result: Result<Empty, HostError> = await Task {
            do throws(HostError) {
                return .success(
                    try await client.call(RPCMethod<SessionsCall, Empty>(call.method, changesState: true), call)
                )
            } catch {
                return .failure(error)
            }
        }.value
        if case .failure(let error) = result { throw Self.storeError(error, path: session.transcript, writing: true) }
    }

    package func hasTranscript(ofSession sessionID: String) async -> Bool? {
        let call = SessionsCall.hasTranscript(sessionID: sessionID)
        do throws(HostError) {
            return try await client.call(RPCMethod<SessionsCall, Bool>(call.method, changesState: false), call)
        } catch {
            if error != .cancelled { failed(call.method, error) }
            return nil
        }
    }

    package func title(ofSession sessionID: String, in directory: URL) async -> SessionTitle? {
        let call = SessionsCall.title(sessionID: sessionID, directory: directory)
        do throws(HostError) {
            return try await client.call(RPCMethod<SessionsCall, SessionTitle?>(call.method, changesState: false), call)
        } catch {
            if error != .cancelled { failed(call.method, error) }
            return nil
        }
    }

    package func saveIndex() async {
        let call = SessionsCall.saveIndex
        do throws(HostError) {
            _ = try await client.call(RPCMethod<SessionsCall, Empty>(call.method, changesState: false), call)
        } catch {
            if error != .cancelled { failed(call.method, error) }
        }
    }

    /// Reads a call's answer from its stream.
    ///
    /// - Returns: The answer; `nil` when the call failed, which `failed` is told.
    private func read<Value: Decodable>(_ call: SessionsCall, as type: Value.Type) async -> Value? {
        do throws(HostError) {
            let opened = try await client.open(
                RPCMethod<SessionsCall, StreamedAnswer>(call.method, changesState: false),
                call
            )
            return try await StreamedAnswer.read(type, from: opened.stream)
        } catch {
            if error != .cancelled { failed(call.method, error) }
            return nil
        }
    }

    /// The store's error for a call about `path` that failed: the host's own, or one in the words the app
    /// uses for the connection, naming no machine.
    private static func storeError(_ error: HostError, path: URL, writing: Bool = false) -> SessionStoreError {
        if case .sessions(let error) = error { return error }
        let path = path.path(percentEncoded: false)
        let reason =
            switch error {
            case .offline: "Not connected."
            case .outcomeUnknown: "The result is unknown — check the session."
            default: "Something went wrong."
            }
        return writing ? .writeFailed(path: path, reason: reason) : .readFailed(path: path, reason: reason)
    }
}
