import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A connection to a tab's server for what is asked of the user, beside the one ``CodexLiveSource`` follows the tab by.
///
/// It names itself as that one does: Codex puts the name of the client that came last into its requests to the model.
final class CodexTabLink: Sendable {
    private static let limit = Duration.seconds(10)

    /// The server's own requests and news, in their order; for one reader.
    let told: AsyncStream<JSONValue>
    private let telling: AsyncStream<JSONValue>.Continuation
    private let wire: CodexWebSocketWire
    private let questions = CodexOpenQuestions()

    private init(_ wire: CodexWebSocketWire) {
        self.wire = wire
        (told, telling) = AsyncStream.makeStream(of: JSONValue.self)
    }

    static func open(to socket: String, by dialer: any CodexServerDialing) async throws(CodexQuestionError)
        -> CodexTabLink
    {
        let opened = await TimeLimit.run(within: limit) {
            try? await CodexWebSocketWire.open(dialer.connect(to: socket))
        }
        guard let wire = opened ?? nil else { throw .ended }
        let link = CodexTabLink(wire)
        // swiftlint:disable:next unowned_task - reads one connection, which ends it
        Task { await link.read() }
        do throws(CodexQuestionError) {
            _ = try await link.ask(
                CodexQuestion(method: CodexRequest.initialize.method, parameters: CodexRequest.initialize.parameters)
            )
        } catch {
            link.close()
            throw error
        }
        await link.send(["method": "initialized"])
        return link
    }

    func ask(_ question: CodexQuestion) async throws(CodexQuestionError) -> JSONValue {
        try await questions.ask(question, within: Self.limit) {
            await self.send($0)
        } giveUp: {
            self.close()
        }
    }

    func send(_ message: JSONValue) async {
        guard let text = try? JSONEncoder().encode(message).lossyUTF8 else { return }
        do {
            try await wire.send(text)
        } catch {
            close()
        }
    }

    func close() {
        wire.close()
        questions.end()
        telling.finish()
    }

    private func read() async {
        while let text = try? await wire.next() {
            guard let message = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)) else { continue }
            if message["method"] == nil { questions.take(answer: message) } else { telling.yield(message) }
        }
        close()
    }
}
