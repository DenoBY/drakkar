import DrakkarCore
import Foundation

extension AppStore {
    /// Returns the linked workspace `workspace` belongs to, `nil` when it is not linked.
    ///
    /// The link id the worktree's marker carries wins; a worktree without one is found by its path.
    package func link(of workspace: WorkspaceModel) -> WorkspaceLink? {
        if let id = workspace.linkID, let link = links.first(where: { $0.id == id }) {
            return link
        }
        return links.first { $0.member(at: workspace.path) != nil }
    }

    /// Returns the other repositories' worktrees of the linked workspace `workspace` belongs to.
    ///
    /// - Returns: The folders `claude` gets with `--add-dir`, in link order; empty when not linked.
    package func linkedDirectories(for workspace: WorkspaceModel) -> [URL] {
        link(of: workspace)?.others(than: workspace.path).map(\.worktree) ?? []
    }

    /// Returns the context a session starting in the pane `agentID` gets: in a linked workspace,
    /// the other repositories of the task; `nil` anywhere else.
    func sessionStartContext(forAgent agentID: String) async -> String? {
        guard let place = place(ofAgent: agentID) else { return nil }
        let workspace = place.project.workspace(of: place.tab)
        guard let link = link(of: workspace) else { return nil }
        let others = link.others(than: workspace.path).map(\.worktree)
        guard !others.isEmpty else { return nil }
        let counts = await changedFileCounts(in: others)
        // Re-check after await: the link may have been removed meanwhile.
        guard let current = links.first(where: { $0.id == link.id }) else { return nil }
        return current.sessionContext(at: workspace.path, changedFiles: counts)
    }

    /// Uncommitted files in each folder; a folder whose `git status` is not done in time has no count,
    /// as the `SessionStart` hook waits for the reply.
    private func changedFileCounts(in folders: [URL]) async -> [URL: Int] {
        let git = services.git
        let reads = folders.map { folder in
            Task { try? await git.status(in: folder).changes.count }
        }
        let deadline = Task {
            try? await Task.sleep(for: Self.changedFilesTimeout)
            for read in reads { read.cancel() }
        }
        defer { deadline.cancel() }
        var counts: [URL: Int] = [:]
        for (folder, read) in zip(folders, reads) {
            counts[folder] = await read.value
        }
        return counts
    }

    /// How long the count of changed files may take; the hook's `curl` gives up after 2 s.
    static let changedFilesTimeout = Duration.seconds(1)
}
