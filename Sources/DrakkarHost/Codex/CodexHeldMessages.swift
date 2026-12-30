import DrakkarModel
import DrakkarProtocol

struct CodexHeldMessages: Sendable {
    enum Start: Sendable, Equatable {
        case started
        case refused
        case noSuchCall
    }

    private static let endingLimit = Duration.seconds(20)

    let reach: CodexTabReach
    let pane: String
    let session: String

    func sendNow() async throws(HostError) -> Bool {
        do throws(CodexQuestionError) {
            let link = try await reach.link(toPane: pane)
            defer { link.close() }
            // Before the queue: Codex refuses the id of a turn that is over, so one that took the first message goes on.
            let turn = try await lastTurn(over: link)
            guard let first = try await waiting(over: link).first else { return false }
            if try await begin(first, insteadOf: turn, over: link) { return true }
            guard try await waiting(over: link).contains(first) else { return true }
        } catch {
            reach.log?.error("Codex did not go on with its queue", error: error)
            switch error {
            case .refused: break
            case .noAnswer, .ended: throw .outcomeUnknown
            case .noProgram: throw .notFound
            }
        }
        throw .refused(.notSentNow)
    }

    private func begin(_ first: String, insteadOf turn: String?, over link: CodexTabLink)
        async throws(CodexQuestionError) -> Bool
    {
        switch try await start(over: link) {
        case .started: return true
        case .noSuchCall: return false
        case .refused: break
        }
        guard let turn, try await interrupt(turn, over: link) else { return false }
        if try await start(over: link) == .started { return true }
        await rest(over: link)
        if try await start(over: link) == .started { return true }
        guard try await waiting(over: link).contains(first) else { return true }
        let turnIsLostAndQueueStill = CodexQuestionError.noAnswer
        throw turnIsLostAndQueueStill
    }

    private func lastTurn(over link: CodexTabLink) async throws(CodexQuestionError) -> String? {
        try await link.ask(.turnNames(of: session, atMost: 1))["data"]?.arrayValue?.first?["id"]?.stringValue
    }

    private func interrupt(_ turn: String, over link: CodexTabLink) async throws(CodexQuestionError) -> Bool {
        do throws(CodexQuestionError) {
            _ = try await link.ask(.interrupt(turn: turn, of: session))
            return true
        } catch .refused(let reason) {
            reach.log?.debug("The turn of Codex was over before its interruption", detail: reason)
            return false
        }
    }

    private func waiting(over link: CodexTabLink) async throws(CodexQuestionError) -> [String] {
        let rows = try await link.ask(.queue(of: session))["data"]?.arrayValue
        guard let rows else { throw .noAnswer }
        return rows.compactMap { $0["id"]?.stringValue }
    }

    func start(over link: CodexTabLink) async throws(CodexQuestionError) -> Start {
        let question = CodexQuestion.startQueue(of: session)
        do throws(CodexQuestionError) {
            _ = try await link.ask(question)
            return .started
        } catch .refused(let reason) {
            reach.log?.debug("Codex did not start its queue", detail: reason)
            // Only a refusal of the call itself names it; that of a busy conversation does not.
            return reason.contains(question.method) ? .noSuchCall : .refused
        }
    }

    func rest(over link: CodexTabLink) async {
        _ = await TimeLimit.run(within: Self.endingLimit) { [session] in
            await link.told.contains {
                $0["method"] == "thread/status/changed" && $0["params"]?["threadId"]?.stringValue == session
                    && CodexThreadStatus($0["params"]?["status"])?.isActive == false
            }
        }
    }
}
