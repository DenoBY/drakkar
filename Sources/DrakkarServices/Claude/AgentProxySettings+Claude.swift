import DrakkarModel
import Foundation

extension AgentProxySettings {
    package static func claude(_ folders: ClaudeFolders) -> AgentProxySettings {
        AgentProxySettings(file: folders.settingsFile) {
            guard let data = await folders.settingsData() else { return Found() }
            return Found(
                proxy: ClaudeSettingsProxy.proxy(fromSettings: data),
                exceptions: ClaudeSettingsEnvironment.variables(fromSettings: data)
                    .filter { NoProxy.names.contains($0.key) }
            )
        }
    }
}
