import DrakkarModel
import Foundation

/// A machine's git with what runs over it, built from one client: the fetches and the workspaces' file tools never
/// ask another git, or other files of workspace settings, than the stores read.
package struct MachineGit: Sendable {
    package let git: any GitClient
    /// Runs every `git fetch` over ``git``.
    package let fetcher: RepositoryFetcher
    /// The files of the projects' workspace settings on the machine.
    package let workspaceSettings: any WorkspaceSettingsStore
    /// Tells what new workspaces miss and which agent files git ignores.
    package let workspaceFiles: any WorkspaceFileTools

    package init(git: any GitClient, workspaceSettings: any WorkspaceSettingsStore) {
        self.init(
            git: git,
            workspaceSettings: workspaceSettings,
            workspaceFiles: LocalWorkspaceFileTools(git: git, settings: workspaceSettings)
        )
    }

    /// Creates the parts with file tools of their own, as a harness's or a test's.
    package init(
        git: any GitClient,
        workspaceSettings: any WorkspaceSettingsStore,
        workspaceFiles: any WorkspaceFileTools
    ) {
        self.git = git
        fetcher = RepositoryFetcher(git: git)
        self.workspaceSettings = workspaceSettings
        self.workspaceFiles = workspaceFiles
    }
}
