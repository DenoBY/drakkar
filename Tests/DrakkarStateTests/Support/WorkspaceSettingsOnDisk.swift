import DrakkarHost
import DrakkarModel
import DrakkarServices
import Foundation

nonisolated extension ProjectWorkspaceSettings {
    /// The settings of `project` as its files on this disk and `preferences` make them, read as its host reads them.
    static func onDisk(
        project: URL,
        preferences: ProjectPreferences,
        agents: AgentRegistry = AgentDefinitions.known.registry
    ) -> ProjectWorkspaceSettings {
        let files = WorkspaceSettingsDisk.files(
            of: project,
            copyListFiles: agents.copyListFiles,
            log: DrakkarLog.silent
        )
        return read(files, preferences: preferences, agents: agents)
    }

    /// Tells whether the workspaces of `project` are set up, its files read on this disk as its host reads them.
    static func isSetUpOnDisk(
        project: URL,
        preferences: ProjectPreferences,
        agents: AgentRegistry = AgentDefinitions.known.registry
    ) -> Bool {
        let files = WorkspaceSettingsDisk.files(
            of: project,
            copyListFiles: agents.copyListFiles,
            log: DrakkarLog.silent
        )
        return isSetUp(files, preferences: preferences)
    }
}
