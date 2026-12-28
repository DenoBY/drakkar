#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Any local process can connect, so idle or slow connections, huge heads and bodies are bounded.
package struct HookLimits: Sendable, Hashable {
    /// Connections in the general pool; one more is closed as it arrives.
    package var generalConnections: Int
    /// MCP calls answered at once; one more gets 503.
    package var toolCalls: Int
    /// Copies answered at once; one more gets 503.
    package var longRequests: Int
    /// Waits for workspace reports held at once; one more gets 503.
    package var reportWaits: Int
    /// Questions of agents held at once; one more gets 503 and is asked in its terminal alone.
    package var askWaits: Int
    /// Bytes of a request's line and headers; more get 431.
    package var headBytes: Int
    /// Header fields of a request; more get 431.
    package var headerFields: Int
    /// Bytes of a request's body, which in `PreToolUse` of a `Write` is the whole file; more get 413.
    package var bodyBytes: Int
    /// How long after its connection opened a request must have arrived whole, however steadily its bytes come.
    package var requestTimeout: Duration
    package var toolCall: Duration
    /// As long as Claude Code waits on a silent call: a command over SSH runs for many minutes.
    package var connectionCall: Duration
    package var copy: Duration
    package var reportWait: Duration
    package var askWait: Duration

    package init(
        generalConnections: Int = 64,
        toolCalls: Int = 32,
        longRequests: Int = 16,
        reportWaits: Int = 64,
        askWaits: Int = 64,
        headBytes: Int = 16 * 1024,
        headerFields: Int = 64,
        bodyBytes: Int = 32 * 1024 * 1024,
        requestTimeout: Duration = .seconds(10),
        toolCall: Duration = .seconds(120),
        connectionCall: Duration = .seconds(1800),
        copy: Duration = AgentCopyPost.deadline,
        reportWait: Duration = .seconds(HookAddress.reportWaitSeconds),
        askWait: Duration = .seconds(HookAddress.askWaitSeconds)
    ) {
        self.generalConnections = generalConnections
        self.toolCalls = toolCalls
        self.longRequests = longRequests
        self.reportWaits = reportWaits
        self.askWaits = askWaits
        self.headBytes = headBytes
        self.headerFields = headerFields
        self.bodyBytes = bodyBytes
        self.requestTimeout = requestTimeout
        self.toolCall = toolCall
        self.connectionCall = connectionCall
        self.copy = copy
        self.reportWait = reportWait
        self.askWait = askWait
    }

    /// The limits every hook server runs with.
    package static let standard = HookLimits()

    /// The slots of `pool`.
    package func size(of pool: HookPool) -> Int {
        switch pool {
        case .general: generalConnections
        case .tools: toolCalls
        case .long: longRequests
        case .reportWaits: reportWaits
        case .askWaits: askWaits
        }
    }

    private static let graceAfterOwnDeadline = Duration.seconds(5)

    package func wait(for request: HookRequest) -> HookAnswerWait {
        switch request.route {
        case .hook, .statusLine, .env, .flow:
            return HookAnswerWait(limit: requestTimeout, endsWithConnection: false)
        case .mcp:
            switch MCPProtocol.calledTool(in: Data(request.body)) {
            case AutomationMCPTools.connectionCall?:
                return HookAnswerWait(limit: connectionCall, endsWithConnection: true)
            case .some:
                return HookAnswerWait(limit: toolCall, endsWithConnection: false)
            case nil:
                return HookAnswerWait(limit: toolCall, endsWithConnection: true)
            }
        case .copy:
            return HookAnswerWait(limit: copy + Self.graceAfterOwnDeadline, endsWithConnection: false)
        case .reports:
            return HookAnswerWait(limit: reportWait + Self.graceAfterOwnDeadline, endsWithConnection: true)
        case .ask:
            return HookAnswerWait(limit: askWait + Self.graceAfterOwnDeadline, endsWithConnection: true)
        }
    }
}

package struct HookAnswerWait: Sendable, Hashable {
    package let limit: Duration
    /// False for work that outlives its caller, such as a workspace being created.
    package let endsWithConnection: Bool

    package init(limit: Duration, endsWithConnection: Bool) {
        self.limit = limit
        self.endsWithConnection = endsWithConnection
    }
}
