import DrakkarCore
import Foundation

/// What a start with `--setting-sources ""` still takes from `env` of the user's Claude Code settings: the proxy
/// and how `claude` signs in.
///
/// Without the user's settings `claude` never sees their `env`, and a proxy kept only there leaves every run
/// blocked before it reaches the API. Nothing else of that `env` comes along: such a start stays apart from the
/// user's settings.
enum ClaudeSettingsEnvironment {
    /// The proxy variables, in both spellings tools read.
    static let proxyNames: Set<String> = {
        let upper = ["HTTPS_PROXY", "HTTP_PROXY", "ALL_PROXY", "NO_PROXY"]
        return Set(upper + upper.map { $0.lowercased() })
    }()

    /// Returns the variables of `env` in the settings that `claude` reads with `environment`.
    ///
    /// The folder is found as `claude` finds it: `CLAUDE_CONFIG_DIR`, else `.claude` in `HOME`.
    ///
    /// - Parameter environment: The environment the start runs with.
    /// - Returns: The variables; empty when the file is missing, unreadable or not a settings object.
    static func variables(environment: [String: String]) -> [String: String] {
        let home = environment["HOME"].flatMap { URL(absolutePath: $0, isDirectory: true) }
        let folder = ClaudeHome(environment: environment, home: home ?? FileManager.default.homeDirectoryForCurrentUser)
        guard let data = try? Data(contentsOf: folder.settingsFile) else { return [:] }
        return variables(fromSettings: data)
    }

    /// Returns the variables of `env` in a settings file's `data` a start needs.
    static func variables(fromSettings data: Data) -> [String: String] {
        guard let settings = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let env = settings["env"] as? [String: Any]
        else { return [:] }
        var variables: [String: String] = [:]
        for (name, value) in env where proxyNames.contains(name) || ClaudeHeadlessEnvironment.isSignIn(name) {
            if let value = value as? String { variables[name] = value }
        }
        return variables
    }
}
