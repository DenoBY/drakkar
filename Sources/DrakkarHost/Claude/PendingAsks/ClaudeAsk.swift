import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What Claude Code's `PermissionRequest` hook sends, kept as it came: the answers that approve hand parts of it back.
struct ClaudeAsk: Sendable {
    let event: ClaudeHookEvent
    let seat: AgentSeat
    let tool: String
    let input: [String: JSONValue]
    let suggestions: [ClaudeSuggestion]

    init?(_ request: HookRequest) {
        guard let pane = request.agentID,
            let event = try? ClaudeHookEvent(json: Data(request.body), agentID: pane),
            event.name == .permissionRequest, let tool = event.toolName, !tool.isEmpty,
            let fields = try? JSONDecoder().decode(Fields.self, from: Data(request.body))
        else { return nil }
        self.event = event
        seat = AgentSeat(pane: pane, session: event.sessionID)
        self.tool = tool
        input = fields.input
        suggestions = ClaudeSuggestion.all(
            fields.suggestions?.arrayValue ?? [],
            for: tool,
            in: fields.folder,
            mode: fields.mode
        )
    }

    private struct Fields: Decodable {
        var input: [String: JSONValue]
        var suggestions: JSONValue?
        var folder: String?
        var mode: String?

        private enum CodingKeys: String, CodingKey {
            case input = "tool_input"
            case suggestions = "permission_suggestions"
            case folder = "cwd"
            case mode = "permission_mode"
        }
    }

    func pending(id: PendingAsk.ID, receivedAt: Date) async -> PendingAsk? {
        guard let content = await content() else { return nil }
        let offers: [PendingAskAnswer.Kind] =
            switch content {
            case .permission: [.allow] + (suggestions.isEmpty ? [] : [.allowSuggested]) + [.deny, .denySaying]
            case .questions: [.replies]
            case .plan: [.startPlan, .changePlan]
            case .unknown: []
            }
        return PendingAsk(
            id: id,
            agent: .claude,
            seat: seat,
            subagentID: event.subagentID,
            // Claude Code asks for a background subagent only once its hooks are over.
            isHiddenInTerminal: event.subagentID != nil,
            receivedAt: receivedAt,
            content: content,
            offers: offers
        )
    }
}

struct ClaudeToolCall: Sendable, Hashable {
    let tool: String
    /// The hash of each value: a file's whole content may be among them.
    private let input: [String: Int]

    init(tool: String, input: [String: JSONValue]) {
        self.tool = tool
        self.input = input.mapValues(\.hashValue)
    }

    /// Whether `self` returned what `asked` was to do: Claude Code adds to the input on the way, such as the user's
    /// answers to its questions.
    func isReturn(of asked: ClaudeToolCall) -> Bool {
        tool == asked.tool && asked.input.allSatisfy { input[$0.key] == $0.value }
    }
}
