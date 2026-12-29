import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

struct CodexConversationFollow: Sendable {
    static let turnsAtEnd = 3
    static let turnsAtOnce = 50
    static let pauseBetweenReadings: Duration = .seconds(1)

    let file: URL
    let threads: CodexThreads
    let follower: any FileFollower

    func readings() -> AsyncThrowingStream<TranscriptReading, any Error> {
        AsyncThrowingStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let follow = Task {
                do {
                    try await read { continuation.yield($0) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in follow.cancel() }
        }
    }

    private func read(_ tell: (TranscriptReading) -> Void) async throws {
        let sizeBeforeReading = sizeOfFile
        let id = try CodexThread.idToRead(file)
        var conversation = CodexConversation()
        do throws(CodexQuestionError) {
            try await read(id, into: &conversation, tell)
        } catch {
            throw SessionStoreError.notRead(file, error)
        }
        for await _ in appends(from: sizeBeforeReading) {
            try? await read(id, into: &conversation, tell)
            try await Task.sleep(for: Self.pauseBetweenReadings)
        }
    }

    private func read(
        _ id: String,
        into conversation: inout CodexConversation,
        _ tell: (TranscriptReading) -> Void
    ) async throws(CodexQuestionError) {
        do throws(CodexQuestionError) {
            try await readFromTheEnd(id, into: &conversation, tell)
        } catch {
            guard case .refused = error else { throw error }
            conversation.take(whole: try await threads.turns(of: id))
            tell(conversation.reading)
        }
    }

    private func readFromTheEnd(
        _ id: String,
        into conversation: inout CodexConversation,
        _ tell: (TranscriptReading) -> Void
    ) async throws(CodexQuestionError) {
        var page = try await threads.turns(of: id, before: nil, atMost: Self.turnsAtEnd)
        var turns = page.turns
        if page.earlier != nil {
            if conversation.goOn(withEnd: turns) {
                tell(conversation.reading)
                // Codex tells a command left in the background, once it ends, in the turn that started it.
                let mayEarlierTurnsHaveChanged = turns.last?.mayStillRun == false
                guard mayEarlierTurnsHaveChanged else { return }
            } else if conversation.hasNothing {
                conversation.begin(withEnd: turns)
                tell(conversation.reading)
            }
        }
        while let cursor = page.earlier {
            guard !Task.isCancelled else { return }
            page = try await threads.turns(of: id, before: cursor, atMost: Self.turnsAtOnce)
            turns = page.turns + turns
        }
        conversation.take(whole: turns)
        tell(conversation.reading)
    }

    private var sizeOfFile: UInt64 {
        let attributes = try? FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false))
        return attributes?[.size] as? UInt64 ?? 0
    }

    private func appends(from size: UInt64) -> AsyncStream<Void> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let reading = Task {
                do {
                    for try await _ in follower.appends(to: file, from: size) { continuation.yield() }
                } catch {
                    // The conversation stays as it was read.
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in reading.cancel() }
        }
    }
}

extension CodexThread {
    static func idToRead(_ file: URL) throws(SessionStoreError) -> String {
        guard let id = id(ofFile: file) else {
            let path = file.path(percentEncoded: false)
            throw .readFailed(path: path, reason: "This is no conversation of Codex.")
        }
        return id
    }
}

extension SessionStoreError {
    static func notRead(_ file: URL, _ error: CodexQuestionError) -> SessionStoreError {
        .readFailed(path: file.path(percentEncoded: false), reason: ErrorText.of(error))
    }
}
