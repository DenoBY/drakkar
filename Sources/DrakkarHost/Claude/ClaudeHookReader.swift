import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Claude Code's hooks and status line input as a host reads them: the same reading as the Mac's hook server
/// (`DrakkarModel/Claude/Hooks`).
struct ClaudeHookReader: AgentHookReader {
    private var translator = ClaudeHookTranslator()

    static let timings = AgentTimings.claude

    static func parse(hook body: [UInt8], agentID: String?) throws -> ParsedHook {
        let hook = try ClaudeHookEvent(json: Data(body), agentID: agentID)
        return ParsedHook(reply: hook.reply, input: hook, edit: EditGuard.editedFile(of: hook))
    }

    static func editRefusal(_ reason: String) -> [UInt8] {
        EditGuard.deny(reason)
    }

    static func contextOutput(_ context: String, at moment: AgentContextMoment) -> [UInt8] {
        [UInt8](ClaudeContextOutput.json(context, at: moment))
    }

    static func usage(fromStatusLine body: [UInt8]) throws -> AgentUsage {
        try ClaudeStatusLineInput.usage(json: Data(body))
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

extension HostAgents {
    /// The agents a host reads the hooks of, by kind.
    static let readerTypes: [AgentKind: any AgentHookReader.Type] = [.claude: ClaudeHookReader.self]
}
