import DrakkarHost
import DrakkarHostDarwin
import DrakkarModel
import Foundation

@testable import DrakkarServices

extension GitWorktreeManager {
    /// A manager whose workspaces this Mac's own host makes on its disk, as the app's does, its git run by `hostRunner`.
    init(
        git: any GitClient,
        workspaceSettings: any WorkspaceSettingsStore,
        runner: any ProcessRunner,
        shell: String,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        trash: WorktreeTrash = WorktreeTrash(),
        teardowns: TrashTeardownLedger = TrashTeardownLedger(file: nil),
        ports: PortLedger = PortLedger(),
        hostRunner: any ProcessRunner = TempRepository.runner
    ) {
        self.init(
            git: git,
            workspaceSettings: workspaceSettings,
            maker: DiskWorkspaceMaker(
                platform: DarwinPlatform(processes: hostRunner),
                agents: AgentAdapters.registry,
                ports: ports
            ),
            runner: runner,
            shell: shell,
            home: home,
            trash: trash,
            teardowns: teardowns
        )
    }
}

extension GitWorktreeManager {
    /// The host's maker the manager's workspaces come from, for what a test reads of it.
    var disk: DiskWorkspaceMaker {
        guard let disk = maker as? DiskWorkspaceMaker else { preconditionFailure("The workspaces come from no disk") }
        return disk
    }
}

extension WorktreeMarkerStore {
    /// Writes a worktree's marker as its host would, for a fixture.
    func write(_ marker: DrakkarWorktreeMarker, in worktree: URL) async throws {
        let file = try await TempRepository.client.gitPath(DrakkarWorktreeMarker.fileName, in: worktree)
        try marker.encoded().write(to: file, options: .atomic)
    }
}
