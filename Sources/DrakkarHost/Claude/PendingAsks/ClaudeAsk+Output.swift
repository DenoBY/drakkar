import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension ClaudeAsk {
    /// What a subagent hears of the "No" in Claude Code's window, word for word (2.1.358).
    private static let refusalOfSubagent =
        "Permission for this tool use was denied. The tool use was rejected (eg. if it was a file edit, the new_string"
        + " was NOT written to the file). The user declined it."

    /// The hook's output that gives Claude Code `answer`; empty, which decides nothing, for one that does not fit.
    func output(_ answer: PendingAskAnswer) -> [UInt8] {
        decision(answer).map(Self.output) ?? []
    }

    /// Claude Code leaves questions and a plan in the terminal unless `allow` brings their input back (2.1.358).
    private func decision(_ answer: PendingAskAnswer) -> [String: JSONValue]? {
        switch answer {
        case .allow:
            return ["behavior": "allow"]
        case .allowSuggested(let id):
            guard let suggestion = suggestions.first(where: { $0.id == id }) else { return nil }
            return ["behavior": "allow", "updatedPermissions": .array(suggestion.updates)]
        case .deny:
            return refusal
        case .denySaying(let text), .changePlan(let text):
            return Self.deny(text)
        case .replies(let replies):
            guard let answers = answers(replies) else { return nil }
            var answered = input
            answered["answers"] = .object(answers)
            return ["behavior": "allow", "updatedInput": .object(answered)]
        case .startPlan(let mode):
            let updates = Self.modes(toStartIn: mode).map { mode -> JSONValue in
                ["type": "setMode", "mode": .string(mode.argument), "destination": "session"]
            }
            return ["behavior": "allow", "updatedInput": .object(input), "updatedPermissions": .array(updates)]
        }
    }

    // Claude Code ignores auto mode where the session has none (2.1.358), and its window offers accept edits there.
    private static func modes(toStartIn asked: AgentPermissionMode.Name?) -> [ClaudePermissionMode] {
        switch asked.map(ClaudePermissionMode.init) {
        case .auto: [.acceptEdits, .auto]
        case .acceptEdits: [.acceptEdits]
        case .manual, .dontAsk, .plan, .bypassPermissions, nil: [.manual]
        }
    }

    /// The "No" of the window: it ends the agent's turn, but only the call of a subagent, which `interrupt` would end.
    ///
    /// Claude Code tells an interrupted agent its own words, whatever `message` says.
    private var refusal: [String: JSONValue] {
        event.subagentID == nil ? ["behavior": "deny", "interrupt": true] : Self.deny(Self.refusalOfSubagent)
    }

    private static func deny(_ message: String) -> [String: JSONValue] {
        ["behavior": "deny", "message": .string(message)]
    }

    private func answers(_ replies: [PendingAskAnswer.Reply]) -> [String: JSONValue]? {
        guard let questions = input["questions"]?.arrayValue, questions.count == replies.count else { return nil }
        var answers: [String: JSONValue] = [:]
        for (question, reply) in zip(questions, replies) {
            guard let text = question["question"]?.stringValue else { return nil }
            let labels = (question["options"]?.arrayValue ?? []).map { $0["label"]?.stringValue }
            let picked = reply.options.compactMap { labels.indices.contains($0) ? labels[$0] : nil }
            guard picked.count == reply.options.count else { return nil }
            let own = reply.text?.trimming(.whitespacesAndNewlines) ?? ""
            answers[text] = .string((picked + (own.isEmpty ? [] : [own])).joined(separator: ", "))
        }
        return answers
    }

    private static func output(_ decision: [String: JSONValue]) -> [UInt8] {
        let output: JSONValue = [
            "hookSpecificOutput": [
                "hookEventName": .string(ClaudeHookEvent.Name.permissionRequest.rawName),
                "decision": .object(decision),
            ]
        ]
        return (try? JSONEncoder().encode(output)).map { [UInt8]($0) } ?? []
    }
}
