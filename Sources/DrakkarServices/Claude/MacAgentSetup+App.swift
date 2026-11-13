import DrakkarCore
import DrakkarModel
import Foundation

extension MacAgentSetup {
    /// This Mac's: the status line's mode in Drakkar's `settings.json` (Settings › Agents › STATUS LINE), the shim
    /// in the shells of `shim`.
    ///
    /// - Parameters:
    ///   - shim: The shell integration to write the `claude` shim into; `nil` writes none.
    ///   - home: The home folder whose install folders the shim tries when `claude` is not on `PATH`.
    ///   - claude: The program the shim runs in place of the user's `claude`; `nil` looks for theirs.
    /// - Returns: The setup the host writes this Mac's agent files from.
    package static func thisMac(
        shim: ShellIntegration?,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        claude: URL? = nil
    ) -> MacAgentSetup {
        MacAgentSetup(
            modeFile: FileSettingsStore.fileName,
            modeKey: Settings.statusLineKey(of: .claude),
            shim: shim.map {
                Shim(
                    file: $0.shim(of: ClaudeAdapter.shellCommand),
                    fallbacks: LoginShellClaudeLocator.knownPaths(home: home),
                    claude: claude
                )
            }
        )
    }
}
