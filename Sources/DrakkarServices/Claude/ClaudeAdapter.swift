import DrakkarModel
import Foundation

/// Runs Claude Code: finds `claude`, writes its hook files and starts it with them.
package struct ClaudeAdapter: AgentAdapter {
    /// `claude` in shells, run through the shim of the host's `ClaudeShim`.
    ///
    /// A Drakkar started from a `claude` pane inherits that pane's id, and one started from a Claude Code
    /// session its marker: the shim would take every run for a nested one and skip the hooks.
    package static let shellCommand = ShellCommand(
        name: "claude",
        emptiedVariables: [DrakkarEnvironment.agentID, ClaudeCommandLine.insideClaude]
    )

    package let kind = AgentKind.claude
    package let locator: any AgentLocator
    package let flowDialect: any FlowDialect = ClaudeFlowDialect()
    package let timings = AgentTimings.claude
    package let hookDialect: any AgentHookDialect = ClaudeHookDialect()
    private let writeHookFiles: @Sendable (HookEndpoint, _ env: [String: String]) throws -> HookFiles
    private let userSettings: @Sendable (_ environment: [String: String]) -> [String: String]
    private let runner: any ProcessRunner
    private let versionTimeout: Duration

    /// Creates the adapter.
    ///
    /// - Parameters:
    ///   - locator: Finds `claude`.
    ///   - writeHookFiles: Writes the `claude --settings` hook file for an endpoint, `env` in it over the user's and
    ///     the project's settings, and the `--mcp-config` file when it can, and returns what it wrote; it throws
    ///     only when the hook file was not written.
    ///   - userSettings: The proxy variables of `env` in the user's own `settings.json`, as `claude` started in an
    ///     environment finds it (``ClaudeSettingsEnvironment/variables(environment:)``); none by default.
    ///   - runner: Runs `claude` without a terminal.
    ///   - versionTimeout: How long `claude --version` may take before a run without a terminal is refused.
    package init(
        locator: any AgentLocator,
        writeHookFiles: @escaping @Sendable (HookEndpoint, _ env: [String: String]) throws -> HookFiles,
        userSettings: @escaping @Sendable (_ environment: [String: String]) -> [String: String] = { _ in [:] },
        runner: any ProcessRunner = SystemProcessRunner(),
        versionTimeout: Duration = .seconds(5)
    ) {
        self.locator = locator
        self.writeHookFiles = writeHookFiles
        self.userSettings = userSettings
        self.runner = runner
        self.versionTimeout = versionTimeout
    }

    /// Writes the hook files, the proxy in them, and returns the launcher of sessions with them.
    ///
    /// The proxy goes only into `env` of the `--settings` files, the shell's `claude` and Scratch included: settings
    /// of the command line win over the user's and the project's, even with `--setting-sources ""`, and its
    /// `NO_PROXY` keeps the hooks on loopback. The files are then 0600: the password is in the URL. Without a proxy
    /// they still carry `NO_PROXY`, the user's own with loopback added: their `settings.json` goes over the
    /// environment, and a proxy there would take the hooks.
    package func launcher(
        for endpoint: HookEndpoint,
        environment: [String: String],
        proxy: AgentProxy?
    ) throws -> any AgentLauncher {
        let env =
            proxy?.variables
            ?? NoProxy.keepingLoopback(settings: userSettings(environment), environment: environment)
        let files = try writeHookFiles(endpoint, env)
        return ClaudeLauncher(
            endpoint: endpoint,
            settingsFile: files.settings,
            mcpConfigFile: files.mcpConfig,
            cleanSettingsFile: files.cleanSettings,
            environment: environment
        )
    }

    package func runHeadless(_ request: AgentHeadlessRequest) -> AsyncThrowingStream<AgentHeadlessEvent, any Error> {
        ClaudeHeadlessRun(locator: locator, runner: runner, versionTimeout: versionTimeout).stream(request)
    }

    package func writeSessionFiles(_ session: AgentSessionRequest) async throws(AgentHeadlessRefusal)
        -> AgentSessionFiles
    {
        if let model = session.model { _ = try ClaudeHeadlessCommand.checkedModel(model) }
        return try await Self.writing(session)
    }

    @concurrent
    private static func writing(_ session: AgentSessionRequest) async throws(AgentHeadlessRefusal)
        -> AgentSessionFiles
    {
        let written = try ClaudeHeadlessFiles(writing: session)
        return AgentSessionFiles(
            mcpConfig: written.mcpConfig,
            plugin: written.plugin,
            environment: ClaudeSettingsEnvironment.variables(environment: SessionEnvironment.current)
        )
    }

    package func readableHeadlessLines(of line: Data, servers: Set<String>) -> [RunOutputLine] {
        ClaudeStreamParser.readableLines(of: line, servers: servers)
    }

    package func headlessFailureExplanation(of code: String) -> RunFailureExplanation? {
        ClaudeFailureExplanation.of(code)
    }

    package func connectionsFile(environment: [String: String], home: URL) -> URL? {
        ClaudeHome.userSettingsFile(environment: environment, home: home)
    }

    package func removeHeadlessSession(_ sessionID: String, ranIn folder: URL, environment: [String: String]) async {
        // The id comes from a record a tool with a shell could change: only a real id may name files here.
        guard UUID(uuidString: sessionID) != nil else { return }
        for projectFolder in ClaudeHome(environment: environment).projectFolders(for: folder) {
            let session = projectFolder.appending(path: sessionID, directoryHint: .isDirectory)
            let transcript = projectFolder.appending(path: "\(sessionID).jsonl", directoryHint: .notDirectory)
            try? FileManager.default.removeItem(at: transcript)
            try? FileManager.default.removeItem(at: session)
        }
    }
}
