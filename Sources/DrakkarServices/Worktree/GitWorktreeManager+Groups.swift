import DrakkarCore
import DrakkarModel
import Foundation
import os

extension GitWorktreeManager {
    private static let groupLog = Logger(subsystem: "dev.drakkar", category: "worktree")

    package func groupLayout(for root: URL, isRepository: Bool, settings: Settings) async throws -> WorktreeLayout {
        try await maker.layout(
            for: root,
            root: settings.worktreesRoot(home: home),
            legacyFolder: settings.inRepositoryWorktreesFolder,
            isRepository: isRepository
        )
    }

    package func nextFreeGroupName(in options: GroupWorkspaceOptions, excluding: Set<String>) async throws -> String {
        try await maker.nextFreeGroupName(in: options, excluding: excluding)
    }

    package func createGroup(
        _ options: GroupWorkspaceOptions,
        progress: (@Sendable (CopyProgress) -> Void)?,
        added report: (@Sendable (URL) -> Void)?
    ) async throws(GroupCreationError) -> CreatedGroup {
        let rootKey = WorktreeGroupPath.key(options.root)
        if options.layout.root != nil,
            options.projects.contains(where: { WorktreeGroupPath.key($0.project) == rootKey })
        {
            // The other projects' worktrees sit in the root's worktree and would show there as untracked folders.
            await excludeProjects(options.allProjects, of: options.root)
        }
        let prepared = try await maker.createGroup(options) { event in
            switch event {
            case .added(let folder): report?(folder)
            case .copied(let copied): progress?(copied)
            }
        }
        return CreatedGroup(prepared)
    }

    package func addGroupProject(
        _ project: GroupProjectOptions,
        to group: WorkspaceGroup,
        place: Int,
        projects: [String]
    ) async throws -> CreatedWorkspace {
        let prepared = try await maker.addGroupProject(project, to: group, place: place)
        return await setUp(
            CreatedWorkspace(prepared),
            in: project.project,
            preferences: project.preferences,
            environment: Self.scriptEnvironment(
                name: group.name,
                ports: prepared.ports,
                groupPorts: prepared.groupPorts,
                projects: projects
            )
        )
    }

    package func setGroupID(_ id: UUID?, of worktree: URL) async throws {
        try await maker.changeMarker(of: worktree, .group(id))
    }

    /// Adds `/<project>/` to the root repository's `info/exclude` for each project on its first level: their
    /// worktrees sit in the root's worktree and would show there as untracked folders.
    private func excludeProjects(_ projects: [URL], of root: URL) async {
        let rootKey = WorktreeGroupPath.key(root)
        do {
            let exclude = try await gitCall { try await git.gitPath("info/exclude", in: root) }
            for project in projects where WorktreeGroupPath.key(project) != rootKey {
                try await workspaceSettings.edit(
                    .folder(project.standardizedFileURL.lastPathComponent),
                    excludeFile: exclude
                )
            }
        } catch {
            // Only costs untracked folders in the root's status; the workspace is still made.
            Self.groupLog.error("Excluding the projects failed: \(String(describing: error), privacy: .private)")
        }
    }
}
