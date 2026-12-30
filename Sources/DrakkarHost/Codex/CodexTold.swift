import DrakkarModel
import Synchronization

/// What Codex's hooks told that its live source has no words for: the source says that a thread waits or a turn failed,
/// the hooks say for what and why.
final class CodexTold: Sendable {
    private struct Session {
        /// The question of each thread that may wait for the user, by the thread's id.
        var asks: [String: AgentAsk.Draft] = [:]
        var question: AgentAsk.Draft?
        var failure: String?
        var subagents: Set<String> = []
        var model: String?
        var contextTokens: Int?
        var handed: Set<String> = []
    }

    private let sessions = Mutex<[String: Session]>([:])
    enum Change: Sendable {
        case context
        /// Codex tells the settings of a conversation only to clients that follow it.
        case settings
    }

    private let listeners = Mutex<[String: AsyncStream<Change>.Continuation]>([:])

    func note(_ event: CodexHookEvent) {
        sessions.withLock { sessions in
            if event.name == .sessionEnd {
                sessions[event.sessionID] = nil
            } else {
                Self.note(event, in: &sessions[event.sessionID, default: Session()])
            }
        }
        guard event.contextTokens != nil, let pane = event.agentID else { return }
        tell(.context, ofPane: pane)
    }

    func tell(_ change: Change, ofPane pane: String) {
        _ = listeners.withLock { $0[pane]?.yield(change) }
    }

    /// For one listener of a pane at a time: a new one ends the stream of the last.
    func changes(ofPane pane: String) -> AsyncStream<Change> {
        let (changes, listener) = AsyncStream<Change>.makeStream(bufferingPolicy: .bufferingNewest(16))
        listeners.withLock { $0.updateValue(listener, forKey: pane) }?.finish()
        return changes
    }

    func contextTokens(ofSession session: String) -> Int? {
        sessions.withLock { $0[session]?.contextTokens }
    }

    /// What the thread last asked leave for, until it goes on; Codex may not have put it to the user.
    func ask(ofThread thread: String) -> AgentAsk.Draft? {
        sessions.withLock { $0.values.lazy.compactMap { $0.asks[thread] }.first }
    }

    func question(ofSession session: String) -> AgentAsk.Draft? {
        sessions.withLock { $0[session]?.question }
    }

    /// Why the last model request of the session's main agent failed, `nil` once one completed or the user wrote again.
    func failure(ofSession session: String) -> String? {
        sessions.withLock { $0[session]?.failure }
    }

    func parent(ofThread thread: String) -> String? {
        sessions.withLock { $0.first { $0.value.subagents.contains(thread) }?.key }
    }

    func model(ofSession session: String) -> String? {
        sessions.withLock { $0[session]?.model }
    }

    func handing(_ text: String, toSession session: String) {
        sessions.withLock { _ = $0[session, default: Session()].handed.insert(Self.trimmed(text)) }
    }

    /// True once for a prompt that is a text Drakkar handed: Codex's hook does not tell it from one the user typed.
    func takesHanded(_ prompt: String, ofSession session: String) -> Bool {
        sessions.withLock { $0[session]?.handed.remove(Self.trimmed(prompt)) != nil }
    }

    private static func trimmed(_ text: String) -> String { text.trimming(.whitespacesAndNewlines) }

    func forget(session: String) {
        sessions.withLock { $0[session] = nil }
    }

    private static func note(_ event: CodexHookEvent, in session: inout Session) {
        if event.subagentID == nil { noteMain(event, in: &session) }
        switch event.name {
        case .permissionRequest:
            session.asks[event.threadID] = event.ask
        case .preToolUse, .postToolUse, .userPromptSubmit, .stop, .interrupt:
            session.asks[event.threadID] = nil
        case .subagentStart:
            session.subagents.insert(event.threadID)
        case .subagentStop:
            session.asks[event.threadID] = nil
            session.subagents.remove(event.threadID)
        case .sessionStart, .sessionEnd, .postModelRequest, .other:
            break
        }
    }

    private static func noteMain(_ event: CodexHookEvent, in session: inout Session) {
        if let model = event.model { session.model = model }
        if let tokens = event.contextTokens { session.contextTokens = tokens }
        switch event.name {
        case .preToolUse where event.toolName == CodexTools.questionPastTurn: session.question = event.ask
        case .userPromptSubmit, .interrupt: session.question = nil
        default: break
        }
        if event.name == .userPromptSubmit {
            session.failure = nil
        } else if event.name == .postModelRequest {
            session.failure = event.status == "failed" ? event.error : nil
        }
    }
}
