#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The HTTP or HTTPS proxy in `env` of the user's Claude Code settings, as Drakkar's fields take it: what Settings ›
/// Proxy imports on its first start, and what a server on Same as This Mac gets while This Mac is on None.
package enum ClaudeSettingsProxy {
    /// The proxy of `env` in a settings file's `data`.
    ///
    /// - Parameter data: The settings file's bytes.
    /// - Returns: The proxy; `nil` when the file is not a settings object or its `env` has no HTTP or HTTPS proxy.
    package static func proxy(fromSettings data: Data) -> AgentProxy? {
        guard let settings = try? JSONDecoder().decode(JSONValue.self, from: data),
            let env = settings["env"]?.objectValue
        else { return nil }
        return AgentProxy.inEnvironment(env.compactMapValues(\.stringValue))
    }
}
