import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Claude Code's hooks as a host reads them, with the reading of `DrakkarModel/Claude/Hooks`.
struct ClaudeHookReader: AgentHookReader {
    private var translator = ClaudeHookTranslator()

    static func parse(hook body: [UInt8], agentID: String?) throws -> ParsedHook {
        let hook = try ClaudeHookEvent(json: Data(body), agentID: agentID)
        return ParsedHook(reply: hook.reply, input: hook, edits: EditGuard.editedFile(of: hook).map { [$0] } ?? [])
    }

    static func editRefusal(_ reason: String) -> [UInt8] {
        EditGuard.deny(reason)
    }

    static func contextOutput(_ context: String, at moment: AgentContextMoment) -> [UInt8] {
        [UInt8](ClaudeContextOutput.json(context, at: moment))
    }

    /// `systemMessage` is shown to the user and decides nothing.
    static func noticeOutput(_ text: String) -> [UInt8]? {
        (try? JSONEncoder().encode(["systemMessage": text])).map { [UInt8]($0) }
    }

    mutating func event(from hook: ParsedHook, at now: Date) -> AgentEvent? {
        guard var input = hook.input as? ClaudeHookEvent else { return nil }
        input.receivedAt = now
        return translator.translate(input)
    }

    mutating func forget(session: String) {
        translator.forget(session: session)
    }

    mutating func takeLog() -> AgentHookLog? {
        translator.takeLog()
    }
}
