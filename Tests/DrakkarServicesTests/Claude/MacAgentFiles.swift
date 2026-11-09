import DrakkarCore
import DrakkarHost
import Foundation

@testable import DrakkarServices

/// This Mac's agent files as the composition root writes them (`ThisMacHost.writeAgentFiles`): the host's
/// ``ClaudeAgentSupport`` with this Mac's profile.
enum MacAgentFiles {
    /// Where this Mac's status line reads its mode.
    static let mode = StatusLineScript.ModeSetting(
        file: FileSettingsStore.fileName,
        key: Settings.statusLineKey(of: .claude)
    )

    /// Writes the files of this Mac's profile into `folder`, the shim into `shim`'s shells.
    static func write(
        for endpoint: HookEndpoint,
        in folder: AppSupportFolder,
        shim: ShellIntegration?,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) throws -> HookFiles {
        let profile = ClaudeAgentSupport.Profile.mac(
            mode: mode,
            shim: shim.map {
                ClaudeAgentSupport.Shim(
                    file: $0.shim(of: ClaudeAdapter.shellCommand),
                    fallbacks: LoginShellClaudeLocator.knownPaths(home: home)
                )
            }
        )
        let written = try ClaudeAgentSupport.write(for: endpoint.address, profile: profile, in: folder.url)
        return HookFiles(settings: written.settings, mcpConfig: written.mcpConfig, cleanSettings: written.cleanSettings)
    }
}
