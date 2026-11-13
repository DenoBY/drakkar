import Foundation

/// The files every `claude` Drakkar starts gets: its hooks and, when it could be written, its tools.
package struct HookFiles: Sendable, Hashable {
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
