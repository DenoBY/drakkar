import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension AgentSetupCall: NamedCall {}

/// The agent of a kind a server's host installs, through `agentSetup.*`: what the client installs, sets up and
/// signs in there.
///
/// An install or a sign-in is a stream that lasts as long as it does: a drop of the connection ends it, unlike the
/// live streams that open again, since a sign-in cannot go on on another connection.
package struct HostAgentSetupClient: Sendable {
    private let client: HostClient
    /// The agent the calls are for.
    package let kind: AgentKind

    package init(client: HostClient, kind: AgentKind) {
        self.client = client
        self.kind = kind
    }

    /// The versions installed.
    package func status() async throws(HostError) -> ClaudeSetupStatus {
        try await call(.status, as: ClaudeSetupStatus.self)
    }

    /// Installs `version`, the newest released when `nil`; ends with `.installed` or `.failed`, or without either
    /// when the connection drops.
    package func install(_ version: ClaudeVersion?) -> AsyncStream<ClaudeInstallLine> {
        let id = UUID()
        return lines(of: .install(version: version, id: id), stop: .stop(id: id))
    }

    /// The instructions the host has from the client, path → SHA-256.
    package func instructions() async throws(HostError) -> ClaudeInstructionsList {
        try await call(.instructionsList, as: ClaudeInstructionsList.self)
    }

    /// Makes the host's instructions `files`; those the host lacks the bytes of come back in `missing`.
    package func syncInstructions(_ files: [ClaudeInstructionFile]) async throws(HostError)
        -> ClaudeInstructionsSyncResult
    {
        try await call(.instructionsSync(files: files), as: ClaudeInstructionsSyncResult.self)
    }

    /// Takes the Mac's `settings.json` into the host's agent; returns what stayed on the Mac.
    package func syncSettings(_ settings: JSONValue) async throws(HostError) -> ClaudeSettingsSyncResult {
        try await call(.settingsSync(settings: settings), as: ClaudeSettingsSyncResult.self)
    }

    /// How the host's agent is signed in.
    package func authStatus() async throws(HostError) -> ClaudeAuthStatus {
        try await call(.authStatus, as: ClaudeAuthStatus.self)
    }

    /// Starts a sign-in with an account: its id, for ``submit(_:to:)``, and its lines.
    package func login() -> (id: UUID, lines: AsyncStream<ClaudeLoginLine>) {
        let id = UUID()
        return (id, lines(of: .authLogin(id: id), stop: .stop(id: id)))
    }

    /// The code the sign-in page showed.
    package func submit(_ code: String, to id: UUID) async throws(HostError) {
        _ = try await call(.authSubmitCode(id: id, code: code), as: Empty.self)
    }

    /// Signs the agents in with a token or an API key.
    package func setToken(_ kind: ClaudeTokenKind, _ value: String) async throws(HostError) {
        _ = try await call(.authSetToken(kind: kind, value: value), as: Empty.self)
    }

    /// Signs out.
    package func logout() async throws(HostError) {
        _ = try await call(.authLogout, as: Empty.self)
    }

    /// Makes `proxy` the one the host's agents and its downloads of the agent go through; `nil` leaves them the
    /// host's own environment.
    package func setProxy(_ proxy: AgentProxy?) async throws(HostError) {
        _ = try await call(.proxySet(proxy: proxy), as: Empty.self)
    }

    /// Asks the agent's API from the server through the proxy its agents get.
    package func checkProxy() async throws(HostError) -> AgentProxyCheck {
        try await call(.proxyCheck, as: AgentProxyCheck.self)
    }

    private func call<Result: Codable & Sendable>(_ call: AgentSetupCall, as type: Result.Type) async throws(HostError)
        -> Result
    {
        try await client.call(
            RPCMethod<AgentSetupParams, Result>(call.method, changesState: call.changesState),
            AgentSetupParams(call, agent: kind)
        )
    }

    /// The lines of a stream of `call` until the host ends it, the connection drops, or the consumer lets it go,
    /// which stops it on the host.
    private func lines<Line: Decodable & Sendable>(of call: AgentSetupCall, stop: AgentSetupCall) -> AsyncStream<Line> {
        let (lines, continuation) = AsyncStream.makeStream(of: Line.self)
        let client = client
        let kind = kind
        let task = Task {
            defer { continuation.finish() }
            guard
                let opened = try? await client.open(
                    RPCMethod<AgentSetupParams, StreamedAnswer>(call.method, changesState: false),
                    AgentSetupParams(call, agent: kind)
                )
            else { return }
            _ = await HostLiveLines.read(opened.stream, as: Line.self, into: continuation)
        }
        continuation.onTermination = { termination in
            guard case .cancelled = termination else { return }
            task.cancel()
            Task {
                _ = try? await client.call(
                    RPCMethod<AgentSetupParams, Empty>(stop.method, changesState: false),
                    AgentSetupParams(stop, agent: kind)
                )
            }
        }
        return lines
    }
}
