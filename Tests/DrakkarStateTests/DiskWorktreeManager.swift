import DrakkarHost
import DrakkarHostDarwin
import DrakkarModel
import DrakkarServices
import Foundation

extension GitWorktreeManager {
    /// A manager whose workspaces this Mac's own host makes on its disk, as the app's does, its programs run by
    /// `runner` and its setup and teardown by `shell`.
    init(
        git: any GitClient,
        workspaceSettings: any WorkspaceSettingsStore,
        runner: any ProcessRunner,
        shell: String,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        trash: WorktreeTrash = WorktreeTrash(),
        ports: PortLedger = PortLedger()
    ) {
        let disk = DiskWorkspaceMaker(
            platform: DarwinPlatform(processes: runner, shell: shell),
            agents: AgentAdapters.registry,
            ports: ports,
            trash: trash
        )
        self.init(git: git, workspaceSettings: workspaceSettings, maker: disk, scripts: disk, remover: disk, home: home)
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

extension AgentFilesSync {
    /// The sync this Mac's own host carries the synced files with, on its disk.
    static var onThisMac: AgentFilesSync {
        AgentFilesSync(platform: DarwinPlatform(processes: SystemProcessRunner()), agents: AgentAdapters.registry)
    }
}

extension AgentFilesSync {
    /// The sync of this Mac's own host, its git `git`.
    init(git: any GitClient) {
        self.init(git: git, platform: DarwinPlatform(processes: SystemProcessRunner()), agents: AgentAdapters.registry)
    }
}
