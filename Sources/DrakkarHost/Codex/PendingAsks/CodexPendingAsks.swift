import DrakkarLocalFiles
import DrakkarModel
import DrakkarProtocol
import Synchronization

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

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

    func take(_ view: AgentViewParams) {
        guard view.hasUnsentText else { return }
        window(ofPane: view.agentID)?.typed()
    }

    func window(ofPane pane: String) -> CodexWindowRenewal? {
        state.withLock { $0.tabs[pane]?.window }
    }

    func courier(to seat: AgentSeat) -> CodexCourier? {
        guard let session = seat.session else { return nil }
        let tab = state.withLock { $0.tabs[seat.pane] }
        return reach.courier(toPane: seat.pane, session: session) { tab?.isTurnBeingInterrupted ?? false }
    }

    func modelOfChat(at seat: AgentSeat) -> CodexModelOfChat? {
        seat.session.map { CodexModelOfChat(reach: reach, pane: seat.pane, session: $0) }
    }

    func queue(at seat: AgentSeat) -> CodexHeldMessages? {
        seat.session.map { CodexHeldMessages(reach: reach, pane: seat.pane, session: $0) }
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

    /// Talks to the tab's server, over a new connection after each one lost.
    ///
    /// - Returns: False once it gave up.
    @discardableResult
    func retry(
        toPane pane: String,
        orSay failure: String,
        while isNeeded: () -> Bool = { true },
        talk: (CodexTabLink) async throws(CodexQuestionError) -> Void
    ) async -> Bool {
        for delay in [.zero] + CodexLiveSource.reconnectDelays {
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled, isNeeded() else { return true }
            do throws(CodexQuestionError) {
                let link = try await link(toPane: pane)
                defer { link.close() }
                try await talk(link)
                return true
            } catch {
                guard !Task.isCancelled else { return true }
                log?.notice(failure, detail: ErrorText.of(error))
            }
        }
        return false
    }

    func courier(
        toPane pane: String,
        session: String,
        isTurnBeingInterrupted: @escaping @Sendable () -> Bool
    ) -> CodexCourier {
        CodexCourier(reach: self, pane: pane, session: session, isTurnBeingInterrupted: isTurnBeingInterrupted)
    }

    func isThere(_ pane: String) -> Bool {
        FileManager.default.fileExists(atPath: sockets.path(forPane: pane))
    }

    func askForWindow(ofPane pane: String, on session: String) {
        do {
            try AtomicFile.write(Data(session.utf8), to: request(ofPane: pane), mode: 0o600)
        } catch {
            log?.error("A Codex tab was not asked for a new window", error: error)
        }
    }

    /// False once the tab took the request.
    func takeBackWindow(ofPane pane: String) -> Bool {
        (try? FileManager.default.removeItem(at: request(ofPane: pane))) != nil
    }

    private func request(ofPane pane: String) -> URL {
        URL(filePath: sockets.path(of: .reopen, ofPane: pane), directoryHint: .notDirectory)
    }
}
