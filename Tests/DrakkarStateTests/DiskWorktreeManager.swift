import DrakkarHost
import DrakkarHostDarwin
import DrakkarModel
import DrakkarServices
import Foundation

extension GitWorktreeManager {
    /// A manager whose workspaces this Mac's own host makes on its disk, as the app's does, its programs run by
    /// `runner`.
    init(
        git: any GitClient,
        workspaceSettings: any WorkspaceSettingsStore,
        runner: any ProcessRunner,
        shell: String,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        trash: WorktreeTrash = WorktreeTrash(),
        ports: PortLedger = PortLedger()
    ) {
        self.init(
            git: git,
            workspaceSettings: workspaceSettings,
            maker: DiskWorkspaceMaker(
                platform: DarwinPlatform(processes: runner),
                agents: AgentAdapters.registry,
                ports: ports
            ),
            runner: runner,
            shell: shell,
            home: home,
            trash: trash
        )
    }
}

extension WorktreeMarkerStore {
    /// Writes a worktree's marker as its host would, for a fixture.
    func write(_ marker: DrakkarWorktreeMarker, in worktree: URL) async throws {
        let file = try await CLIGitClient(runner: SystemProcessRunner()).gitPath(
            DrakkarWorktreeMarker.fileName,
            in: worktree
        )
        try marker.encoded().write(to: file, options: .atomic)
    }
}
