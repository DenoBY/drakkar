import DrakkarHost
import DrakkarModel
import Foundation

extension AgentLaunchFiles {
    package static func claude(
        hookURL: String,
        token: String,
        settings: URL,
        mcpConfig: URL?,
        cleanSettings: URL? = nil
    ) -> AgentLaunchFiles {
        AgentLaunchFiles(
            hookURL: hookURL,
            token: token,
            files: AgentOwnValue(
                ClaudeLaunchFiles(settings: settings, mcpConfig: mcpConfig, cleanSettings: cleanSettings)
            ),
            allowCleanStart: cleanSettings != nil
        )
    }
}
