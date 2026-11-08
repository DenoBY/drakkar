import DrakkarModel
import DrakkarServices
import Foundation
import os

/// A subagent's copy that ``ProjectStore/cleanForRemoval(_:)`` found clean, with what its removal needs.
struct CleanCopy {
    let copy: WorkspaceModel
    let marker: DrakkarWorktreeMarker
    /// The commit the check read; its branch goes only while it is still there.
    let head: String
    /// The branch or commit of its parent that holds its work.
    let parentRef: String
}

/// The subagents' copies of a workspace of a folder of several repositories: one folder with a copy of each
/// project, each listed by its project's store, which goes as one.
extension AppStore {
    private static let groupCopyLog = Logger(subsystem: "dev.drakkar", category: "worktree")

    /// Removes the subagent's copy of a workspace of several repositories that `copy`, one project's copy, is
    /// in, when nothing uses it and the copy of every project holds nothing its parent lacks: the projects'
    /// copies first, the root's own last, then a folder without git with its links.
    ///
    /// Each project's copy is checked as one of a single repository is (``ProjectStore/cleanForRemoval(_:)``);
    /// one with work keeps them all, as does a tab inside the folder or a project's copy no store lists yet.
    func removeGroupCopyIfClean(containing copy: WorkspaceModel, in store: ProjectStore) async {
        guard let marker = store.subagentMarker(of: copy), let id = marker.groupID,
            let group = workspaceGroups.first(where: { $0.id == id })
        else { return }
        let folder = WorkspaceGroup.copyFolder(
            of: copy.path,
            project: URL(filePath: marker.projectRoot, directoryHint: .isDirectory),
            root: group.root
        )
        let key = PathKey.normalized(folder)
        guard removingGroupCopies.insert(key).inserted else { return }
        defer { removingGroupCopies.remove(key) }
        let onDisk = await services.worktrees.groupCopyProjects(in: folder).count
        // Re-check after await: a tab may have opened there meanwhile.
        guard !holdsTabs(inside: folder, of: group) else {
            copy.removalCheckedAt = nil
            return
        }
        let parts = groupCopyParts(in: folder, of: group)
        // A project's copy on disk that no store lists yet, or lists from before the hook marked it, would be
        // left behind alone: its store reads it again, and the check its work starts takes them all.
        guard parts.count == onDisk else {
            let root = store.owner ?? store
            for project in [root] + root.members where !parts.contains(where: { $0.store === project }) {
                project.scheduleRefresh()
            }
            return
        }
        await removeIfAllClean(parts, folder: folder, of: group)
    }

    /// Checks every project's copy in the copy at `folder` and removes them all when each is clean, deepest
    /// first, as the root's own copy holds the others; then the folder, when it is no worktree itself.
    private func removeIfAllClean(
        _ parts: [(store: ProjectStore, copy: WorkspaceModel)],
        folder: URL,
        of group: WorkspaceGroup
    ) async {
        var clean: [(store: ProjectStore, copy: CleanCopy)] = []
        for part in parts {
            guard let ready = await part.store.cleanForRemoval(part.copy) else { return }
            clean.append((part.store, ready))
        }
        let depth = { (part: (store: ProjectStore, copy: CleanCopy)) in part.copy.copy.path.pathComponents.count }
        var left = clean.sorted { depth($0) > depth($1) }
        while let part = left.first {
            // Re-check after await, right before each removal and without one in between: a project's copy
            // checked first may have got a tab, a subagent or a process while the others were checked or went.
            guard !holdsTabs(inside: folder, of: group), left.allSatisfy({ $0.store.isStillClean($0.copy) }) else {
                return
            }
            guard await part.store.remove(part.copy) else { return }
            left.removeFirst()
        }
        let key = PathKey.normalized(folder)
        guard !clean.contains(where: { PathKey.normalized($0.copy.copy.path) == key }) else { return }
        do {
            _ = try await services.worktrees.removeGroupCopyFolderIfOnlyLinks(folder)
        } catch {
            Self.groupCopyLog.error("Removing a copy's folder failed: \(String(describing: error), privacy: .private)")
        }
    }

    /// The projects' copies in the copy of `group` at `folder`, with the store that lists each.
    func groupCopyParts(
        in folder: URL,
        of group: WorkspaceGroup
    ) -> [(store: ProjectStore, copy: WorkspaceModel)] {
        let key = PathKey.normalized(folder)
        return allStores.flatMap { store in
            store.subagentCopies().compactMap { copy, marker in
                guard marker.groupID == group.id else { return nil }
                let project = URL(filePath: marker.projectRoot, directoryHint: .isDirectory)
                let holder = WorkspaceGroup.copyFolder(of: copy.path, project: project, root: group.root)
                return PathKey.normalized(holder) == key ? (store, copy) : nil
            }
        }
    }

    /// True while a tab of the folder of several repositories runs in the copy at `folder` or inside it.
    func holdsTabs(inside folder: URL, of group: WorkspaceGroup) -> Bool {
        let key = PathKey.normalized(folder)
        let root = PathKey.normalized(group.root)
        return projects.filter { PathKey.normalized($0.project.root) == root }.contains { store in
            store.tabs.contains { tab in
                let path = PathKey.normalized(tab.workspacePath)
                return path == key || path.hasPrefix(key + "/")
            }
        }
    }
}

/// The row of a subagent's copy of a workspace of a folder of several repositories without git: the copy's
/// folder, where the subagent works, standing for the copies of all its projects.
struct GroupCopyRow {
    let model: WorkspaceModel
    /// The workspace the copy was made of.
    let group: UUID
    /// The workspace's folder, normalized, which the row is shown under.
    let workspace: String
}

/// A subagent's copy of a workspace of several repositories as its row stands for it.
struct GroupCopy {
    /// The copy's folder, where its subagent works.
    let folder: URL
    let group: WorkspaceGroup
    /// The copy of each project, with the store that lists it.
    let parts: [(store: ProjectStore, copy: WorkspaceModel)]
}

extension ProjectStore {
    /// The subagents' copies of the workspace of several repositories at `folder` that only its projects'
    /// stores list, one row per copy at the copy's folder (``GroupCopyRow``).
    ///
    /// A root that is a repository lists its own copy of each, which is the copy's folder; a root without
    /// git has none, and gets a row of its own for each.
    func groupCopies(under folder: URL) -> [WorkspaceModel] {
        guard let model = workspace(at: folder), let group = workspaceGroup(of: model) else { return [] }
        var shown = Set((agentWorktrees[folder] ?? []).map { PathKey.normalized($0.path) })
        var rows: [WorkspaceModel] = []
        for member in group.members {
            let project = PathKey.normalized(member.project)
            guard let store = members.first(where: { PathKey.normalized($0.project.root) == project }) else { continue }
            let worktree = PathKey.normalized(member.worktree)
            let copies = store.agentWorktrees.first { PathKey.normalized($0.key) == worktree }?.value ?? []
            for copy in copies {
                let holder = WorkspaceGroup.copyFolder(of: copy.path, project: member.project, root: group.root)
                guard shown.insert(PathKey.normalized(holder)).inserted else { continue }
                rows.append(groupCopyRow(at: holder, like: copy, of: group, under: folder))
            }
        }
        // The rows of copies gone go with them.
        let under = PathKey.normalized(folder)
        groupCopyRows = groupCopyRows.filter { $0.value.workspace != under || shown.contains($0.key) }
        return rows
    }

    /// The row of the copy at `folder`, made once, named and shown like `copy`, one of its projects' copies.
    private func groupCopyRow(
        at folder: URL,
        like copy: WorkspaceModel,
        of group: WorkspaceGroup,
        under workspace: URL
    ) -> WorkspaceModel {
        let key = PathKey.normalized(folder)
        if let row = groupCopyRows[key], row.group == group.id {
            row.model.update(branch: copy.branch)
            return row.model
        }
        let model = WorkspaceModel(
            path: folder,
            isMain: false,
            branch: copy.branch,
            folderName: folder.lastPathComponent,
            kind: copy.kind
        )
        model.markerBranch = copy.markerBranch
        model.update(parentPath: workspace)
        groupCopyRows[key] = GroupCopyRow(model: model, group: group.id, workspace: PathKey.normalized(workspace))
        return model
    }

    /// True when the row `copy` stands for a subagent's copy of a workspace of several repositories, which goes
    /// only as a whole.
    package func isGroupCopy(_ copy: WorkspaceModel) -> Bool {
        groupCopy(of: copy) != nil
    }

    /// The subagent's copy of a workspace of several repositories that the row `copy` stands for: the row of
    /// a root without git, or the root's own copy; `nil` for any other copy and in a project's own store.
    func groupCopy(of copy: WorkspaceModel) -> GroupCopy? {
        guard owner == nil, case .multiRepo = repository, let app else { return nil }
        let key = PathKey.normalized(copy.path)
        if let row = groupCopyRows[key], row.model === copy,
            let group = app.workspaceGroups.first(where: { $0.id == row.group })
        {
            return GroupCopy(folder: copy.path, group: group, parts: app.groupCopyParts(in: copy.path, of: group))
        }
        guard let marker = subagentMarker(of: copy), let id = marker.groupID,
            let group = app.workspaceGroups.first(where: { $0.id == id })
        else { return nil }
        let project = URL(filePath: marker.projectRoot, directoryHint: .isDirectory)
        let folder = WorkspaceGroup.copyFolder(of: copy.path, project: project, root: group.root)
        return GroupCopy(folder: folder, group: group, parts: app.groupCopyParts(in: folder, of: group))
    }
}
