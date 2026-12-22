import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation
import Observation

/// The workspaces of folders of several repositories, open or not, as this Mac's host keeps them, the subagents'
/// copies of them, and the names workspaces being created hold in every project.
@Observable
package final class AppWorkspaceGroups {
    /// Workspaces of folders of several repositories, open or not.
    package private(set) var all: [WorkspaceGroup] = []
    /// The workspaces of several repositories this Mac's host keeps: ``all`` is what it last told.
    @ObservationIgnored let records: HostWorkspaceGroups
    /// The folders of subagents' copies of workspaces of several repositories being checked for removal, by
    /// normalized path: each project's store asks for its own copy, and one check takes them all.
    @ObservationIgnored var removingGroupCopies: Set<String> = []
    /// `ws-N` names promised to workspaces being created in any project, before their folders exist.
    ///
    /// One set for all projects: a workspace of a folder of several repositories takes its name in each of
    /// its projects, so two projects creating at once could otherwise pick the same name.
    @ObservationIgnored var reservedWorkspaceNames: Set<String> = []
    /// The trash gives back one worktree after another: a record or row made from the first ones would show a part of
    /// the workspace, for a Delete to take as the whole.
    @ObservationIgnored private var restoring: Set<UUID> = []
    /// How many names of ``reservedWorkspaceNames`` were given back.
    @ObservationIgnored var releasedWorkspaceNames = 0
    @ObservationIgnored let services: StoreServices
    /// What is kept about each project: the files a restored workspace takes from its root.
    @ObservationIgnored let preferences: Preferences
    /// The open projects and every store.
    @ObservationIgnored let appWindows: AppWindows

    private static let log = DrakkarLog(.app)
    private static let groupLog = DrakkarLog(.workspaces)

    init(client: HostClient, services: StoreServices, preferences: Preferences, appWindows: AppWindows) {
        let storageLog = DrakkarLog(.storage)
        records = HostWorkspaceGroups(client: client) { method, error in
            storageLog.error("A call of the workspace groups failed", error: error, context: method)
        }
        self.services = services
        self.preferences = preferences
        self.appWindows = appWindows
    }

    /// Reads what this Mac's host keeps, at the start.
    func load() async {
        all = await records.load() ?? []
    }

    /// Follows the changes other clients make on the host.
    func listen() -> Task<Void, Never> {
        let changes = records.changes()
        return Task { [weak self] in
            for await _ in changes { await self?.reload() }
        }
    }

    /// Reads the workspaces of several repositories again after another client changed them.
    func reload() async {
        while true {
            let before = all
            let read = await records.load()
            // Re-check after await: a change made meanwhile went out after the read began.
            guard all == before else { continue }
            guard let read else {
                return Self.log.error("Reading the workspace groups again failed; they stay as they are")
            }
            all = read
            return
        }
    }

    /// Returns the workspaces of the folder of several repositories at `root`, in creation order.
    package func workspaceGroups(of root: URL) -> [WorkspaceGroup] {
        let key = PathKey.normalized(root)
        return all.filter { PathKey.normalized($0.root) == key }
    }

    /// Keeps a workspace of several repositories, or takes its new state, for this and later launches: this Mac's
    /// host keeps the record.
    func keepGroup(_ group: WorkspaceGroup) {
        if let index = all.firstIndex(where: { $0.id == group.id }) {
            guard all[index] != group else { return }
            all[index] = group
        } else {
            all.append(group)
        }
        records.keep(group)
    }

    /// Drops the record of a workspace of several repositories; its members' markers are left as they are.
    func forgetGroup(_ id: UUID) {
        guard all.contains(where: { $0.id == id }) else { return }
        all.removeAll { $0.id == id }
        records.forget(id)
    }

    func startRestoring(_ id: UUID) {
        restoring.insert(id)
    }

    func endRestoring(_ id: UUID) {
        restoring.remove(id)
    }

    func isBeingRestored(_ id: UUID) -> Bool {
        restoring.contains(id)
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
        let preferences = self.preferences.preferences(for: group.root)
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
                    "Linking a root's file failed",
                    detail: "\(failure.path): \(failure.reason)"
                )
            }
        } catch {
            Self.groupLog.error("Linking the root's files failed", error: error)
        }
        keepGroup(group)
    }

    /// Every project of the open folder of several repositories at `root`; only the members when it is
    /// not open.
    private func workspaceGroupProjects(of root: URL) -> [URL] {
        let key = PathKey.normalized(root)
        let store = appWindows.projects.first { PathKey.normalized($0.project.root) == key }
        return store?.repository.projects.map(\.path) ?? workspaceGroups(of: root).flatMap { $0.members.map(\.project) }
    }

    /// Makes a worktree that stays after its workspace of several repositories went an ordinary workspace
    /// of its project.
    func clearGroupID(of worktree: URL) async {
        do {
            try await services.worktrees.setGroupID(nil, of: worktree)
        } catch {
            Self.groupLog.error("Clearing a group id failed", error: error)
        }
    }
}

/// The subagents' copies of a workspace of a folder of several repositories: one folder with a copy of each
/// project, each listed by its project's store, which goes as one.
extension AppWorkspaceGroups {
    /// Removes the subagent's copy of a workspace of several repositories that `copy`, one project's copy, is
    /// in, when nothing uses it and the copy of every project holds nothing its parent lacks: the projects'
    /// copies first, the root's own last, then a folder without git with its links.
    ///
    /// Each project's copy is checked as one of a single repository is (``AgentCopies/cleanForRemoval(_:)``);
    /// one with work keeps them all, as does a tab inside the folder or a project's copy no store lists yet.
    func removeGroupCopyIfClean(containing copy: WorkspaceModel, in store: ProjectStore) async {
        guard let marker = store.agentCopies.subagentMarker(of: copy), let id = marker.groupID,
            let group = all.first(where: { $0.id == id })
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
                project.watch.scheduleRefresh()
            }
            return
        }
        await removeIfAllClean(parts, folder: folder, of: group)
    }

    /// Checks every project's copy in the copy at `folder` and removes them all when each is clean, deepest
    /// first, as the root's own copy holds the others; then the folder, when it is no worktree itself.
    private func removeIfAllClean(
        _ parts: [(store: any GroupCopyLister, copy: WorkspaceModel)],
        folder: URL,
        of group: WorkspaceGroup
    ) async {
        var clean: [(store: any GroupCopyLister, copy: CleanCopy)] = []
        for part in parts {
            guard let ready = await part.store.agentCopies.cleanForRemoval(part.copy) else { return }
            clean.append((part.store, ready))
        }
        let depth = { (part: (store: any GroupCopyLister, copy: CleanCopy)) in part.copy.copy.path.pathComponents.count
        }
        var left = clean.sorted { depth($0) > depth($1) }
        while let part = left.first {
            // Re-check after await, right before each removal and without one in between: a project's copy
            // checked first may have got a tab, a subagent or a process while the others were checked or went.
            guard !holdsTabs(inside: folder, of: group), left.allSatisfy({ $0.store.agentCopies.isStillClean($0.copy) })
            else { return }
            guard await part.store.agentCopies.remove(part.copy) else { return }
            left.removeFirst()
        }
        let key = PathKey.normalized(folder)
        guard !clean.contains(where: { PathKey.normalized($0.copy.copy.path) == key }) else { return }
        do {
            _ = try await services.worktrees.removeGroupCopyFolderIfOnlyLinks(folder)
        } catch {
            Self.groupLog.error("Removing a copy's folder failed", error: error)
        }
    }

    /// The projects' copies in the copy of `group` at `folder`, with the store that lists each.
    func groupCopyParts(
        in folder: URL,
        of group: WorkspaceGroup
    ) -> [(store: any GroupCopyLister, copy: WorkspaceModel)] {
        let key = PathKey.normalized(folder)
        return appWindows.allStores.flatMap { store in
            store.agentCopies.subagentCopies().compactMap { copy, marker in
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
        return appWindows.projects.filter { PathKey.normalized($0.project.root) == root }.contains { store in
            store.tabs.contains { tab in
                let path = PathKey.normalized(tab.workspacePath)
                return PathKey.isWithin(path, key)
            }
        }
    }
}

extension AppWorkspaceGroups: ProjectGroupsApp {}
