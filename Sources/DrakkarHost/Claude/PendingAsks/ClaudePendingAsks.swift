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
        var running: [String: [AgentPresence]] = [:]

        /// Claude Code notes that it waits before its hook reaches us: by 20 ms here (2.1.358), by more under load.
        private static let waitLead: TimeInterval = 2

        mutating func noteWaits() {
            for (id, ask) in waiting {
                guard let (status, since) = told(of: ask), status == .waiting else { continue }
                if since > ask.receivedAt - Self.waitLead { waiting[id]?.isSeenWaiting = true }
            }
        }

        func isPastByRegistry(_ ask: Waiting) -> Bool {
            guard ask.isSeenWaiting, let (status, since) = told(of: ask) else { return false }
            return [.busy, .idle].contains(status) && since > ask.receivedAt
        }

        private func told(of ask: Waiting) -> (AgentPresence.Status, since: Date)? {
            guard ask.subagentID == nil, let told = running[ask.session], told.count == 1 else { return nil }
            return told[0].statusUpdatedAt.map { (told[0].status, $0) }
        }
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
            state.noteWaits()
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

    /// The registry tells of the main agent alone, and late: of a wait long before the ask it says nothing of this one.
    func note(running: [AgentPresence]) {
        close { state in
            state.running = Dictionary(grouping: running, by: \.sessionID)
            state.noteWaits()
            return state.waiting.filter { state.isPastByRegistry($0.value) }.map(\.key)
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
