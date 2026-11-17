import DrakkarHost
import DrakkarModel
import Foundation
import Synchronization

@testable import DrakkarServices

/// A receiver that reads the hooks as this Mac's host does, with the model's translator, and keeps their events,
/// the status lines and the sessions forgotten; it fills the agents' copies as a test says.
final class RecordingHookReceiver: QueuedHookReceiver, Sendable {
    let order = HookOrder()
    /// Reads a hook's body into the event it tells, `nil` for one Drakkar does not follow, and what the reply may
    /// hold; `nil` for a body that is not a hook.
    typealias Read = @Sendable (_ body: Data, _ agentID: String?) -> (event: AgentEvent?, reply: AgentHookReply)?

    let events: AsyncStream<AgentEvent>
    private let continuation: AsyncStream<AgentEvent>.Continuation
    private let read: Read
    let statusLines = Mutex<[Data]>([])
    /// The pane each status line named, in the order of ``statusLines``.
    let statusLinePanes = Mutex<[String?]>([])
    let forgotten = Mutex<[String]>([])
    /// The output it answers a file edit of each pane with, as the host's refusal; none for a pane not in it.
    let editAnswers = Mutex<[String: Data]>([:])
    /// The output it answers a session start of each pane with, as the host's context; none for a pane not in it.
    let contextAnswers = Mutex<[String: Data]>([:])
    /// Fills the agents' copies posted to `/copy`; without it nothing is done for them.
    let fill = Mutex<(@Sendable (AgentCopyPost) async -> Bool)?>(nil)

    /// Reads Claude Code's hooks with one translator, as the host does.
    convenience init() {
        let translator = Mutex(ClaudeHookTranslator())
        self.init { body, agentID in
            guard var hook = try? ClaudeHookEvent(json: body, agentID: agentID) else { return nil }
            hook.receivedAt = Date()
            return (translator.withLock { $0.translate(hook) }, hook.reply)
        }
    }

    init(read: @escaping Read) {
        self.read = read
        (events, continuation) = AsyncStream.makeStream(of: AgentEvent.self)
    }

    func receiveHook(_ body: Data, of agent: AgentKind, agentID: String?) async -> AgentHookReading? {
        guard let told = read(body, agentID) else { return nil }
        let output: Data? = agentID.flatMap { id in
            switch told.reply {
            case .editCheck: editAnswers.withLock { $0[id] }
            case .context: contextAnswers.withLock { $0[id] }
            case .empty: nil
            }
        }
        guard let event = told.event else { return AgentHookReading(events: [], reply: told.reply, output: output) }
        continuation.yield(event)
        return AgentHookReading(events: [event], reply: told.reply, output: output)
    }

    func receiveStatusLine(_ body: Data, of agent: AgentKind, agentID: String?) async {
        statusLines.withLock { $0.append(body) }
        statusLinePanes.withLock { $0.append(agentID) }
    }

    func forget(session: String) async {
        forgotten.withLock { $0.append(session) }
    }

    func fillAgentCopy(_ post: AgentCopyPost) async -> Bool {
        guard let fill = fill.withLock({ $0 }) else { return false }
        return await fill(post)
    }
}
