/// How an agent's events reach the engine.
package enum AgentHookTransport: Sendable, Hashable {
    /// The agent posts each event to the hook listener: Claude Code's HTTP hooks, and its command hooks that post with
    /// curl.
    case http
    /// The agent runs a command with the event's JSON on stdin, as Codex's hooks do; a forwarder posts it to the hook
    /// listener.
    case commandStdin
    /// The engine drives the agent's server over stdio JSON-RPC, as Codex's app-server, and reads its events itself.
    case appServer
}

/// What an agent's adapter can do, for code that must not take Claude Code's ways for every agent's.
package struct AgentCapabilities: Sendable, Hashable {
    package var hookTransport: AgentHookTransport
    /// Whether the agent shows a status line the hook listener's `/statusline` reads.
    package var statusLine: Bool
    /// Whether a flow loads into the agent as a plugin whose hooks ask the lines' checks.
    package var flowPlugins: Bool
    /// Whether the agent runs a prompt without a terminal, as automations do.
    package var headless: Bool
    /// Whether the agent answers a question about a copy's code in a run that only reads.
    package var ask: Bool
    /// Whether Drakkar installs and signs in the agent on a server.
    package var installsOnServer: Bool

    package init(
        hookTransport: AgentHookTransport,
        statusLine: Bool,
        flowPlugins: Bool,
        headless: Bool,
        ask: Bool,
        installsOnServer: Bool
    ) {
        self.hookTransport = hookTransport
        self.statusLine = statusLine
        self.flowPlugins = flowPlugins
        self.headless = headless
        self.ask = ask
        self.installsOnServer = installsOnServer
    }
}
