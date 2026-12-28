import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

package struct PendingAskParams: Codable, Hashable, Sendable {
    package var id: PendingAsk.ID

    package init(id: PendingAsk.ID) {
        self.id = id
    }
}

package struct PendingAskAnswerParams: Codable, Hashable, Sendable {
    package var id: PendingAsk.ID
    package var answer: PendingAskAnswer

    package init(id: PendingAsk.ID, answer: PendingAskAnswer) {
        self.id = id
        self.answer = answer
    }
}

/// What came of an answer; one this build does not know still decodes.
package struct PendingAskOutcome: RawRepresentable, Codable, Hashable, Sendable {
    package let rawValue: String

    package init(rawValue: String) {
        self.rawValue = rawValue
    }

    package static let accepted = PendingAskOutcome(rawValue: "accepted")
    /// Another client was first, or the agent's terminal.
    package static let alreadyAnswered = PendingAskOutcome(rawValue: "alreadyAnswered")
    /// Nobody waits for the answer any more.
    package static let agentGone = PendingAskOutcome(rawValue: "agentGone")
}

/// How an ask ended, as far as its host knows.
package struct PendingAskEnd: Codable, Hashable, Sendable {
    /// The name of the device or Mac it was answered on; without `answer`, of the Mac in whose terminal the agent went
    /// past it, answered or not.
    package var place: String?
    package var answer: PendingAskAnswer.Kind?

    package init(place: String? = nil, answer: PendingAskAnswer.Kind? = nil) {
        self.place = place
        self.answer = answer
    }
}

extension HostError.RefusalReason {
    /// The client approves an ask it has only a part of: it takes the whole with `agent.pendingAsk` first.
    package static let askNotReadWhole = HostError.RefusalReason(rawValue: "askNotReadWhole")
    package static let answerNotTaken = HostError.RefusalReason(rawValue: "answerNotTaken")
}

extension RPCMethod where Params == PendingAskParams, Result == StreamedAnswer {
    /// The whole ``PendingAsk``, which the topic `pendingAsks` may carry cut; `notFound` once it is closed.
    package static var agentPendingAsk: Self { Self("agent.pendingAsk", changesState: false) }
}

extension RPCMethod where Params == PendingAskAnswerParams, Result == PendingAskOutcome {
    /// Answers an ask; `unauthorized` for a connection the host takes no answers from.
    package static var agentAnswerAsk: Self { Self("agent.answerAsk", changesState: true) }
}

extension RPCMethod where Params == PendingAskParams, Result == Empty {
    /// Leaves an ask to the agent's terminal, where its question then shows.
    package static var agentReturnAsk: Self { Self("agent.returnAsk", changesState: true) }
}

extension HostClient {
    package func pendingAsk(_ id: PendingAsk.ID) async throws(HostError) -> PendingAsk {
        let opened = try await open(.agentPendingAsk, PendingAskParams(id: id))
        return try await StreamedAnswer.read(PendingAsk.self, from: opened.stream)
    }
}
