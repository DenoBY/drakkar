import DrakkarLocalFiles
import DrakkarModel
import Foundation

/// Runs Claude Code: finds `claude`, writes its hook files and starts it with them.
package struct ClaudeAdapter: AgentAdapter {
    package let agent: any AgentDefinition = ClaudeAgent()
    package let locator: any AgentLocator
    private let writeHookFiles: @Sendable (HookEndpoint, _ env: [String: String]) throws -> HookFiles
    private let userSettings: @Sendable (_ environment: [String: String]) -> [String: String]

    /// Creates the adapter.
    ///
    /// - Parameters:
    ///   - locator: Finds `claude`.
    ///   - writeHookFiles: Writes the `claude --settings` hook file for an endpoint, `env` in it over the user's and
    ///     the project's settings, and the `--mcp-config` file when it can, and returns what it wrote; it throws
    ///     only when the hook file was not written.
    ///   - userSettings: The proxy variables of `env` in the user's own `settings.json`, as `claude` started in an
    ///     environment finds it (``ClaudeSettingsEnvironment/variables(environment:)``); none by default.
    package init(
        locator: any AgentLocator,
        writeHookFiles: @escaping @Sendable (HookEndpoint, _ env: [String: String]) throws -> HookFiles,
        userSettings: @escaping @Sendable (_ environment: [String: String]) -> [String: String] = { _ in [:] }
    ) {
        self.locator = locator
        self.writeHookFiles = writeHookFiles
        self.userSettings = userSettings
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
        let written = try ClaudeSessionFiles(
            servers: session.mcpServers,
            automation: session.folder,
            model: session.model,
            into: session.filesFolder
        )
        var files = written.files
        files.environment = ClaudeSettingsEnvironment.variables(environment: SessionEnvironment.current)
        return files
    }

    package func connectionsFile(environment: [String: String], home: URL) -> URL? {
        ClaudeFolders.userSettingsFile(environment: environment, home: home)
    }
}
