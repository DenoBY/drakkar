import DrakkarModel
import DrakkarServices
import Foundation
import os

extension AppStore {
    private static let groupLog = Logger(subsystem: "dev.drakkar", category: "worktree")

    /// Returns the workspaces of the folder of several repositories at `root`, in creation order.
    package func workspaceGroups(of root: URL) -> [WorkspaceGroup] {
        let key = PathKey.normalized(root)
        return workspaceGroups.filter { PathKey.normalized($0.root) == key }
    }

    /// Returns the workspace of several repositories whose folder is `path` or holds it, `nil` for none.
    package func workspaceGroup(containing path: URL) -> WorkspaceGroup? {
        workspaceGroups.first { $0.contains(path) }
    }

    /// Keeps a workspace of several repositories, or takes its new state, for this and later launches: this Mac's
    /// host keeps the record.
    func keepGroup(_ group: WorkspaceGroup) {
        if let index = workspaceGroups.firstIndex(where: { $0.id == group.id }) {
            guard workspaceGroups[index] != group else { return }
            workspaceGroups[index] = group
        } else {
            workspaceGroups.append(group)
        }
        groupRecords.keep(group)
    }

    /// Drops the record of a workspace of several repositories; its members' markers are left as they are.
    func forgetGroup(_ id: UUID) {
        guard workspaceGroups.contains(where: { $0.id == id }) else { return }
        workspaceGroups.removeAll { $0.id == id }
        groupRecords.forget(id)
    }

    /// Brings back a workspace of several repositories after Undo of its Delete: its record, without git in
    /// the root its copies of the root's files, and the links to the rest of them in its folder.
    ///
    /// Only a whole one comes back: a member that stayed in the trash, or was erased instead, leaves the
    /// others ordinary workspaces of their projects, as a rolled back creation does.
    func restoreGroup(_ group: WorkspaceGroup) async {
        var present: [WorkspaceGroup.Member] = []
        var isKnown = true
        for member in group.members {
            switch await services.files.isFolder(member.worktree) {
            case true?: present.append(member)
            case false?: break
            case nil: isKnown = false
            }
        }
        guard present.count == group.members.count else {
            // Without knowing where every member is, none of them leaves the workspace.
            guard isKnown else {
                return Self.groupLog.error("Restoring a workspace of several repositories failed: not connected")
            }
            for member in present { await clearGroupID(of: member.worktree) }
            return
        }
        // The location holds `<root key>/<name>`.
        let location = group.folder.deletingLastPathComponent().deletingLastPathComponent()
        let leaving = workspaceGroupProjects(of: group.root) + [location]
        let preferences = preferences(for: group.root)
        // Before the links, as at creation: what the folder takes as its own must not land in a link.
        if group.member(of: group.root) == nil {
            _ = await services.worktrees.provideRootFiles(
                group.root,
                into: group.folder,
                leaving: leaving,
                preferences: preferences
            )
        }
        do {
            let failed = try await services.worktrees.linkRootFiles(
                group.root,
                into: group.folder,
                leaving: leaving,
                preferences: preferences
            )
            for failure in failed {
                Self.groupLog.error(
                    "Linking \(failure.path, privacy: .private) failed: \(failure.reason, privacy: .private)"
                )
            }
        } catch {
            Self.groupLog.error("Linking the root's files failed: \(String(describing: error), privacy: .private)")
        }
        keepGroup(group)
    }

    /// Every project of the open folder of several repositories at `root`; only the members when it is
    /// not open.
    private func workspaceGroupProjects(of root: URL) -> [URL] {
        let key = PathKey.normalized(root)
        let store = projects.first { PathKey.normalized($0.project.root) == key }
        return store?.repository.projects.map(\.path) ?? workspaceGroups(of: root).flatMap { $0.members.map(\.project) }
    }

    /// Makes a worktree that stays after its workspace of several repositories went an ordinary workspace
    /// of its project.
    func clearGroupID(of worktree: URL) async {
        do {
            try await services.worktrees.setGroupID(nil, of: worktree)
        } catch {
            Self.groupLog.error("Clearing a group id failed: \(String(describing: error), privacy: .private)")
        }
    }
}
