package struct CodexContext: Sendable, Hashable {
    /// Of a new session, what its tools and instructions take: Codex counts the window without them.
    private static let baselineTokens = 12_000

    package var usedTokens: Int?
    /// The part of the model's window a conversation may take, with the user's `model_context_window`.
    package var windowSize: Int?

    package init(usedTokens: Int? = nil, windowSize: Int? = nil) {
        self.usedTokens = usedTokens
        self.windowSize = windowSize
    }

    package var usage: AgentUsage.Context? {
        guard let usedTokens, let windowSize, usedTokens > 0, windowSize > Self.baselineTokens else { return nil }
        let used = Double(max(usedTokens - Self.baselineTokens, 0))
        let share = min(used / Double(windowSize - Self.baselineTokens), 1)
        return AgentUsage.Context(
            usedTokens: usedTokens,
            windowSize: windowSize,
            percent: 100 - Int(((1 - share) * 100).rounded())
        )
    }

    package mutating func fillGaps(from line: JSONValue) {
        guard line["type"]?.stringValue == "event_msg", let event = line["payload"] else { return }
        switch event["type"]?.stringValue {
        case "token_count":
            guard let told = event["info"] else { return }
            // Of the last request: `total_token_usage` beside it adds up the whole session.
            usedTokens = usedTokens ?? told["last_token_usage"]?["total_tokens"]?.intValue
            windowSize = windowSize ?? told["model_context_window"]?.intValue
        case "task_started":
            windowSize = windowSize ?? event["model_context_window"]?.intValue
        default:
            break
        }
    }
}
