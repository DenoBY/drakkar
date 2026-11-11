#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What a start with `--setting-sources ""` still takes from `env` of the user's Claude Code settings: the proxy
/// and how `claude` signs in.
///
/// Without the user's settings `claude` never sees their `env`, and a proxy kept only there leaves every run
/// blocked before it reaches the API. Nothing else of that `env` comes along: such a start stays apart from the
/// user's settings. Which file is read is up to the machine: `CLAUDE_CONFIG_DIR`, else `.claude` in `HOME`.
package enum ClaudeSettingsEnvironment {
    /// The proxy variables, in both spellings tools read.
    package static let proxyNames: Set<String> = {
        let upper = ["HTTPS_PROXY", "HTTP_PROXY", "ALL_PROXY", "NO_PROXY"]
        return Set(upper + upper.map { $0.lowercased() })
    }()

    /// Returns the variables of `env` in a settings file's `data` a start needs.
    ///
    /// - Parameter data: The settings file's bytes.
    /// - Returns: The variables; empty when the data is not a settings object.
    package static func variables(fromSettings data: Data) -> [String: String] {
        guard let settings = try? JSONDecoder().decode(JSONValue.self, from: data),
            let env = settings["env"]?.objectValue
        else { return [:] }
        var variables: [String: String] = [:]
        for (name, value) in env where proxyNames.contains(name) || ClaudeHeadlessEnvironment.isSignIn(name) {
            if let value = value.stringValue { variables[name] = value }
        }
        return variables
    }
}
