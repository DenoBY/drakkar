import DrakkarModel
import DrakkarProtocol

struct CodexModelOfChat: Sendable {
    let reach: CodexTabReach
    let pane: String
    let session: String

    func set(_ model: String) async throws(HostError) {
        let isSet: Bool
        do throws(CodexQuestionError) {
            isSet = try await isOfferedAndSet(model)
        } catch {
            reach.log?.error("Codex did not take a model", error: error)
            throw Self.failure(error)
        }
        guard isSet else { throw .refused(.modelNotOffered) }
    }

    private func isOfferedAndSet(_ model: String) async throws(CodexQuestionError) -> Bool {
        let link = try await reach.link(toPane: pane)
        defer { link.close() }
        // Codex takes any name here and fails at the next turn.
        guard let row = try await row(of: model, over: link) else { return false }
        let thread = try await link.ask(.thread(session, withTurns: false))["thread"]
        let effort = Self.effort(for: row, insteadOf: thread?["reasoningEffort"]?.stringValue)
        _ = try await link.ask(.setModel(model, effort: effort, ofThread: session))
        return true
    }

    private func row(of model: String, over link: CodexTabLink) async throws(CodexQuestionError) -> JSONValue? {
        var cursor: String?
        repeat {
            let page = try await link.ask(.models(after: cursor))
            let row = page["data"]?.arrayValue?.first {
                $0["model"]?.stringValue == model && $0["hidden"]?.boolValue != true
            }
            if let row { return row }
            cursor = page["nextCursor"]?.stringValue
        } while cursor != nil
        return nil
    }

    private static func effort(for row: JSONValue, insteadOf effort: String?) -> String? {
        let known = (row["supportedReasoningEfforts"]?.arrayValue ?? []).compactMap {
            $0["reasoningEffort"]?.stringValue
        }
        guard let effort, !known.isEmpty, !known.contains(effort) else { return nil }
        return row["defaultReasoningEffort"]?.stringValue
    }

    private static func failure(_ error: CodexQuestionError) -> HostError {
        switch error {
        case .noAnswer: .outcomeUnknown
        case .ended, .noProgram: .notFound
        case .refused: .internal
        }
    }
}
