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
            agents: AgentDefinitions.known.registry,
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
        AgentFilesSync(
            platform: DarwinPlatform(processes: SystemProcessRunner()),
            agents: AgentDefinitions.known.registry
        )
    }
}

extension AgentFilesSync {
    /// The sync of this Mac's own host, its git `git`.
    init(git: any GitClient) {
        self.init(
            git: git,
            platform: DarwinPlatform(processes: SystemProcessRunner()),
            agents: AgentDefinitions.known.registry
        )
    }
}

/// The links the host makes in the folder of a workspace of several repositories, as a test reads them on disk.
enum RootLink {
    /// True when `name` in `folder` is a link to the entry of `root` named so.
    static func isLink(_ name: String, in folder: URL, root: URL) -> Bool {
        guard
            let destination = try? FileManager.default.destinationOfSymbolicLink(
                atPath: folder.appending(path: name).path(percentEncoded: false)
            )
        else { return false }
        return PathKey.standard(URL(filePath: destination))
            == PathKey.standard(root.appending(path: name))
    }
}
