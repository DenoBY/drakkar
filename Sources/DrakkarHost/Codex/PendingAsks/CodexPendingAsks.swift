import DrakkarModel
import DrakkarProtocol
import Synchronization

/// Which tab waits it hears from the live sources and the hooks: it asks no server anything while nobody answers.
final class CodexPendingAsks: PendingAskSource {
    private struct State {
        var isAnswerable = false
        var tabs: [String: CodexTabAsks] = [:]
    }

    let news: AsyncStream<PendingAskNews>
    private let telling: AsyncStream<PendingAskNews>.Continuation
    private let state = Mutex(State())
    private let reach: CodexTabReach

    init(_ reach: CodexTabReach) {
        self.reach = reach
        (news, telling) = AsyncStream.makeStream(of: PendingAskNews.self)
    }

    func setAnswerable(_ isAnswerable: Bool) {
        state.withLock { state in
            state.isAnswerable = isAnswerable
            for tab in state.tabs.values { tab.setAnswerable(isAnswerable) }
        }
    }

    func following(_ source: AsyncStream<AgentLiveNews>, ofPane pane: String) -> AsyncStream<AgentLiveNews> {
        let tab = CodexTabAsks(pane: pane, reach: reach, telling: telling)
        let last = state.withLock { state in
            tab.setAnswerable(state.isAnswerable)
            return state.tabs.updateValue(tab, forKey: pane)
        }
        last?.end()
        return AsyncStream { continuation in
            let reading = Task {
                for await told in source {
                    tab.note(told)
                    continuation.yield(told)
                }
                continuation.finish()
            }
            continuation.onTermination = { [weak self] _ in
                reading.cancel()
                tab.end()
                self?.state.withLock { if $0.tabs[pane] === tab { $0.tabs[pane] = nil } }
            }
        }
    }

    func note(_ event: CodexHookEvent) {
        guard let pane = event.agentID else { return }
        state.withLock { $0.tabs[pane] }?.note(event)
    }

    func forget(session: String) {
        for tab in state.withLock({ Array($0.tabs.values) }) { tab.forget(session: session) }
    }
}

struct CodexTabReach: Sendable {
    let sockets: CodexSockets
    let dialer: any CodexServerDialing
    let processes: any ProcessRunner
    let log: DrakkarLog?

    func link(toPane pane: String) async throws(CodexQuestionError) -> CodexTabLink {
        try await CodexTabLink.open(to: sockets.path(forPane: pane), by: dialer)
    }

    func courier(to seat: AgentSeat) -> CodexCourier? {
        seat.session.map {
            CodexCourier(processes: processes, sockets: sockets, pane: seat.pane, session: $0, log: log)
        }
    }
}
