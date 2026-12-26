import DrakkarCore
import DrakkarHost
import DrakkarModel
import Foundation

@testable import DrakkarServices

/// This Mac's agent files as the composition root writes them (`ThisMacHost.writeAgentFiles`): the host's
/// ``ClaudeAgentSupport`` with the profile of ``MacAgentSetup/thisMac(shim:home:claude:)``.
enum MacAgentFiles {
    /// Writes the files of this Mac's profile into `folder`, the shim into the shells of `shim`.
    static func write(
        for endpoint: HookEndpoint,
        in folder: AppSupportFolder,
        shim: ShellIntegration?,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) throws -> ClaudeLaunchFiles {
        let profile = ClaudeAgentSupport.Profile.mac(.thisMac(shim: shim, home: home))
        let written = try ClaudeAgentSupport.write(for: endpoint.address, profile: profile, in: folder.url)
        return ClaudeLaunchFiles(
            settings: written.settings,
            mcpConfig: written.mcpConfig,
            cleanSettings: written.cleanSettings
        )
    }
}
