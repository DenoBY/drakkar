import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation
import Synchronization

/// The real manager that lets a test look at Drakkar, or change the disk, before each removal plan runs; the remover of
/// this Mac's in-process host too, so a Delete the host runs steps through the same hooks.
final class RemovalSpy: WorktreeManager, WorkspaceRemover {
    let inner: GitWorktreeManager
    /// The maker `inner` removes with, which keeps the trash on disk.
    let remover: any WorkspaceRemover
    /// Called with the repository before its plan runs.
    let beforeRemove = Mutex<(@Sendable (URL) async -> Void)?>(nil)
    /// Called once before the next purge runs.
    let beforePurge = Mutex<(@Sendable () async -> Void)?>(nil)
    /// Makes the next restore one that does not reach the machine: nothing moves.
    let nextRestoreUnreached = Mutex(false)
    /// Called once after the next read of the trash, before it returns.
    let afterTrashRead = Mutex<(@Sendable () async -> Void)?>(nil)
    /// The plans removed, in order, the app's and the host's alike.
    let plans = Mutex<[[RemovalStep]]>([])
    /// Makes the next creation fail with this error once its worktree is added and its setup ran.
    let nextCreationFails = Mutex<WorktreeError?>(nil)

    init(_ inner: GitWorktreeManager, remover: any WorkspaceRemover) {
        self.remover = remover
        self.inner = inner
    }

    func layout(for project: URL, settings: Settings) async throws -> WorktreeLayout {
        try await inner.layout(for: project, settings: settings)
    }

    func nextFreeName(in project: URL, layout: WorktreeLayout, excluding: Set<String>) async throws -> String {
        try await inner.nextFreeName(in: project, layout: layout, excluding: excluding)
    }

    func create(
        _ options: WorkspaceOptions,
        in project: URL,
        layout: WorktreeLayout,
        preferences: ProjectPreferences,
        progress: (@Sendable (CopyProgress) -> Void)?
    ) async throws -> CreatedWorkspace {
        try await inner.create(options, in: project, layout: layout, preferences: preferences, progress: progress)
    }

    func create(
        _ options: WorkspaceOptions,
        in project: URL,
        layout: WorktreeLayout,
        preferences: ProjectPreferences,
        reports: CreationReports
    ) async throws -> CreatedWorkspace {
        let created = try await inner.create(
            options,
            in: project,
            layout: layout,
            preferences: preferences,
            reports: reports
        )
        if let error = nextCreationFails.withLock({ $0.take() }) { throw error }
        return created
    }

    func setup(
        _ workspace: URL,
        in project: URL,
        preferences: ProjectPreferences,
        projects: [String]?
    ) async -> SetupOutcome? {
        await inner.setup(workspace, in: project, preferences: preferences, projects: projects)
    }

    func fullSetup(
        _ workspace: URL,
        in project: URL,
        preferences: ProjectPreferences,
        projects: [String]?
    ) async -> SetupOutcome? {
        await inner.fullSetup(workspace, in: project, preferences: preferences, projects: projects)
    }

    func workspaces(in project: URL) async throws -> [Workspace] {
        try await inner.workspaces(in: project)
    }

    func remove(
        plan steps: [RemovalStep],
        in project: URL,
        preferences: ProjectPreferences,
        trash: TrashRequest?,
        projects: [String]?
    ) async -> RemovalResult {
        if let hook = beforeRemove.withLock({ $0 }) { await hook(project) }
        plans.withLock { $0.append(steps) }
        return await inner.remove(plan: steps, in: project, preferences: preferences, trash: trash, projects: projects)
    }

    func restore(_ trashed: [TrashedWorktree]) async -> [RestoreFailure] {
        if nextRestoreUnreached.withLock({ unreached in
            defer { unreached = false }; return unreached
        }) {
            return trashed.map { RestoreFailure(record: $0, reason: "not connected to its machine", notReached: true) }
        }
        return await inner.restore(trashed)
    }

    func purge(_ trashed: [TrashedWorktree], teardown: TeardownAtPurge) async -> PurgeResult {
        if let hook = beforePurge.withLock({ hook in
            defer { hook = nil }; return hook
        }) {
            await hook()
        }
        return await inner.purge(trashed, teardown: teardown)
    }

    func trashedWorktrees(settings: Settings, projects: [URL]) async -> [TrashedWorktree] {
        let read = await inner.trashedWorktrees(settings: settings, projects: projects)
        if let hook = afterTrashRead.withLock({ hook in
            defer { hook = nil }; return hook
        }) {
            await hook()
        }
        return read
    }

    func trashedWorktrees(root: URL?, projects: [URL]) async -> [TrashedWorktree] {
        await remover.trashedWorktrees(root: root, projects: projects)
    }

    func groupLayout(for root: URL, isRepository: Bool, settings: Settings) async throws -> WorktreeLayout {
        try await inner.groupLayout(for: root, isRepository: isRepository, settings: settings)
    }

    func nextFreeGroupName(in options: GroupWorkspaceOptions, excluding: Set<String>) async throws -> String {
        try await inner.nextFreeGroupName(in: options, excluding: excluding)
    }

    func createGroup(
        _ options: GroupWorkspaceOptions,
        progress: (@Sendable (CopyProgress) -> Void)?,
        added: (@Sendable (URL) -> Void)?
    ) async throws(GroupCreationError) -> CreatedGroup {
        try await inner.createGroup(options, progress: progress, added: added)
    }

    func addGroupProject(
        _ project: GroupProjectOptions,
        to group: WorkspaceGroup,
        place: Int,
        projects: [String]
    ) async throws -> CreatedWorkspace {
        try await inner.addGroupProject(project, to: group, place: place, projects: projects)
    }

    func setGroupID(_ id: UUID?, of worktree: URL) async throws {
        try await inner.setGroupID(id, of: worktree)
    }

    func renameMarkerBranch(_ old: String, to branch: String, of worktree: URL) async throws {
        try await inner.renameMarkerBranch(old, to: branch, of: worktree)
    }

    func setRequester(paneID: String, sessionID: String, of worktree: URL) async throws {
        try await inner.setRequester(paneID: paneID, sessionID: sessionID, of: worktree)
    }

    func linkRootFiles(
        _ root: URL,
        into folder: URL,
        leaving: [URL],
        preferences: ProjectPreferences
    ) async throws -> [FailedCopy] {
        try await inner.linkRootFiles(root, into: folder, leaving: leaving, preferences: preferences)
    }

    func provideRootFiles(
        _ root: URL,
        into folder: URL,
        leaving: [URL],
        preferences: ProjectPreferences
    ) async -> [FailedCopy] {
        await inner.provideRootFiles(root, into: folder, leaving: leaving, preferences: preferences)
    }

    func unlinkRootFiles(_ root: URL, in folder: URL) async throws {
        try await inner.unlinkRootFiles(root, in: folder)
    }

    func refusedRootCopies(of root: URL, projects: [URL], settings: ProjectWorkspaceSettings) async -> [String] {
        await inner.refusedRootCopies(of: root, projects: projects, settings: settings)
    }

    func rootLinks(among paths: [String], in folder: URL, root: URL) async -> Set<String> {
        await inner.rootLinks(among: paths, in: folder, root: root)
    }

    func groupFolderEntries(_ folder: URL, root: URL) async throws -> [String] {
        try await inner.groupFolderEntries(folder, root: root)
    }

    func unchangedRootCopies(in folder: URL) async -> [String] {
        await inner.unchangedRootCopies(in: folder)
    }

    func removeGroupFolderIfEmpty(_ folder: URL) async throws -> Bool {
        try await inner.removeGroupFolderIfEmpty(folder)
    }

    func groupCopyProjects(in folder: URL) async -> [URL] {
        await inner.groupCopyProjects(in: folder)
    }

    func removeGroupCopyFolderIfOnlyLinks(_ folder: URL) async throws -> Bool {
        try await inner.removeGroupCopyFolderIfOnlyLinks(folder)
    }

    func assignPorts(to worktrees: [URL], in project: URL, layout: WorktreeLayout) async -> [URL: PortBlock] {
        await inner.assignPorts(to: worktrees, in: project, layout: layout)
    }
}
