import Foundation
import os

/// The files every `claude` Drakkar starts gets: its hooks and, when it could be written, its tools.
package struct HookFiles: Sendable, Hashable {
    private static let log = Logger(subsystem: "dev.drakkar", category: "claude")

    /// The `claude --settings` file with Drakkar's hooks.
    package var settings: URL
    /// The `claude --mcp-config` file with Drakkar's tools; `nil` when it was not written, and agents
    /// start without the tools.
    package var mcpConfig: URL?
    /// The `claude --settings` file of a clean start, which only reports status; `nil` when it was not
    /// written, and clean starts fail rather than take ``settings`` and its tools.
    package var cleanSettings: URL?

    package init(settings: URL, mcpConfig: URL? = nil, cleanSettings: URL? = nil) {
        self.settings = settings
        self.mcpConfig = mcpConfig
        self.cleanSettings = cleanSettings
    }

    /// Writes the hook settings, the settings of a clean start, the MCP config and the `claude` shim for an
    /// endpoint.
    ///
    /// Only the hooks are needed to start an agent: an MCP config or a shim that cannot be written is
    /// logged and left out, and agents start without Drakkar's tools or shells without status. Without the
    /// settings of a clean start, only clean starts fail.
    ///
    /// - Parameters:
    ///   - endpoint: The hook server's address and token.
    ///   - folder: Drakkar's Application Support folder.
    ///   - shim: The shell integration to write the `claude` shim into; `nil` writes none.
    ///   - home: The home folder whose install folders the shim tries when `claude` is not on `PATH`.
    ///   - claude: The program the shim runs in place of the user's `claude`; `nil` looks for theirs.
    /// - Returns: The files written.
    /// - Throws: `PersistenceError` when the hook settings could not be written.
    package static func write(
        for endpoint: HookEndpoint,
        in folder: AppSupportFolder,
        shim: ShellIntegration?,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        claude: URL? = nil
    ) throws(PersistenceError) -> HookFiles {
        let settings = try HookSettings.write(for: endpoint, in: folder)
        var cleanSettings: URL?
        do {
            cleanSettings = try HookSettings.writeClean(for: endpoint, in: folder)
        } catch {
            log.error("Clean settings not written: \(String(describing: error), privacy: .private)")
        }
        var mcpConfig: URL?
        do {
            mcpConfig = try MCPConfig.write(for: endpoint, in: folder)
        } catch {
            log.error("MCP config not written: \(String(describing: error), privacy: .private)")
        }
        do {
            try shim.map(ClaudeShim.init(integration:))?.write(
                endpoint: endpoint,
                settingsFile: settings,
                mcpConfigFile: mcpConfig,
                home: home,
                claude: claude
            )
        } catch {
            // Shells still work; a claude typed there just runs without status.
            log.error("Claude shim not written: \(String(describing: error), privacy: .private)")
        }
        return HookFiles(settings: settings, mcpConfig: mcpConfig, cleanSettings: cleanSettings)
    }
}
