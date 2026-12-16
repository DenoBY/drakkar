/// What a hook server takes at once and per request, the same on the Mac and on a server.
///
/// Any local process can connect, so idle or slow connections, huge heads and bodies are bounded.
package struct HookLimits: Sendable, Hashable {
    /// Connections in the general pool; one more is closed as it arrives.
    package var generalConnections: Int
    /// MCP calls answered at once; one more gets 503.
    package var toolCalls: Int
    /// Flow checks and copies answered at once; one more gets 503.
    package var longRequests: Int
    /// Waits for workspace reports held at once; one more gets 503.
    package var reportWaits: Int
    /// Bytes of a request's line and headers; more get 431.
    package var headBytes: Int
    /// Header fields of a request; more get 431.
    package var headerFields: Int
    /// Bytes of a request's body, which in `PreToolUse` of a `Write` is the whole file; more get 413.
    package var bodyBytes: Int
    /// How long after its connection opened a request must have arrived whole, however steadily its bytes come.
    package var requestTimeout: Duration

    package init(
        generalConnections: Int = 64,
        toolCalls: Int = 32,
        longRequests: Int = 16,
        reportWaits: Int = 64,
        headBytes: Int = 16 * 1024,
        headerFields: Int = 64,
        bodyBytes: Int = 32 * 1024 * 1024,
        requestTimeout: Duration = .seconds(10)
    ) {
        self.generalConnections = generalConnections
        self.toolCalls = toolCalls
        self.longRequests = longRequests
        self.reportWaits = reportWaits
        self.headBytes = headBytes
        self.headerFields = headerFields
        self.bodyBytes = bodyBytes
        self.requestTimeout = requestTimeout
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
        }
    }
}
