import DrakkarModel
import Foundation

extension ProjectStore {
    /// Don't show again: hides the warning for the project, in the form and under its workspaces.
    package func dismissSharedDatabaseWarning() {
        updatePreferences { $0.hideSharedDatabaseWarning = true }
        for (key, status) in setups.statuses where status == .sharedDatabase { setups.statuses[key] = nil }
    }

    /// Puts the warning strip under a workspace just made without a setup.
    func noteSharedDatabase(in path: URL, agent: AgentKind) {
        guard agent.isAgent, !setups.waitsForApproval(path), setups.status(at: path) == nil,
            settings.sharedDatabaseWarning
        else {
            return
        }
        setups.setStatus(.sharedDatabase, at: path)
    }

    /// Once `.drakkar/workspace/workspace.json` (or Drakkar) has a setup, the warning strips offer to run it.
    func promoteSharedDatabaseStrips() {
        guard setups.statuses.values.contains(.sharedDatabase), let setup = settings.snapshot().setup else { return }
        for (key, status) in setups.statuses where status == .sharedDatabase {
            setups.statuses[key] = .setupReady(SkippedSetup(command: setup))
        }
    }
}
