import DrakkarCore
import DrakkarServices
import Foundation
import Synchronization

/// The real manager that lets a test look at Drakkar, or change the disk, before each removal plan runs.
final class RemovalSpy: WorktreeManager {
    let inner: GitWorktreeManager
    /// Called with the repository before its plan runs.
    let beforeRemove = Mutex<(@Sendable (URL) async -> Void)?>(nil)
    /// Called once before the next purge runs.
    let beforePurge = Mutex<(@Sendable () async -> Void)?>(nil)
    /// Called once after the next read of the trash, before it returns.
    let afterTrashRead = Mutex<(@Sendable () async -> Void)?>(nil)

    init(_ inner: GitWorktreeManager) {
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
        try await inner.create(options, in: project, layout: layout, preferences: preferences, reports: reports)
    }

    func setup(_ workspace: URL, in project: URL, preferences: ProjectPreferences) async -> SetupOutcome? {
        await inner.setup(workspace, in: project, preferences: preferences)
    }

    func fullSetup(_ workspace: URL, in project: URL, preferences: ProjectPreferences) async -> SetupOutcome? {
        await inner.fullSetup(workspace, in: project, preferences: preferences)
    }

    func workspaces(in project: URL) async throws -> [Workspace] {
        try await inner.workspaces(in: project)
    }

    func remove(
        plan steps: [RemovalStep],
        in project: URL,
        preferences: ProjectPreferences,
        trash: TrashRequest?
    ) async -> RemovalResult {
        if let hook = beforeRemove.withLock({ $0 }) { await hook(project) }
        return await inner.remove(plan: steps, in: project, preferences: preferences, trash: trash)
    }

    func restore(_ trashed: [TrashedWorktree]) async -> [RestoreFailure] {
        await inner.restore(trashed)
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
        ports: PortBlock?
    ) async throws -> CreatedWorkspace {
        try await inner.addGroupProject(project, to: group, ports: ports)
    }

    func setGroupID(_ id: UUID?, of worktree: URL) async throws {
        try await inner.setGroupID(id, of: worktree)
    }

    func nextFreeLinkName(in members: [LinkedMemberOptions], excluding: Set<String>) async throws -> String {
        try await inner.nextFreeLinkName(in: members, excluding: excluding)
    }

    func createLinked(
        _ options: LinkedWorkspaceOptions,
        progress: (@Sendable (CopyProgress) -> Void)?
    ) async throws(LinkedCreationError) -> CreatedLink {
        try await inner.createLinked(options, progress: progress)
    }

    func createLinked(
        _ options: LinkedWorkspaceOptions,
        progress: (@Sendable (CopyProgress) -> Void)?,
        added: (@Sendable ([Workspace]) -> Void)?
    ) async throws(LinkedCreationError) -> CreatedLink {
        try await inner.createLinked(options, progress: progress, added: added)
    }

    func setLinkID(_ id: UUID?, of worktree: URL) async throws {
        try await inner.setLinkID(id, of: worktree)
    }

    func renameMarkerBranch(_ old: String, to branch: String, of worktree: URL) async throws {
        try await inner.renameMarkerBranch(old, to: branch, of: worktree)
    }

    func setRequester(paneID: String, sessionID: String, of worktree: URL) async throws {
        try await inner.setRequester(paneID: paneID, sessionID: sessionID, of: worktree)
    }

    func assignPorts(to worktrees: [URL], in project: URL, layout: WorktreeLayout) async -> [URL: PortBlock] {
        await inner.assignPorts(to: worktrees, in: project, layout: layout)
    }
}
