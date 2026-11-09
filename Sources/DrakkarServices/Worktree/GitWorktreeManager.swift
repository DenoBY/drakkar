import DrakkarCore
import DrakkarModel
import Foundation

/// `WorktreeManager` on `git worktree`: the machine's host makes the worktrees, gives out their ports, writes their
/// markers (``WorkspaceMaker``), runs their setup and teardown (``WorkspaceScripts``), removes them and keeps their
/// trash (``WorkspaceRemover``).
package struct GitWorktreeManager: WorktreeManager {
    let git: any GitClient
    /// Reads the files of the projects' workspace settings on their machine.
    let workspaceSettings: any WorkspaceSettingsStore
    /// Makes the workspaces on their machine: worktrees, names, ports and markers.
    let maker: any WorkspaceMaker
    /// Runs the workspaces' setup and teardown on their machine.
    let scripts: any WorkspaceScripts
    /// Removes the workspaces on their machine and keeps its trash.
    let remover: any WorkspaceRemover
    let home: URL
    /// The agents whose copy folders git leaves out.
    let agents: AgentRegistry

    /// Creates a manager.
    /// - Parameters:
    ///   - git: Client for the git commands.
    ///   - workspaceSettings: Reads the files of the projects' workspace settings.
    ///   - maker: Makes the workspaces on their machine.
    ///   - scripts: Runs the workspaces' setup and teardown on their machine.
    ///   - remover: Removes the workspaces on their machine and keeps its trash.
    ///   - home: The user's home folder, for a Location setting starting with `~/`.
    ///   - agents: The agents whose copy folders git leaves out.
    package init(
        git: any GitClient,
        workspaceSettings: any WorkspaceSettingsStore,
        maker: any WorkspaceMaker,
        scripts: any WorkspaceScripts,
        remover: any WorkspaceRemover,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        agents: AgentRegistry = AgentAdapters.registry
    ) {
        self.agents = agents
        self.remover = remover
        self.git = git
        self.workspaceSettings = workspaceSettings
        self.maker = maker
        self.scripts = scripts
        self.home = home
    }

    package func layout(for project: URL, settings: Settings) async throws -> WorktreeLayout {
        try await maker.layout(
            for: project,
            root: settings.worktreesRoot(home: home),
            legacyFolder: settings.inRepositoryWorktreesFolder,
            isRepository: true
        )
    }

    package func nextFreeName(in project: URL, layout: WorktreeLayout, excluding: Set<String>) async throws -> String {
        try await maker.nextFreeName(in: project, layout: layout, excluding: excluding)
    }

    // MARK: - Create

    package func create(
        _ options: WorkspaceOptions,
        in project: URL,
        layout: WorktreeLayout,
        preferences: ProjectPreferences,
        progress: (@Sendable (CopyProgress) -> Void)?
    ) async throws -> CreatedWorkspace {
        try await create(
            options,
            in: project,
            layout: layout,
            preferences: preferences,
            reports: CreationReports(progress: progress)
        )
    }

    package func create(
        _ options: WorkspaceOptions,
        in project: URL,
        layout: WorktreeLayout,
        preferences: ProjectPreferences,
        reports: CreationReports
    ) async throws -> CreatedWorkspace {
        guard try await gitCall({ try await git.hasCommits(in: project) }) else {
            throw WorktreeError.needsFirstCommit
        }
        try await gitCall { try await excludeWorkspaceFolders(of: project, layout: layout) }
        let prepared = try await maker.create(options, in: project, layout: layout, preferences: preferences) { event in
            switch event {
            case .added(let workspace): reports.added?(workspace)
            case .copied(let copied): reports.progress?(copied)
            }
        }
        return await setUp(
            CreatedWorkspace(prepared),
            in: project,
            preferences: preferences,
            variables: .given(name: prepared.workspace.name, ports: prepared.ports, groupPorts: nil, projects: nil),
            setupStarted: reports.setupStarted
        )
    }

    /// Keeps the folders a new workspace of `project` goes to out of its status, as `info/exclude` lines, and the
    /// agents' copy folders too.
    ///
    /// - Throws: `WorktreeError.fileOperationFailed` when the file cannot be read or written.
    private func excludeWorkspaceFolders(of project: URL, layout: WorktreeLayout) async throws {
        if layout.root != nil {
            // A Location inside the repository: its workspaces and copies are not the main checkout's work.
            if let folder = layout.rootFolder(inside: project) {
                try await excludeFromStatus(folder, in: project)
            }
        } else {
            try await excludeFromStatus(layout.legacyFolder, in: project)
        }
        // Best effort: an unreadable info/exclude must not stop a workspace from being made.
        if let exclude = try? await gitCall({ try await git.gitPath("info/exclude", in: project) }) {
            for folder in agents.copyFolders {
                try? await workspaceSettings.edit(.folder(folder), excludeFile: exclude)
            }
        }
    }

    /// Runs the setup command of a workspace that was just made, on its machine.
    ///
    /// Setup sees `variables`. Cancelled once `setupStarted` was called, only the setup stops: it ends as `.cancelled`.
    func setUp(
        _ created: CreatedWorkspace,
        in project: URL,
        preferences: ProjectPreferences,
        variables: ScriptVariables,
        setupStarted: (@Sendable (String) -> Void)? = nil
    ) async -> CreatedWorkspace {
        var created = created
        let request = ScriptRequest(
            script: .setup,
            workspace: created.workspace.path,
            project: project,
            preferences: preferences,
            variables: variables
        )
        do {
            let ran = try await scripts.run(request) { setupStarted?($0) }
            created.setup = ran?.outcome
            created.setupRun = ran?.run
        } catch {
            // The machine was not asked, or did not say how it went: a setup that did not start, which the agent waits
            // for as for a failed one.
            created.setup = .couldNotStart(reason: Self.reason(error))
        }
        return created
    }

    package func renameMarkerBranch(_ old: String, to branch: String, of worktree: URL) async throws {
        try await maker.changeMarker(of: worktree, .branch(from: old, to: branch))
    }

    package func setRequester(paneID: String, sessionID: String, of worktree: URL) async throws {
        try await maker.changeMarker(of: worktree, .requester(paneID: paneID, sessionID: sessionID))
    }

    package func provideRootFiles(
        _ root: URL,
        into folder: URL,
        leaving: [URL],
        preferences: ProjectPreferences
    ) async -> [FailedCopy] {
        await maker.provideRootFiles(root, into: folder, leaving: leaving, preferences: preferences)
    }

    package func assignPorts(to worktrees: [URL], in project: URL, layout: WorktreeLayout) async -> [URL: PortBlock] {
        await maker.assignPorts(to: worktrees, in: project, layout: layout)
    }

    package func setup(
        _ workspace: URL,
        in project: URL,
        preferences: ProjectPreferences,
        projects: [String]?
    ) async -> SetupOutcome? {
        await rerun(.setup, in: workspace, project: project, preferences: preferences, projects: projects)
    }

    package func fullSetup(
        _ workspace: URL,
        in project: URL,
        preferences: ProjectPreferences,
        projects: [String]?
    ) async -> SetupOutcome? {
        await rerun(.fullSetup, in: workspace, project: project, preferences: preferences, projects: projects)
    }

    /// Runs the setup or the full setup of an existing workspace on its machine; `nil` without one.
    private func rerun(
        _ script: WorkspaceScript,
        in workspace: URL,
        project: URL,
        preferences: ProjectPreferences,
        projects: [String]?
    ) async -> SetupOutcome? {
        let request = ScriptRequest(
            script: script,
            workspace: workspace,
            project: project,
            preferences: preferences,
            variables: .marker(projects: projects)
        )
        do {
            return try await scripts.run(request) { _ in }?.outcome
        } catch {
            return .couldNotStart(reason: Self.reason(error))
        }
    }

    // MARK: - List and remove

    package func remove(
        plan steps: [RemovalStep],
        in project: URL,
        preferences: ProjectPreferences,
        trash request: TrashRequest?,
        projects: [String]?
    ) async -> RemovalResult {
        await remover.remove(plan: steps, in: project, preferences: preferences, trash: request, projects: projects)
    }

    package func restore(_ trashed: [TrashedWorktree]) async -> [RestoreFailure] {
        await remover.restore(trashed)
    }

    package func purge(_ trashed: [TrashedWorktree], teardown: TeardownAtPurge) async -> PurgeResult {
        await remover.purge(trashed, teardown: teardown)
    }

    package func trashedWorktrees(settings: Settings, projects: [URL]) async -> [TrashedWorktree] {
        await remover.trashedWorktrees(root: settings.worktreesRoot(home: home), projects: projects)
    }

    package func workspaces(in project: URL) async throws -> [Workspace] {
        let worktrees = try await gitCall { try await git.worktrees(in: project) }
        return worktrees.enumerated().compactMap { index, worktree in
            guard !worktree.isBare, !worktree.isPrunable else { return nil }
            let isMain = index == 0
            let name =
                isMain
                ? (worktree.branch ?? String((worktree.head ?? "HEAD").prefix(7))) : worktree.path.lastPathComponent
            return Workspace(name: name, path: worktree.path, branch: worktree.branch, isMain: isMain)
        }
    }

    // MARK: - Helpers

    /// Adds `/<folder>/` to `info/exclude`: in-repository worktrees would otherwise show up as
    /// untracked files of the main checkout.
    ///
    /// - Throws: `WorktreeError.fileOperationFailed` when the file cannot be read or written.
    private func excludeFromStatus(_ folder: String, in project: URL) async throws {
        let exclude = try await gitCall { try await git.gitPath("info/exclude", in: project) }
        do {
            try await workspaceSettings.edit(.folder(folder), excludeFile: exclude)
        } catch WorkspaceFilesError.readFailed(let path, let reason) {
            throw WorktreeError.fileOperationFailed(path: path, reason: reason)
        } catch WorkspaceFilesError.writeFailed(let path, let reason) {
            throw WorktreeError.fileOperationFailed(path: path, reason: reason)
        }
    }

    /// Runs `body`, its git failure as `WorktreeError.git` and a machine that did not answer as
    /// `WorktreeError.unanswered`, not as git refusing.
    func gitCall<T>(_ body: () async throws -> T) async throws -> T {
        do {
            return try await body()
        } catch let error as GitError {
            throw WorktreeError.git(error)
        } catch let error as any MachineCallFailure {
            throw WorktreeError.unanswered(mayHaveRun: !error.notReached)
        }
    }

    /// Returns the text a removal notice shows for a failed step, and a setup that did not start for why.
    static func reason(_ error: any Error) -> String {
        switch error {
        case GitError.commandFailed(_, _, let message, _):
            message
        case GitError.gitNotFound:
            "git is not installed"
        case let error as WorktreeEntryError:
            String(describing: error)
        case WorktreeError.unanswered(mayHaveRun: false):
            "Not connected to its machine."
        case WorktreeError.unanswered(mayHaveRun: true):
            "Its machine did not say how it went."
        default:
            error.localizedDescription
        }
    }

    /// A path to compare by, for folders that may be gone: symlinks cannot be resolved then, so the
    /// `/private` git prints for `/var` and `/tmp` is dropped instead.
    static func pathKey(_ url: URL) -> String {
        var path = url.standardizedFileURL.path(percentEncoded: false)
        if path.hasPrefix("/private/") {
            path.removeFirst("/private".count)
        }
        return path.hasSuffix("/") ? path : path + "/"
    }
}
