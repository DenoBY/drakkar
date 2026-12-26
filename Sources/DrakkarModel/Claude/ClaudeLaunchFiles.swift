#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

package struct ClaudeLaunchFiles: Sendable, Hashable {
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
}

package struct ClaudeAutomationFiles: Sendable, Hashable {
    package var mcpConfig: URL
    package var plugin: URL?
    /// Variables the session starts with on top of the pane's, which `claude` can't take from the user's own settings
    /// in such a session, such as their proxy.
    package var environment: [String: String]

    package init(mcpConfig: URL, plugin: URL?, environment: [String: String] = [:]) {
        self.mcpConfig = mcpConfig
        self.plugin = plugin
        self.environment = environment
    }
}
