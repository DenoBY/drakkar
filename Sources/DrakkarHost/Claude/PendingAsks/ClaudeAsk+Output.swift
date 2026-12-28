import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension ClaudeAsk {
    private static let denial =
        "The user denied this. Don't look for another way to do the same: go on without it, or stop and ask the user."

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
            return ["behavior": "allow", "updatedPermissions": [suggestion.update]]
        case .deny:
            return Self.deny(Self.denial)
        case .denySaying(let text), .changePlan(let text):
            return Self.deny(text)
        case .replies(let replies):
            guard let answers = answers(replies) else { return nil }
            var answered = input
            answered["answers"] = .object(answers)
            return ["behavior": "allow", "updatedInput": .object(answered)]
        case .startPlan(let mode):
            let next: ClaudePermissionMode = mode == ClaudePermissionMode.acceptEdits.id ? .acceptEdits : .manual
            let update: JSONValue = [
                "type": "setMode", "mode": .string(next.argument), "destination": "session",
            ]
            return ["behavior": "allow", "updatedInput": .object(input), "updatedPermissions": [update]]
        }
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
