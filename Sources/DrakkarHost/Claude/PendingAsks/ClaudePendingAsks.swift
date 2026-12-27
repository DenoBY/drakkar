import DrakkarModel
import Synchronization

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Reads the asks Claude Code's `PermissionRequest` waits with, and tells which of them it went past.
///
/// Claude Code leaves the hook of an ask answered in the terminal waiting, so its other hooks and its registry tell.
/// Asks are read out of the order of the other hooks: what counts is when each came, not when it is read.
final class ClaudePendingAsks: PendingAskHookReader {
    fileprivate struct Waiting {
        let session: String
        let subagentID: String?
        let call: ClaudeToolCall
        let receivedAt: Date
        /// Whether the registry told of a wait that began after the ask came.
        var isSeenWaiting = false
    }

    struct Passing {
        enum Kind: Sendable {
            /// A new ask: Claude Code puts an agent's asks one after another.
            case ask
            case call(ClaudeToolCall)
            case turnEnd
            case prompt
            case sessionEnd
        }

        let kind: Kind
        let session: String
        let subagentID: String?
        let at: Date

        fileprivate func ends(_ ask: Waiting) -> Bool {
            guard session == ask.session, at > ask.receivedAt else { return false }
            return switch kind {
            case .sessionEnd: true
            // The user writes to the main agent while a background subagent waits.
            case .prompt: ask.subagentID == nil
            case .ask, .turnEnd: subagentID == ask.subagentID
            case .call(let call): subagentID == ask.subagentID && call.isReturn(of: ask.call)
            }
        }
    }

    private struct State {
        var waiting: [PendingAsk.ID: Waiting] = [:]
        /// The last that came, for an ask read after what came later than it.
        var passed: [Passing] = []
    }

    let closed: AsyncStream<PendingAsk.ID>
    private let closing: AsyncStream<PendingAsk.ID>.Continuation
    private let state = Mutex(State())
    private static let passedLimit = 256

    init() {
        (closed, closing) = AsyncStream.makeStream(of: PendingAsk.ID.self)
    }

    func read(_ request: HookRequest, receivedAt: Date) async -> PendingAskHook? {
        guard let ask = ClaudeAsk(request) else { return nil }
        let id = PendingAsk.ID()
        // Before the edited file is read: what the agent does meanwhile closes the ask.
        guard wait(for: ask, id, receivedAt) else { return nil }
        guard let pending = await ask.pending(id: id, receivedAt: receivedAt) else {
            state.withLock { $0.waiting[id] = nil }
            return nil
        }
        return PendingAskHook(ask: pending, output: ask.output)
    }

    private func wait(for ask: ClaudeAsk, _ id: PendingAsk.ID, _ receivedAt: Date) -> Bool {
        let (session, subagentID) = (ask.event.sessionID, ask.event.subagentID)
        take(Passing(kind: .ask, session: session, subagentID: subagentID, at: receivedAt))
        let waiting = Waiting(
            session: session,
            subagentID: subagentID,
            call: ClaudeToolCall(tool: ask.tool, input: ask.input),
            receivedAt: receivedAt
        )
        return state.withLock { state in
            guard !state.passed.contains(where: { $0.ends(waiting) }) else { return false }
            state.waiting[id] = waiting
            return true
        }
    }

    // MARK: - What the agent went past

    func note(_ kind: Passing.Kind, by event: ClaudeHookEvent, at now: Date) {
        take(Passing(kind: kind, session: event.sessionID, subagentID: event.subagentID, at: now))
    }

    /// A tool about to run passes nothing: a call beside the one that waits may be it.
    static func passing(_ event: ClaudeHookEvent) -> Passing.Kind? {
        switch event.name {
        case .postToolUse, .postToolUseFailure:
            event.toolName.map { .call(ClaudeToolCall(tool: $0, input: event.returnedInput ?? [:])) }
        case .stop, .stopFailure, .subagentStop: .turnEnd
        case .userPromptSubmit: .prompt
        case .sessionEnd: .sessionEnd
        default: nil
        }
    }

    /// The registry tells of the main agent alone, and late: of a wait before the ask it says nothing of this one.
    func note(running: [AgentPresence]) {
        let bySession = Dictionary(grouping: running, by: \.sessionID)
        close { state in
            for (id, ask) in state.waiting where ask.subagentID == nil {
                guard let told = bySession[ask.session], told.count == 1, let since = told[0].statusUpdatedAt,
                    since > ask.receivedAt
                else { continue }
                if told[0].status == .waiting { state.waiting[id]?.isSeenWaiting = true }
            }
            return state.waiting.filter { _, ask in
                guard ask.isSeenWaiting, let told = bySession[ask.session], told.count == 1 else { return false }
                return [.busy, .idle].contains(told[0].status)
            }
            .map(\.key)
        }
    }

    func forget(session: String) {
        close { state in state.waiting.filter { $0.value.session == session }.map(\.key) }
    }

    private func take(_ passing: Passing) {
        close { state in
            state.passed.append(passing)
            if state.passed.count > Self.passedLimit { state.passed.removeFirst() }
            return state.waiting.filter { passing.ends($0.value) }.map(\.key)
        }
    }

    private func close(_ past: (inout State) -> [PendingAsk.ID]) {
        let ids = state.withLock { state in
            let ids = past(&state)
            for id in ids { state.waiting[id] = nil }
            return ids
        }
        for id in ids { closing.yield(id) }
    }
}
