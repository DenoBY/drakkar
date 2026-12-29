import DrakkarModel
import Synchronization

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

final class CodexWaitingThread: Sendable {
    private struct State {
        var asks: CodexThreadAsks
        var answering: [PendingAsk.ID: AsyncStream<Void>.Continuation] = [:]
    }

    private static let answerLimit = Duration.seconds(10)

    private let link: CodexTabLink
    private let news: AsyncStream<PendingAskNews>.Continuation
    private let state: Mutex<State>
    private let answered: @Sendable (PendingAskAnswer) -> Void

    init(
        _ thread: String,
        of seat: AgentSeat,
        over link: CodexTabLink,
        telling news: AsyncStream<PendingAskNews>.Continuation,
        answered: @escaping @Sendable (PendingAskAnswer) -> Void
    ) {
        self.link = link
        self.news = news
        self.answered = answered
        state = Mutex(State(asks: CodexThreadAsks(thread: thread, seat: seat)))
    }

    /// Returns once the thread went on; a connection lost before that throws.
    func follow() async throws(CodexQuestionError) {
        defer { leave() }
        let thread = state.withLock(\.asks.thread)
        let answer = try await link.ask(CodexThreadAsks.subscription(to: thread))
        state.withLock { $0.asks.subscribed(answer) }
        if state.withLock(\.asks.isOver) { return }
        for await message in link.told {
            let steps = state.withLock { $0.asks.take(message, at: Date()) }
            for step in steps { take(step) }
            if state.withLock(\.asks.isOver) { return }
        }
        throw .ended
    }

    private func take(_ step: CodexThreadAsks.Step) {
        switch step {
        case .appeared(let ask):
            let id = ask.id
            let delivery = PendingAskDelivery {
                await self.give($0, to: id)
            } release: {
                self.forget(id)
            }
            news.yield(.appeared(ask, delivery))
        case .closed(let id):
            if let answering = state.withLock({ $0.answering.removeValue(forKey: id) }) {
                answering.yield()
                answering.finish()
            } else {
                news.yield(.closed(id))
            }
        }
    }

    /// True once the server let every client know that the request is answered: it says nothing to the answer itself.
    private func give(_ answer: PendingAskAnswer, to id: PendingAsk.ID) async -> Bool {
        let (taken, taking) = AsyncStream<Void>.makeStream()
        let message = state.withLock { state -> JSONValue? in
            guard let open = state.asks.open[id], let result = open.ask.result(of: answer) else { return nil }
            state.answering[id] = taking
            return ["id": open.request, "result": result]
        }
        guard let message else { return false }
        await link.send(message)
        let isTaken = await TimeLimit.run(within: Self.answerLimit) { await taken.first { true } != nil } ?? false
        if isTaken { answered(answer) }
        return isTaken
    }

    private func forget(_ id: PendingAsk.ID) { state.withLock { $0.asks.forget(id) } }

    private func leave() {
        link.close()
        let (left, answering) = state.withLock { state in
            defer { state.answering = [:] }
            return (state.asks.open.keys.filter { state.answering[$0] == nil }, state.answering.values)
        }
        for waiting in answering { waiting.finish() }
        for id in left { news.yield(.closed(id)) }
    }
}
