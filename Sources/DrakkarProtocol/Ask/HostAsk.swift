import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension AskCall: NamedCall {}

/// Questions about the code of a machine's copies and their conversations, through its host (`ask.*`).
///
/// A question is a stream that lasts as long as it does: a drop of the connection ends it and stops the agent, as a
/// question cannot go on on another connection.
package struct HostAsk: Sendable {
    private let client: HostClient

    package init(client: HostClient) {
        self.client = client
    }

    /// Asks `question`: its id, for ``stop(_:)``, and its lines.
    ///
    /// The lines end after `.finished`, `.failed` or `.programNotFound`, or without any of them when the connection
    /// drops or the question is stopped. Letting the lines go stops the question on the host.
    package func ask(_ question: AskQuestion) -> (id: UUID, lines: AsyncStream<AskLine>) {
        let id = UUID()
        let call = AskCall.question(question, id: id)
        let stop = AskCall.stop(id: id)
        let (lines, continuation) = AsyncStream.makeStream(of: AskLine.self)
        let client = client
        let task = Task {
            defer { continuation.finish() }
            guard
                let opened = try? await client.open(
                    RPCMethod<AskCall, StreamedAnswer>(call.method, changesState: false),
                    call
                )
            else {
                continuation.yield(.failed(reason: "Not connected.", output: ""))
                return
            }
            _ = await HostLiveLines.read(opened.stream, as: AskLine.self, into: continuation)
        }
        continuation.onTermination = { termination in
            guard case .cancelled = termination else { return }
            task.cancel()
            Task { _ = try? await client.call(RPCMethod<AskCall, Empty>(stop.method, changesState: false), stop) }
        }
        return (id, lines)
    }

    /// Stops the question `id`; returns once its agent's program is gone, so its session may be resumed.
    package func stop(_ id: UUID) async throws(HostError) {
        _ = try await call(.stop(id: id), as: Empty.self)
    }

    /// The conversations of `project`.
    package func conversations(of project: String) async throws(HostError) -> [AskConversation] {
        let call = AskCall.conversations(project: project)
        let opened = try await client.open(RPCMethod<AskCall, StreamedAnswer>(call.method, changesState: false), call)
        return try await StreamedAnswer.read([AskConversation].self, from: opened.stream)
    }

    /// Keeps `conversation` among those of `project`, in place of the one of its session.
    package func save(_ conversation: AskConversation, project: String) async throws(HostError) {
        _ = try await call(.save(project: project, conversation: conversation), as: Empty.self)
    }

    /// Drops the conversation of `sessionID` from those of `project`.
    package func delete(sessionID: String, project: String) async throws(HostError) {
        _ = try await call(.delete(project: project, sessionID: sessionID), as: Empty.self)
    }

    /// Removes the history of sessions the host keeps for the copy at `copy`, as the copy goes.
    package func forgetCopy(_ copy: URL) async throws(HostError) {
        _ = try await call(.forgetCopy(copy: copy.path(percentEncoded: false)), as: Empty.self)
    }

    private func call<Result: Codable & Sendable>(_ call: AskCall, as type: Result.Type) async throws(HostError)
        -> Result
    {
        try await client.call(RPCMethod<AskCall, Result>(call.method, changesState: call.changesState), call)
    }
}
