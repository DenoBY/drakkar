import DrakkarModel

package protocol HookServer: Sendable {
    /// Yields each time the listener failed and its port could not be had back: agents no longer
    /// reach Drakkar until ``listenAgain()`` binds a new port and the hook settings are written
    /// again. One consumer.
    var outages: AsyncStream<Void> { get }

    /// Yields the agent of each MCP request that came with `${DRAKKAR_TOKEN}` itself as its token: that
    /// agent no longer fills in the variables of its MCP config's headers, so it cannot use Drakkar's
    /// tools. The agent comes from `HookHeader.agentKind`, the default one without it. The
    /// request is still refused. One consumer.
    var unexpandedMCPHeaders: AsyncStream<AgentKind> { get }

    /// Starts listening on a new port with a new token, after an outage (Restart listening).
    ///
    /// The old port may be held by another process by now, and the agents started before keep
    /// sending it the old token: from here on that token is refused.
    ///
    /// - Returns: The URL and token to write into the hook settings again.
    /// - Throws: `HookServerError.listenFailed`.
    func listenAgain() async throws(HookServerError) -> HookEndpoint

    /// Starts listening, or returns the endpoint when already listening.
    ///
    /// When the listener fails later, the server binds the same port again; only when that cannot
    /// be done does the next call bind a new port: write the hook settings again with the endpoint
    /// it returns.
    ///
    /// - Returns: The URL and token to put into the hook settings and the agents' environment.
    /// - Throws: `HookServerError.listenFailed`.
    func start() async throws(HookServerError) -> HookEndpoint

    /// Stops listening for good; `outages` and `unexpandedMCPHeaders` end, and the server cannot be started again.
    func stop() async

    func provideMCPTools(_ handler: any MCPToolHandler) async

    /// Sets who gives the plain secrets of the agent a shell's `claude` starts in a pane, posted to `/env`; until then
    /// none.
    func provideAgentEnvironment(_ provider: AgentEnvironmentProvider) async

    /// Forgets what the hooks told of the session `session`, whose process is gone without telling, such as one of
    /// a pane that closed or exited.
    func forget(session: String)
}

extension HookServer {
    /// A server that never loses its listener, such as a fake in a harness.
    package var outages: AsyncStream<Void> { AsyncStream { _ in } }

    /// A server no agent's MCP client reaches, such as a fake in a harness, never sees unfilled headers.
    package var unexpandedMCPHeaders: AsyncStream<AgentKind> { AsyncStream { _ in } }

    /// A server that never loses its listener listens where it did.
    package func listenAgain() async throws(HookServerError) -> HookEndpoint {
        try await start()
    }

    /// A server that keeps nothing of the sessions, such as a fake in a harness, has nothing to forget.
    package func forget(session: String) {}

    /// A server no shell's `claude` reaches, such as a fake in a harness, gives no secrets.
    package func provideAgentEnvironment(_ provider: AgentEnvironmentProvider) async {}
}

/// Why the hook server is not running.
package enum HookServerError: Error, Sendable, Hashable {
    case listenFailed(reason: String)
}
