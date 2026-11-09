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

    mutating func event(fromHook body: [UInt8], agentID: String?, at now: Date) throws -> AgentEvent? {
        var hook = try ClaudeHookEvent(json: Data(body), agentID: agentID)
        hook.receivedAt = now
        return translator.translate(hook)
    }

    func usage(fromStatusLine body: [UInt8]) throws -> AgentUsage {
        try ClaudeStatusLineInput.usage(json: Data(body))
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
    static var readers: [AgentKind: any AgentHookReader] { [.claude: ClaudeHookReader()] }
}
