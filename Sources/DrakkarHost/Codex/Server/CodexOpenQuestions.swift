import DrakkarModel
import Synchronization

final class CodexOpenQuestions: Sendable {
    private typealias Answer = Result<JSONValue, CodexQuestionError>

    private struct State {
        var lastID = 0
        var asked: [Int: CheckedContinuation<Answer, Never>] = [:]
        var hasEnded = false
    }

    private let state = Mutex(State())

    var hasEnded: Bool { state.withLock(\.hasEnded) }

    /// A server out of time is given up with its connection.
    func ask(
        _ question: CodexQuestion,
        within limit: Duration,
        send: @escaping @Sendable (JSONValue) async -> Void,
        giveUp: @escaping @Sendable () -> Void
    ) async throws(CodexQuestionError) -> JSONValue {
        let id = state.withLock { state in
            state.lastID += 1
            return state.lastID
        }
        let overdue = Task {
            try? await Task.sleep(for: limit)
            guard !Task.isCancelled else { return }
            answer(id, .failure(.noAnswer))
            // One that hangs answers nothing after either.
            giveUp()
        }
        defer { overdue.cancel() }
        return try await withCheckedContinuation { continuation in
            let isListening = state.withLock { state in
                if !state.hasEnded { state.asked[id] = continuation }
                return !state.hasEnded
            }
            guard isListening else { return continuation.resume(returning: .failure(.ended)) }
            // swiftlint:disable:next unowned_task - writes one question of the connection
            Task {
                await send([
                    "id": .number(Double(id)), "method": .string(question.method), "params": question.parameters,
                ])
            }
        }.get()
    }

    func take(answer message: JSONValue) {
        guard let id = message["id"]?.intValue else { return }
        if let result = message["result"] {
            answer(id, .success(result))
        } else {
            answer(id, .failure(.refused(message["error"]?["message"]?.stringValue ?? "no reason given")))
        }
    }

    func end() {
        let left = state.withLock { state in
            state.hasEnded = true
            defer { state.asked = [:] }
            return state.asked.values
        }
        for continuation in left { continuation.resume(returning: .failure(.ended)) }
    }

    private func answer(_ id: Int, _ answer: Answer) {
        state.withLock { $0.asked.removeValue(forKey: id) }?.resume(returning: answer)
    }
}
