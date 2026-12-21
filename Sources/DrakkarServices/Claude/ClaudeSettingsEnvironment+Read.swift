import DrakkarModel
import Foundation

extension ClaudeSettingsEnvironment {
    /// Returns the variables of `env` in the settings that `claude` reads with `environment`.
    ///
    /// The folder is found as `claude` finds it: `CLAUDE_CONFIG_DIR`, else `.claude` in `HOME`.
    ///
    /// - Parameter environment: The environment the start runs with.
    /// - Returns: The variables; empty when the file is missing, unreadable or not a settings object.
    package static func variables(environment: [String: String]) -> [String: String] {
        let home = environment["HOME"].flatMap { URL(absolutePath: $0, isDirectory: true) }
        let folder = ClaudeFolders(
            environment: environment,
            home: PathKey.plain(home ?? FileManager.default.homeDirectoryForCurrentUser)
        )
        guard let data = try? Data(contentsOf: folder.settingsFile) else { return [:] }
        return variables(fromSettings: data)
    }
}
