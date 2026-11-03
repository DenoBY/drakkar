import DrakkarCore
import Foundation

/// Runs Claude Code: finds `claude`, writes its hook files and starts it with them.
package struct ClaudeAdapter: AgentAdapter {
    package let kind = AgentKind.claude
    package let locator: any AgentLocator
    package let flowDialect: any FlowDialect = ClaudeFlowDialect()
    package let timings = AgentTimings.claude
    package let hookDialect: any AgentHookDialect = ClaudeHookDialect()
    private let writeHookFiles: @Sendable (HookEndpoint) throws -> HookFiles
    private let statusLineCommand: @Sendable () async -> String?

    /// Creates the adapter.
    ///
    /// - Parameters:
    ///   - locator: Finds `claude`.
    ///   - writeHookFiles: Writes the `claude --settings` hook file for an endpoint, and the
    ///     `--mcp-config` file when it can, and returns what it wrote; it throws only when the hook file
    ///     was not written.
    ///   - statusLineCommand: Reads the command of the user's own `statusLine` from Claude Code's
    ///     settings; `nil` when none.
    package init(
        locator: any AgentLocator,
        writeHookFiles: @escaping @Sendable (HookEndpoint) throws -> HookFiles,
        statusLineCommand: @escaping @Sendable () async -> String? = { await ClaudeHome().statusLineCommand() }
    ) {
        self.locator = locator
        self.writeHookFiles = writeHookFiles
        self.statusLineCommand = statusLineCommand
    }

    package func launcher(for endpoint: HookEndpoint, environment: [String: String]) throws -> any AgentLauncher {
        let files = try writeHookFiles(endpoint)
        return ClaudeLauncher(
            endpoint: endpoint,
            settingsFile: files.settings,
            mcpConfigFile: files.mcpConfig,
            cleanSettingsFile: files.cleanSettings,
            environment: environment
        )
    }

    package func ownStatusLine() async -> String? {
        await statusLineCommand()
    }
}
