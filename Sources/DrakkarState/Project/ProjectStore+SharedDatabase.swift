import DrakkarCore
import DrakkarServices
import Foundation

extension ProjectStore {
    /// True when a new workspace would copy a `.env` that points at main's database and nothing
    /// sets up its own: no setup, `.env` on the copy list, a database key in it, not dismissed.
    package var sharedDatabaseWarning: Bool {
        let preferences = app?.preferences(for: project.root) ?? ProjectPreferences(root: project.root)
        let settings = workspaceSettings()
        let envURL = project.root.appending(path: ".env")
        // A `.env` is a few lines; reading it where the form is built is cheap.
        let envText = try? String(contentsOf: envURL, encoding: .utf8)
        return SharedDatabaseWarning.applies(
            hasSetup: settings.setup != nil,
            copy: settings.copy,
            envText: envText,
            dismissed: preferences.hideSharedDatabaseWarning
        )
    }

    /// Don't show again: hides the warning for the project, in the form and under its workspaces.
    package func dismissSharedDatabaseWarning() {
        updatePreferences { $0.hideSharedDatabaseWarning = true }
        for (key, status) in setupStatuses where status == .sharedDatabase { setupStatuses[key] = nil }
    }

    /// Puts the warning strip under a workspace just made without a setup.
    func noteSharedDatabase(in path: URL, agent: AgentKind) {
        guard agent == .claude, !waitsForApproval(path), setupStatus(at: path) == nil, sharedDatabaseWarning else {
            return
        }
        setSetupStatus(.sharedDatabase, at: path)
    }

    /// Once `.drakkar/workspace.json` (or Drakkar) has a setup, the warning strips offer to run it.
    func promoteSharedDatabaseStrips() {
        guard setupStatuses.values.contains(.sharedDatabase), let setup = workspaceSettings().setup else { return }
        for (key, status) in setupStatuses where status == .sharedDatabase {
            setupStatuses[key] = .setupReady(SkippedSetup(command: setup))
        }
    }
}
