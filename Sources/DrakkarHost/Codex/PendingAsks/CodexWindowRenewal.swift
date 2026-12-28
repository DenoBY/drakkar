import DrakkarModel
import Synchronization

/// Opens the window of a tab again once it shows a question that was answered elsewhere: Codex leaves there a subagent's
/// question and the one whether to start on a plan.
///
/// The new window shows no question of a subagent and never hears those of the subagents before it, has no menu of a
/// plan, and what the user left in the last one is lost: so it waits until there is none of these.
final class CodexWindowRenewal: Sendable {
    private struct Left {
        let session: String
        /// The window had a text of the user's before: a message that goes may be that one, sent past the question.
        let hadText: Bool
        var isTypedSince = false
    }

    private struct State {
        var left: Left?
        var text: CodexWindowText
        var hasQuestions = false
        /// Drakkar's own messages, which the hooks tell as the user's.
        var handed: [String: Int] = [:]
        /// What was left as the tab was asked, until something else is known to wait.
        var asked: Left?
        var following: Task<Void, Never>?
        var changes: AsyncStream<Void>.Continuation?
    }

    private static let reconnectDelays: [Duration] = [.milliseconds(100), .milliseconds(500), .seconds(2), .seconds(5)]

    private let pane: String
    private let reach: CodexTabReach
    private let clock = ContinuousClock()
    private let state: Mutex<State>

    init(pane: String, reach: CodexTabReach) {
        self.pane = pane
        self.reach = reach
        state = Mutex(State(text: CodexWindowText(isNew: !reach.isThere(pane))))
    }

    func end() {
        state.withLock { forget(&$0) }
    }

    // MARK: - What the tab tells

    func answeredElsewhere(in session: String) {
        state.withLock { state in
            let hadText = state.text.room(at: clock.now) != .free
            wait(for: Left(session: session, hadText: hadText), &state)
        }
    }

    func typed() {
        state.withLock { state in
            state.text.typed(at: clock.now)
            takeBack(&state)
            state.left?.isTypedSince = true
        }
    }

    func hands(_ text: String) {
        state.withLock { $0.handed[Self.key(text), default: 0] += 1 }
    }

    func handedNothing(_ text: String) {
        state.withLock { _ = takeHanded(text, &$0) }
    }

    func note(_ event: CodexHookEvent) {
        state.withLock { state in
            switch event.name {
            case .subagentStart:
                takeBack(&state)
            case .userPromptSubmit where event.subagentID == nil:
                sent(event.prompt ?? "", &state)
            case .interrupt where event.subagentID == nil:
                state.text.interrupted()
            default:
                return
            }
            state.changes?.yield()
        }
    }

    func note(_ status: AgentPresence.Status) {
        state.withLock { state in
            if status == .idle { state.text.rests(at: clock.now) } else { state.text.runs(at: clock.now) }
            state.changes?.yield()
        }
    }

    func agentAsks() {
        state.withLock { takeBack(&$0) }
    }

    func shows(_ session: String) {
        state.withLock { state in
            if (state.left ?? state.asked)?.session != session { forget(&state) }
        }
    }

    /// The questions of the agent itself, which it left there and works on.
    func setHasQuestions(_ hasQuestions: Bool) {
        state.withLock { state in
            state.hasQuestions = hasQuestions
            if hasQuestions {
                // The window tells of no text while its agent needs the user, though these leave the prompt free.
                state.text.typed(at: clock.now)
                takeBack(&state)
            }
            state.changes?.yield()
        }
    }

    private func sent(_ prompt: String, _ state: inout State) {
        guard !takeHanded(prompt, &state) else { return state.text.runs(at: clock.now) }
        state.text.sent(at: clock.now)
        // The question stands before the prompt: whoever writes there closed it.
        if let left = state.left, !left.hadText || left.isTypedSince { forget(&state) }
    }

    private func takeHanded(_ text: String, _ state: inout State) -> Bool {
        guard let count = state.handed[Self.key(text)] else { return false }
        state.handed[Self.key(text)] = count > 1 ? count - 1 : nil
        return true
    }

    private static func key(_ text: String) -> String { text.trimming(.whitespacesAndNewlines) }

    // MARK: - Waiting

    private func wait(for left: Left, _ state: inout State) {
        state.asked = nil
        state.left = left
        guard state.following == nil else {
            state.changes?.yield()
            return
        }
        state.following = Task { [weak self] in await self?.follow() }
    }

    private func forget(_ state: inout State) {
        if state.asked != nil { _ = reach.takeBackWindow(ofPane: pane) }
        state.left = nil
        state.asked = nil
        state.changes?.finish()
        state.changes = nil
        state.following?.cancel()
        state.following = nil
    }

    /// The tab looks for the request a few times a second: until it took it, the window stays.
    private func takeBack(_ state: inout State) {
        guard let asked = state.asked else { return }
        state.asked = nil
        if reach.takeBackWindow(ofPane: pane) { wait(for: asked, &state) }
    }

    private func follow() async {
        for delay in [.zero] + Self.reconnectDelays {
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            do throws(CodexQuestionError) {
                let link = try await reach.link(toPane: pane)
                defer { link.close() }
                return try await renew(over: link)
            } catch {
                guard !Task.isCancelled else { return }
                reach.log?.notice("Whether a Codex window may open again is not known", detail: ErrorText.of(error))
            }
        }
        state.withLock { if !Task.isCancelled { forget(&$0) } }
    }

    private func renew(over link: CodexTabLink) async throws(CodexQuestionError) {
        let (changes, changed) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let session = state.withLock { state -> String? in
            guard !Task.isCancelled else { return nil }
            state.changes = changed
            return state.left?.session
        }
        guard let session else { return }
        let threads = CodexThreadsAtWork(session: session)
        let listening = Task {
            await threads.follow(link.told) { changed.yield() }
            changed.finish()
        }
        defer { listening.cancel() }
        try await threads.ask(over: link)
        changed.yield()
        for await _ in changes {
            guard try await threads.allowNewWindow(over: link) else { continue }
            switch ask(over: threads) {
            case .free: return
            case .taken: continue
            case .after(let delay):
                // swiftlint:disable:next unowned_task - the timer of this wait, which ends with a word to it
                Task {
                    try? await Task.sleep(for: delay)
                    changed.yield()
                }
            }
        }
        guard Task.isCancelled else { throw .ended }
    }

    /// Asks the tab for a new window, unless something else waits meanwhile.
    private func ask(over threads: CodexThreadsAtWork) -> CodexWindowText.Room {
        state.withLock { state in
            guard !Task.isCancelled, let left = state.left else { return .free }
            guard !state.hasQuestions, threads.allowNewWindow else { return .taken }
            let room = state.text.room(at: clock.now)
            guard room == .free else { return room }
            // Under the lock: a text typed from now on finds the request and takes it back.
            reach.askForWindow(ofPane: pane, on: left.session)
            state.changes = nil
            state.following = nil
            state.left = nil
            state.asked = left
            return .free
        }
    }
}
