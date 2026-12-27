/// A row of work or words of a transcript, in the order the reader goes through them.
///
/// The words, edits and questions of a conversation stand by themselves; every other call between them is a step
/// under one line that folds them.
package enum TranscriptEntry: Sendable, Hashable {
    case item(TranscriptItem)
    /// The line that folds the steps after it.
    case steps(TranscriptSteps)
    case step(ToolCall)
    /// What a finished turn came to: `2 files · 1 commit · 4 min`.
    case turnEnd(String)

    /// True for work between words, which reads as one list.
    package var isWork: Bool {
        switch self {
        case .steps, .step, .item(.edit): true
        case .item(.toolCall(let call)): call.role == .fileWrite
        case .item, .turnEnd: false
        }
    }

    package static func entries(of items: [TranscriptItem]) -> [TranscriptEntry] {
        var entries: [TranscriptEntry] = []
        var calls: [ToolCall] = []
        var turn: TranscriptTurn?
        func closeSteps() {
            guard !calls.isEmpty else { return }
            entries.append(.steps(TranscriptSteps(calls)))
            entries += calls.map(TranscriptEntry.step)
            calls = []
        }
        func closeTurn() {
            closeSteps()
            if let words = turn?.ending { entries.append(.turnEnd(words)) }
            turn = nil
        }
        for item in items {
            if case .prompt = item {
                closeTurn()
                turn = TranscriptTurn()
            }
            turn?.add(item)
            switch item {
            case .toolCall(let call) where call.isStep:
                calls.append(call)
            case .turnEnd:
                closeSteps()
            default:
                closeSteps()
                entries.append(.item(item))
            }
        }
        // The last turn may still run: only its own end tells it is over.
        if turn?.took != nil { closeTurn() } else { closeSteps() }
        return entries
    }
}

package struct TranscriptSteps: Sendable, Hashable {
    package var summary: String
    package var problem: String?

    package init(_ calls: [ToolCall]) {
        let commands = calls.count { !$0.category.isExploration && $0.role == .shell }
        let tools = calls.count { !$0.category.isExploration && $0.role != .shell }
        let looked = { (category: ToolCategory) in
            Set(calls.lazy.filter { $0.category == category }.map { $0.subject ?? $0.argument }).count
        }
        // The order of the phrases is fixed, not the order of the calls, so every line reads alike.
        let phrases = [
            (commands, "ran", "command", "commands"),
            (tools, "used", "tool", "tools"),
            (looked(.search), "searched for", "pattern", "patterns"),
            (looked(.read), "read", "file", "files"),
            (looked(.list), "listed", "directory", "directories"),
            (looked(.fetch), "fetched", "URL", "URLs"),
        ]
        let text = phrases.filter { $0.0 > 0 }.map { "\($0.1) \(plural($0.0, $0.2, $0.3))" }.joined(separator: ", ")
        summary = text.prefix(1).uppercased() + text.dropFirst()
        let problems = [
            (calls.count { $0.state == .failed }, "failed"), (calls.count { $0.state == .rejected }, "rejected"),
        ]
        .filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }
        problem = problems.isEmpty ? nil : problems.joined(separator: ", ")
    }
}

extension ToolCall {
    /// True for a call that folds: what the user is asked or the agent wrote stays in sight.
    fileprivate var isStep: Bool {
        switch role {
        case .question, .plan: false
        case .fileWrite: state != .succeeded
        case .hiddenOutput, .shell, .other: true
        }
    }
}

extension TranscriptTurn {
    /// A turn that changed nothing tells its time only when it was a long one.
    private static let longTurn = Duration.seconds(60)

    fileprivate var ending: String? {
        guard !changes.isEmpty || took ?? .zero >= Self.longTurn else { return nil }
        return (changes + [took.map(Self.words)].compactMap(\.self)).joined(separator: " · ")
    }

    private static func words(_ time: Duration) -> String {
        let seconds = max(1, time.components.seconds)
        guard seconds >= 60 else { return "\(seconds) s" }
        let (hours, minutes) = (seconds / 3600, seconds % 3600 / 60)
        let parts = [(hours, "h"), (minutes, "min")].filter { $0.0 > 0 }
        return parts.map { "\($0.0) \($0.1)" }.joined(separator: " ")
    }
}
