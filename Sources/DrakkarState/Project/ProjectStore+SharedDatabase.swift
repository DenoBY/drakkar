import DrakkarModel
import Foundation

extension ProjectStore {
    /// True when a new workspace would copy a `.env` that points at main's database and nothing
    /// sets up its own: no setup, a `.env` file (`.env`, `.env.local`, …) on the copy list with a
    /// database key in it, not dismissed.
    package var sharedDatabaseWarning: Bool {
        let preferences = app?.preferences(for: project.root) ?? ProjectPreferences(root: project.root)
        let settings = workspaceSettings()
        // The machine reads the root's `.env` files with the workspace settings, again when one of them changes.
        return SharedDatabaseWarning.applies(
            hasSetup: settings.setup != nil,
            copy: settings.copy,
            databaseEnvFiles: workspaceSettingsFiles.databaseEnvFiles,
            dismissed: preferences.hideSharedDatabaseWarning
        )
    }

    /// Don't show again: hides the warning for the project, in the form and under its workspaces.
    package func dismissSharedDatabaseWarning() {
        updatePreferences { $0.hideSharedDatabaseWarning = true }
        for (key, status) in setups.statuses where status == .sharedDatabase { setups.statuses[key] = nil }
    }

    /// Puts the warning strip under a workspace just made without a setup.
    func noteSharedDatabase(in path: URL, agent: AgentKind) {
        guard agent.isAgent, !setups.waitsForApproval(path), setups.status(at: path) == nil, sharedDatabaseWarning
        else {
            return
        }
        setups.setStatus(.sharedDatabase, at: path)
    }

    /// Once `.drakkar/workspace/workspace.json` (or Drakkar) has a setup, the warning strips offer to run it.
    func promoteSharedDatabaseStrips() {
        guard setups.statuses.values.contains(.sharedDatabase), let setup = workspaceSettings().setup else { return }
        for (key, status) in setups.statuses where status == .sharedDatabase {
            setups.statuses[key] = .setupReady(SkippedSetup(command: setup))
        }
    }
}
