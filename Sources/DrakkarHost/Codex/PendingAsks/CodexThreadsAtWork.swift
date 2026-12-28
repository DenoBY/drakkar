import DrakkarModel
import Synchronization

/// Which conversations of a tab's server are at work, as it tells every client.
final class CodexThreadsAtWork: Sendable {
    private let session: String
    private let statuses = Mutex<[String: CodexThreadStatus]>([:])

    init(session: String) {
        self.session = session
    }

    func follow(_ told: AsyncStream<JSONValue>, changed: @Sendable () -> Void) async {
        for await message in told where message["method"] == "thread/status/changed" {
            guard let id = message["params"]?["threadId"]?.stringValue,
                let status = CodexThreadStatus(message["params"]?["status"])
            else { continue }
            statuses.withLock { $0[id] = status }
            changed()
        }
    }

    func ask(over link: CodexTabLink) async throws(CodexQuestionError) {
        for thread in try await link.ask(.loadedThreads)["data"]?.arrayValue ?? [] {
            guard let id = thread.stringValue else { continue }
            let told = try await link.ask(.thread(id, withTurns: false))
            let status = CodexThreadStatus(told["thread"]?["status"])
            // A change told since is newer.
            statuses.withLock { if $0[id] == nil { $0[id] = status } }
        }
    }

    /// A new window shows what the session itself asks, but it would not hear a subagent of now.
    var allowNewWindow: Bool {
        statuses.withLock { statuses in
            statuses[session] != .waiting && !statuses.contains { $0.key != session && $0.value.isActive }
        }
    }

    /// Asks for a plan too: its menu would go with the window, and the user may be about to choose.
    func allowNewWindow(over link: CodexTabLink) async throws(CodexQuestionError) -> Bool {
        guard allowNewWindow else { return false }
        guard statuses.withLock({ $0[session]?.isActive != true }) else { return true }
        return CodexPlan(try await link.ask(CodexPlan.question(of: session))) == nil
    }
}
