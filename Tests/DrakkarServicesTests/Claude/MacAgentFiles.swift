import DrakkarCore
import DrakkarHost
import DrakkarModel
import Foundation

@testable import DrakkarServices

/// This Mac's agent files as the composition root writes them (`ThisMacHost.writeAgentFiles`): the host's
/// ``ClaudeAgentSupport`` with the profile of ``MacAgentSetup/thisMac(shim:home:claude:)``.
enum MacAgentFiles {
    /// Where this Mac's status line reads its mode.
    static var mode: StatusLineScript.ModeSetting {
        let setup = MacAgentSetup.thisMac(shim: nil)
        return StatusLineScript.ModeSetting(file: setup.modeFile, key: setup.modeKey)
    }

    /// Writes the files of this Mac's profile into `folder`, the shim into the shells of `shim`.
    static func write(
        for endpoint: HookEndpoint,
        in folder: AppSupportFolder,
        shim: ShellIntegration?,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) throws -> HookFiles {
        let profile = ClaudeAgentSupport.Profile.mac(.thisMac(shim: shim, home: home))
        let written = try ClaudeAgentSupport.write(for: endpoint.address, profile: profile, in: folder.url)
        return HookFiles(settings: written.settings, mcpConfig: written.mcpConfig, cleanSettings: written.cleanSettings)
    }
}
