import DrakkarCore
import DrakkarModel
import Foundation

/// `WorktreeManager` on `git worktree`: the machine's host makes the worktrees, gives out their ports, writes their
/// markers (``WorkspaceMaker``) and runs their setup and teardown (``WorkspaceScripts``); removal runs here.
package struct GitWorktreeManager: WorktreeManager {
    let git: any GitClient
    /// Reads the files of the projects' workspace settings on their machine.
    let workspaceSettings: any WorkspaceSettingsStore
    /// Makes the workspaces on their machine: worktrees, names, ports and markers.
    let maker: any WorkspaceMaker
    /// Runs the workspaces' setup and teardown on their machine.
    let scripts: any WorkspaceScripts
    let home: URL
    let trash: WorktreeTrash
    /// The teardowns Delete readied, kept where the repository cannot write: the purge runs only these.
    let teardowns: TrashTeardownLedger
    /// The agents whose files workspaces sync and whose copy folders git leaves out.
    let agents: AgentRegistry

    /// Creates a manager.
    /// - Parameters:
    ///   - git: Client for the git commands.
    ///   - workspaceSettings: Reads the files of the projects' workspace settings.
    ///   - maker: Makes the workspaces on their machine.
    ///   - scripts: Runs the workspaces' setup and teardown on their machine.
    ///   - home: The user's home folder, for a Location setting starting with `~/`.
    ///   - trash: Moves deleted worktrees aside for Undo.
    ///   - teardowns: Keeps the teardowns Delete readied for the purge, in Drakkar's data folder.
    ///   - agents: The agents whose files workspaces sync and whose copy folders git leaves out.
    package init(
        git: any GitClient,
        workspaceSettings: any WorkspaceSettingsStore,
        maker: any WorkspaceMaker,
        scripts: any WorkspaceScripts,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        trash: WorktreeTrash = WorktreeTrash(),
        teardowns: TrashTeardownLedger = TrashTeardownLedger(file: nil),
        agents: AgentRegistry = AgentAdapters.registry
    ) {
        self.agents = agents
        self.trash = trash
        self.teardowns = teardowns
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
        try await excludeWorkspaceFolders(of: project, layout: layout)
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
            // Nothing is run with settings nobody could read.
            created.failedCopies.append(FailedCopy(path: WorkspaceConfig.relativePath, reason: Self.reason(error)))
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

    /// Runs a teardown Delete readied, in `folder`: the trashed worktree at the purge, or the worktree
    /// itself right before it is erased instead.
    ///
    /// - Parameters:
    ///   - teardown: The command and its environment.
    ///   - folder: Where it runs.
    ///   - limit: How long it may run before it is stopped with its process group; `nil` for no limit.
    /// - Returns: How it ended and its run as the workspace run log keeps it.
    func runTeardown(_ teardown: TrashedWorktree.Teardown, in folder: URL, limit: Duration? = nil) async -> (
        outcome: SetupOutcome, run: WorkspaceCommandRun
    ) {
        do {
            let ran = try await scripts.runReadied(teardown, in: folder, limit: limit)
            return (ran.outcome, ran.run)
        } catch {
            let outcome = SetupOutcome.couldNotStart(reason: Self.reason(error))
            return (outcome, WorkspaceCommandRun(outcome, command: teardown.command, started: Date(), duration: .zero))
        }
    }

    // MARK: - List and remove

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

    package func remove(
        plan steps: [RemovalStep],
        in project: URL,
        preferences: ProjectPreferences,
        trash request: TrashRequest?,
        projects: [String]?
    ) async -> RemovalResult {
        var result = RemovalResult()
        var session = await trashSession(for: steps, in: project, request: request)
        let context = RemovalContext(project: project, preferences: preferences, projects: projects)
        for (index, step) in steps.enumerated() {
            let tornDown = result.steps.contains { if case .teardown(.finished) = $0.outcome { true } else { false } }
            let done = await run(step, in: context, tornDown: tornDown, session: &session)
            // A teardown readied for the trash that ran because the folder was erased instead.
            result.steps += session?.ranTeardowns ?? []
            session?.ranTeardowns = []
            result.steps.append(done)
            if done.failed, !step.continuesOnFailure {
                result.skipped = Array(steps[(index + 1)...])
                break
            }
        }
        result.trashed = session?.trashed ?? []
        return result
    }

    /// Runs one step; `tornDown` tells that the teardown already ran in this removal.
    private func run(
        _ step: RemovalStep,
        in context: RemovalContext,
        tornDown: Bool,
        session: inout TrashSession?
    ) async -> RemovalStepResult {
        let project = context.project
        let outcome: RemovalStepResult.Outcome
        do {
            switch step {
            case .deleteBranch(let branch, _) where session?.deferredBranches.contains(branch) == true:
                // The branch goes with the purge, so Undo finds the worktree's branch where it was.
                outcome = .done
            case .teardown(let worktree):
                return await teardownStep(worktree, in: context, session: &session)
            case .unlock(let worktree):
                try await git.unlockWorktree(at: worktree, in: project)
                outcome = .done
            case .remove(let worktree, let force, let confirmed):
                outcome = try await remove(
                    PlannedRemoval(worktree: worktree, force: force, confirmed: confirmed),
                    in: project,
                    tornDown: tornDown,
                    session: &session
                )
            case .dropStaleEntry(let worktree):
                try await dropEntry(of: worktree, in: project)
                outcome = .done
            case .deleteBranch(let branch, let force):
                try await git.deleteBranch(branch, force: force, in: project)
                outcome = .done
            case .keepBranch(_, let uniqueCommits):
                outcome = .keptBranch(uniqueCommits: uniqueCommits)
            }
        } catch {
            outcome = .failed(reason: Self.reason(error))
        }
        return RemovalStepResult(step: step, outcome: outcome)
    }

    /// Readies the project's teardown for a worktree going to the trash, or runs it now when the worktree
    /// is erased instead.
    ///
    /// Readying does at Delete everything but the run: the approval, the main checkout's `.drakkar/workspace/`
    /// in the worktree (the workspace's own moved aside) and the variables. What stops the teardown then
    /// is reported now, and nothing runs at the purge.
    private func teardownStep(
        _ worktree: URL,
        in context: RemovalContext,
        session: inout TrashSession?
    ) async -> RemovalStepResult {
        let step = RemovalStep.teardown(worktree)
        let request = ScriptRequest(
            script: .teardown,
            workspace: worktree,
            project: context.project,
            preferences: context.preferences,
            variables: .marker(projects: context.projects)
        )
        guard let name = session.map({ $0.request.workspaceName ?? worktree.lastPathComponent }) else {
            do {
                guard let ran = try await scripts.run(request, started: { _ in }) else {
                    return RemovalStepResult(step: step, outcome: .done)
                }
                return RemovalStepResult(
                    step: step,
                    outcome: .teardown(ran.outcome),
                    setAside: ran.setAside,
                    run: ran.run
                )
            } catch {
                return RemovalStepResult(step: step, outcome: .failed(reason: Self.reason(error)))
            }
        }
        let readied: ReadiedTeardown
        do {
            readied = try await scripts.readyTeardown(request, workspaceName: name)
        } catch {
            return RemovalStepResult(step: step, outcome: .failed(reason: Self.reason(error)))
        }
        switch readied {
        case .none:
            return RemovalStepResult(step: step, outcome: .done)
        case .refused(let ran):
            return RemovalStepResult(step: step, outcome: .teardown(ran.outcome), setAside: ran.setAside, run: ran.run)
        case .readied(let teardown, let setAside):
            session?.teardowns[GitWorktreeInventory.canonical(worktree)] = teardown
            return RemovalStepResult(step: step, outcome: .teardownAtPurge, setAside: setAside)
        }
    }

    /// Moves a worktree into the trash, or removes it with git when it cannot go there.
    ///
    /// Re-checked right before, after the plan: an agent or a teardown may have changed files since the
    /// user confirmed, and only the `confirmed` ones may go. A folder erased instead of trashed runs the
    /// teardown readied for it first and is checked again after it. The `.drakkar/workspace/` Drakkar copied for
    /// the teardown is its own change; the `.drakkar.kept/` it moved aside, which git does not see, goes
    /// to the trash, so it stops only an erase for good.
    private func remove(
        _ step: PlannedRemoval,
        in project: URL,
        tornDown: Bool,
        session: inout TrashSession?
    ) async throws -> RemovalStepResult.Outcome {
        let worktree = step.worktree
        var unconfirmed = try await unconfirmedChanges(of: step)
        let refusal = { (path: String, tornDown: Bool) in
            let ran = tornDown ? "; teardown already ran" : ""
            return RemovalStepResult.Outcome.failed(
                reason: "\(path) in \(worktree.lastPathComponent) changed after the check, so it stays\(ran)"
            )
        }
        if let first = unconfirmed.first(where: { !DrakkarFolder.isSetAside($0) }) {
            return refusal(first, tornDown)
        }
        // A rename that fails, such as across volumes, erases the folder as before: no Undo.
        if var current = session, moveToTrash(worktree, session: &current) {
            session = current
            return .done
        }
        if let first = unconfirmed.first ?? Self.setAsideFolder(in: worktree) {
            return refusal(first, tornDown)
        }
        if let teardown = session?.teardowns.removeValue(forKey: GitWorktreeInventory.canonical(worktree)) {
            let ran = await runTeardown(teardown, in: worktree)
            session?.ranTeardowns.append(
                RemovalStepResult(step: .teardown(worktree), outcome: .teardown(ran.outcome), run: ran.run)
            )
            // Re-check after await: the teardown, or an agent meanwhile, may have left files.
            unconfirmed = try await unconfirmedChanges(of: step)
            if let first = unconfirmed.first ?? Self.setAsideFolder(in: worktree) {
                return refusal(first, true)
            }
        }
        try await git.removeWorktree(at: worktree, force: step.force, in: project)
        return .done
    }

    /// The changed and untracked files of the worktree the user did not confirm, leaving out the
    /// `.drakkar/workspace/` Drakkar copied there.
    private func unconfirmedChanges(of step: PlannedRemoval) async throws -> [String] {
        let worktree = step.worktree
        var unconfirmed = try await git.status(in: worktree).changes.map(\.path).filter { !step.confirmed.contains($0) }
        if unconfirmed.contains(where: DrakkarFolder.contains), try await scripts.holdsCopiedDrakkarFolder(worktree) {
            unconfirmed.removeAll(where: DrakkarFolder.contains)
        }
        return unconfirmed
    }

    /// Drops the gitdir entry whose `gitdir` file names `worktree`.
    private func dropEntry(of worktree: URL, in project: URL) async throws {
        let commonDir = try await git.commonDir(in: project)
        let entries = commonDir.appending(path: "worktrees", directoryHint: .isDirectory)
        let ids = (try? FileManager.default.contentsOfDirectory(atPath: entries.path(percentEncoded: false))) ?? []
        let target = Self.pathKey(worktree)
        let id = ids.first { id in
            let gitdir = entries.appending(path: id, directoryHint: .isDirectory)
            return WorktreeAdmin.worktreeDotGit(gitdir: gitdir).map { Self.pathKey($0.deletingLastPathComponent()) }
                == target
        }
        guard let id else {
            throw WorktreeAdminError.entryNotFound(id: worktree.lastPathComponent)
        }
        try WorktreeAdmin().dropEntry(id: id, commonDir: commonDir)
    }

    // MARK: - Helpers

    /// The first folder a teardown moved aside in `worktree`, `nil` when there is none.
    static func setAsideFolder(in worktree: URL) -> String? {
        // A folder that cannot be listed cannot be erased either: git fails on it the same way.
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: worktree.path(percentEncoded: false))) ?? []
        return entries.sorted().first(where: DrakkarFolder.isSetAside)
    }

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

    func gitCall<T>(_ body: () async throws -> T) async throws -> T {
        do {
            return try await body()
        } catch let error as GitError {
            throw WorktreeError.git(error)
        }
    }

    /// Returns the text a removal notice shows for a failed step.
    static func reason(_ error: any Error) -> String {
        switch error {
        case GitError.commandFailed(_, _, let message, _):
            message
        case GitError.gitNotFound:
            "git is not installed"
        case let error as WorktreeAdminError:
            String(describing: error)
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
