import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Codex's hooks as a host reads them, with the reading of `DrakkarModel/Codex/Hooks`.
struct CodexHookReader: AgentHookReader {
    private let told: CodexTold
    private let asks: CodexPendingAsks?
    private var translator = CodexHookTranslator()

    init() {
        self.init(told: CodexTold())
    }

    init(told: CodexTold, asks: CodexPendingAsks? = nil) {
        self.told = told
        self.asks = asks
    }

    static func parse(hook body: [UInt8], agentID: String?) throws -> ParsedHook {
        let hook = try CodexHookEvent(json: Data(body), agentID: agentID)
        switch hook.name {
        case .sessionStart:
            return ParsedHook(reply: .context, input: hook)
        case .preToolUse where hook.toolName == CodexTools.patch:
            let cwd = hook.cwd?.path(percentEncoded: false)
            let edits = hook.patchedFiles.map { EditedFile(path: $0, cwd: cwd) }
            return ParsedHook(reply: .editCheck, input: hook, edits: edits)
        default:
            return ParsedHook(reply: .empty, input: hook)
        }
    }

    static func editRefusal(_ reason: String) -> [UInt8] {
        output(["hookEventName": "PreToolUse", "permissionDecision": "deny", "permissionDecisionReason": reason])
    }

    static func contextOutput(_ context: String, at moment: AgentContextMoment) -> [UInt8] {
        let name: CodexHookEvent.Name =
            switch moment {
            case .sessionStart: .sessionStart
            case .subagentStart: .subagentStart
            case .prompt: .userPromptSubmit
            }
        return output(["hookEventName": name.rawValue, "additionalContext": context])
    }

    mutating func event(from hook: ParsedHook, at now: Date) -> AgentEvent? {
        guard var input = hook.input as? CodexHookEvent else { return nil }
        input.receivedAt = now
        told.note(input)
        asks?.note(input)
        var event = translator.translate(input)
        if input.name == .userPromptSubmit, input.subagentID == nil, let prompt = input.prompt,
            told.takesHanded(prompt, ofSession: input.sessionID)
        {
            event?.kind = .promptSubmitted(by: .wake, title: nil)
        }
        if input.name == .stop, input.subagentID == nil, let question = told.question(ofSession: input.sessionID) {
            event?.kind = .needsUser(activity: nil, ask: question)
        }
        return event
    }

    mutating func forget(session: String) {
        translator.forget(session: session)
        told.forget(session: session)
        asks?.forget(session: session)
    }

    func takeLog() -> AgentHookLog? { nil }

    private static func output(_ fields: [String: String]) -> [UInt8] {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        // Only strings: encoding cannot fail.
        return (try? encoder.encode(["hookSpecificOutput": fields])).map { [UInt8]($0) } ?? []
    }
}
