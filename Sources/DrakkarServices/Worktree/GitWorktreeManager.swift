import DrakkarCore
import DrakkarModel
import Foundation

/// `WorktreeManager` on `git worktree`: the machine's host makes the worktrees, gives out their ports and writes
/// their markers (``WorkspaceMaker``); setup, teardown and removal run here.
package struct GitWorktreeManager: WorktreeManager {
    let git: any GitClient
    /// Reads the files of the projects' workspace settings on their machine.
    let workspaceSettings: any WorkspaceSettingsStore
    /// Makes the workspaces on their machine: worktrees, names, ports and markers.
    let maker: any WorkspaceMaker
    private let runner: any ProcessRunner
    private let shell: String
    let home: URL
    let markers: WorktreeMarkerStore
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
    ///   - runner: Runner for the setup and teardown commands.
    ///   - shell: Login shell for the setup and teardown commands, so they see the user's `PATH`.
    ///   - home: The user's home folder, for a Location setting starting with `~/`.
    ///   - trash: Moves deleted worktrees aside for Undo.
    ///   - teardowns: Keeps the teardowns Delete readied for the purge, in Drakkar's data folder.
    ///   - agents: The agents whose files workspaces sync and whose copy folders git leaves out.
    package init(
        git: any GitClient,
        workspaceSettings: any WorkspaceSettingsStore,
        maker: any WorkspaceMaker,
        runner: any ProcessRunner,
        shell: String,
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
        self.runner = runner
        self.shell = shell
        self.home = home
        markers = WorktreeMarkerStore(git: git)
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
            environment: Self.scriptEnvironment(name: prepared.workspace.name, ports: prepared.ports),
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

    /// Runs the setup command of a workspace that was just made, unless the caller runs it later.
    ///
    /// Setup sees the name `created` carries and `environment`. Cancelled once `setupStarted` was called, only the
    /// setup stops: it ends as `.cancelled`.
    func setUp(
        _ created: CreatedWorkspace,
        in project: URL,
        preferences: ProjectPreferences,
        environment: [String: String],
        setupStarted: (@Sendable (String) -> Void)? = nil
    ) async -> CreatedWorkspace {
        var created = created
        let settings: ProjectWorkspaceSettings
        do {
            settings = try await self.settings(of: project, preferences: preferences)
        } catch {
            // Nothing is run with settings nobody could read.
            created.failedCopies.append(FailedCopy(path: WorkspaceConfig.relativePath, reason: Self.reason(error)))
            return created
        }
        let ran = await runSetup(
            settings: settings,
            in: created.workspace.path,
            project: project,
            preferences: preferences,
            environment: environment,
            setupStarted: setupStarted
        )
        created.setup = ran?.outcome
        created.setupRun = ran?.run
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

    /// Runs the setup command of `settings` in a workspace that was just made.
    ///
    /// - Returns: How it ended and its run, `nil` when there is no setup command.
    func runSetup(
        settings: ProjectWorkspaceSettings,
        in workspace: URL,
        project: URL,
        preferences: ProjectPreferences,
        environment: [String: String],
        setupStarted: (@Sendable (String) -> Void)? = nil
    ) async -> RanCommand? {
        guard let command = settings.setup else { return nil }
        var place = CommandPlace(workspace: workspace, project: project, use: .setup)
        if let setupStarted { place.starting = { setupStarted(command) } }
        return await run(command, settings: settings, preferences: preferences, in: place, environment: environment)
    }

    package func setup(
        _ workspace: URL,
        in project: URL,
        preferences: ProjectPreferences,
        projects: [String]?
    ) async -> SetupOutcome? {
        await rerun(\.setup, in: workspace, project: project, preferences: preferences, projects: projects)
    }

    package func fullSetup(
        _ workspace: URL,
        in project: URL,
        preferences: ProjectPreferences,
        projects: [String]?
    ) async -> SetupOutcome? {
        await rerun(\.fullSetup, in: workspace, project: project, preferences: preferences, projects: projects)
    }

    /// Runs the setup or the full setup of an existing workspace, as `command` picks it from the project's
    /// settings; `nil` without one.
    private func rerun(
        _ command: KeyPath<ProjectWorkspaceSettings, String?>,
        in workspace: URL,
        project: URL,
        preferences: ProjectPreferences,
        projects: [String]?
    ) async -> SetupOutcome? {
        let settings: ProjectWorkspaceSettings
        do {
            settings = try await self.settings(of: project, preferences: preferences)
        } catch {
            return .couldNotStart(reason: Self.reason(error))
        }
        guard let command = settings[keyPath: command] else {
            return nil
        }
        // Both use `.setup`: a changed `.drakkar/workspace/` of the workspace stays, and the command does not run.
        return await run(
            command,
            settings: settings,
            preferences: preferences,
            in: CommandPlace(workspace: workspace, project: project, use: .setup),
            environment: await scriptEnvironment(of: workspace, projects: projects)
        ).outcome
    }

    // MARK: - Setup and teardown

    /// Runs a setup or teardown command in a workspace, unless it needs an approval it lacks.
    ///
    /// Every command, the repository's and those typed in Drakkar, runs with the main checkout's
    /// `.drakkar/workspace/`: the workspace's branch or its agent may have changed the scripts it calls. One the
    /// user did not type (the repository's, one waiting for Allow, one allowed) runs only when that copy
    /// is exactly what was approved. Uncommitted changes there are never erased for it: setup does not
    /// run then, teardown moves them aside first.
    ///
    /// - Returns: How the command ended, the run as the workspace run log keeps it, and where the
    ///   workspace's own `.drakkar/workspace/` went if it was moved aside.
    private func run(
        _ command: String,
        settings: ProjectWorkspaceSettings,
        preferences: ProjectPreferences,
        in place: CommandPlace,
        environment: [String: String]
    ) async -> RanCommand {
        let started = Date()
        let clock = ContinuousClock()
        let start = clock.now
        let attempt = await attempt(
            command,
            settings: settings,
            preferences: preferences,
            in: place,
            environment: environment
        )
        return RanCommand(
            outcome: attempt.outcome,
            run: WorkspaceCommandRun(attempt.outcome, command: command, started: started, duration: clock.now - start),
            setAside: attempt.setAside
        )
    }

    /// Runs the command as ``run(_:settings:preferences:in:environment:)`` does, untimed.
    private func attempt(
        _ command: String,
        settings: ProjectWorkspaceSettings,
        preferences: ProjectPreferences,
        in place: CommandPlace,
        environment: [String: String]
    ) async -> (outcome: SetupOutcome, setAside: SetAsideScripts?) {
        let ready = await ready(command, settings: settings, preferences: preferences, in: place)
        if let refusal = ready.refusal {
            return (refusal, ready.setAside)
        }
        place.starting?()
        return (await launch(command, in: place.workspace, environment: environment), ready.setAside)
    }

    /// Checks the command's approval and makes the workspace's `.drakkar/workspace/` the main checkout's, as
    /// ``run(_:settings:preferences:in:environment:)`` needs before it starts the command.
    private func ready(
        _ command: String,
        settings: ProjectWorkspaceSettings,
        preferences: ProjectPreferences,
        in place: CommandPlace
    ) async -> ReadyCommand {
        var approved: WorkspaceCommands?
        if let commands = settings.commandSource.approvable {
            if let problem = DrakkarFolder.problem(in: commands.files) {
                return ReadyCommand(refusal: .couldNotStart(reason: problem))
            }
            if let approval = settings.approvalNeeded(for: command, preferences: preferences) {
                return ReadyCommand(refusal: approval)
            }
            approved = commands
        }
        let scripts = await prepareScripts(approved: approved, in: place)
        return ReadyCommand(refusal: scripts.refusal, approvedFiles: approved?.files, setAside: scripts.setAside)
    }

    /// Starts the command with the login shell in `folder` and waits for it.
    private func launch(
        _ command: String,
        in folder: URL,
        environment: [String: String],
        limit: Duration? = nil
    ) async -> SetupOutcome {
        var request = ProcessRequest(
            executable: shell,
            arguments: ["-l"],
            currentDirectory: folder,
            environment: environment,
            timeout: limit
        )
        // A script file, not `-c`: Foundation would hand the shell `й` decomposed.
        request.script = command
        // Its servers and watchers go with it, not only the shell.
        request.stopsProcessGroup = true
        return await Self.outcome(of: request, runner: runner)
    }

    /// Runs a teardown Delete readied, in `folder`: the trashed worktree at the purge, or the worktree
    /// itself right before it is erased instead.
    ///
    /// The repository's approved command runs only while `.drakkar/workspace/` there is still what was approved.
    ///
    /// - Parameters:
    ///   - teardown: The command and its environment.
    ///   - folder: Where it runs.
    ///   - limit: How long it may run before it is stopped with its process group; `nil` for no limit.
    /// - Returns: How it ended and its run as the workspace run log keeps it.
    func runTeardown(_ teardown: TrashedWorktree.Teardown, in folder: URL, limit: Duration? = nil) async -> (
        outcome: SetupOutcome, run: WorkspaceCommandRun
    ) {
        let started = Date()
        let clock = ContinuousClock()
        let start = clock.now
        let outcome: SetupOutcome
        if let approved = teardown.approvedFiles, DrakkarFolder.fingerprints(in: folder) != approved {
            let reason = "\(DrakkarFolder.workspacePath)/ is not the approved version (it changed since Delete)."
            outcome = .couldNotStart(reason: reason)
        } else {
            outcome = await launch(teardown.command, in: folder, environment: teardown.environment, limit: limit)
        }
        let run = WorkspaceCommandRun(outcome, command: teardown.command, started: started, duration: clock.now - start)
        return (outcome, run)
    }

    private static func outcome(of request: ProcessRequest, runner: any ProcessRunner) async -> SetupOutcome {
        var (stdout, stderr) = (CommandOutputTail(), CommandOutputTail())
        var status: Int32 = -1
        do {
            for try await event in runner.stream(request) {
                switch event {
                case .stdout(let data): stdout.append(data)
                case .stderr(let data): stderr.append(data)
                case .exited(let exit): status = exit
                }
            }
            // A cancelled stream ends without an error; what it printed so far stays for Show output.
            try Task.checkCancellation()
            return .finished(ProcessResult(status: status, stdout: stdout.kept, stderr: stderr.kept))
        } catch is CancellationError {
            return .cancelled(output: stdout.kept.lossyUTF8 + stderr.kept.lossyUTF8)
        } catch ProcessError.timedOut {
            return .timedOut
        } catch let ProcessError.launchFailed(_, reason) {
            return .couldNotStart(reason: reason)
        } catch ProcessError.executableNotFound(let executable) {
            return .couldNotStart(reason: "\(executable) was not found.")
        } catch {
            return .couldNotStart(reason: error.localizedDescription)
        }
    }

    /// Makes the workspace's `.drakkar/workspace/` the main checkout's before a command.
    ///
    /// - Parameters:
    ///   - approved: The repository's approved commands, whose fingerprints the copy must match.
    ///   - place: Where the command runs.
    /// - Returns: Why the command must not run, `nil` when it may, and where the workspace's own
    ///   `.drakkar/workspace/` went if it was moved aside.
    private func prepareScripts(
        approved: WorkspaceCommands?,
        in place: CommandPlace
    ) async -> (refusal: SetupOutcome?, setAside: SetAsideScripts?) {
        switch await copyDrakkarFolder(from: place.project, to: place.workspace, for: place.use) {
        case .done(let setAside):
            guard let approved, DrakkarFolder.fingerprints(in: place.workspace) != approved.files else {
                return (nil, setAside)
            }
            let reason =
                "\(DrakkarFolder.workspacePath)/ is not the approved version (the main checkout's changed meanwhile)."
            return (.couldNotStart(reason: reason), setAside)
        case .kept(let path):
            return (.keptChanges(path: path), nil)
        case .failed(let failures):
            let reason = failures.first.map { "\($0.path): \($0.reason)" } ?? ""
            let text = "\(DrakkarFolder.workspacePath)/ is not the main checkout's (\(reason))."
            return (.couldNotStart(reason: text), nil)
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
        let (project, preferences) = (context.project, context.preferences)
        let step = RemovalStep.teardown(worktree)
        let settings: ProjectWorkspaceSettings
        do {
            settings = try await self.settings(of: project, preferences: preferences)
        } catch {
            return RemovalStepResult(step: step, outcome: .failed(reason: Self.reason(error)))
        }
        guard let command = settings.teardown else {
            return RemovalStepResult(step: step, outcome: .done)
        }
        let place = CommandPlace(workspace: worktree, project: project, use: .teardown)
        let environment = await scriptEnvironment(of: worktree, projects: context.projects)
        guard let name = session.map({ $0.request.workspaceName ?? worktree.lastPathComponent }) else {
            let ran = await run(
                command,
                settings: settings,
                preferences: preferences,
                in: place,
                environment: environment
            )
            return RemovalStepResult(step: step, outcome: .teardown(ran.outcome), setAside: ran.setAside, run: ran.run)
        }
        let ready = await ready(command, settings: settings, preferences: preferences, in: place)
        if let refusal = ready.refusal {
            let run = WorkspaceCommandRun(refusal, command: command, started: Date(), duration: .zero)
            return RemovalStepResult(step: step, outcome: .teardown(refusal), setAside: ready.setAside, run: run)
        }
        session?.teardowns[GitWorktreeInventory.canonical(worktree)] = TrashedWorktree.Teardown(
            command: command,
            environment: environment,
            approvedFiles: ready.approvedFiles,
            workspace: name
        )
        return RemovalStepResult(step: step, outcome: .teardownAtPurge, setAside: ready.setAside)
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
        if unconfirmed.contains(where: DrakkarFolder.contains), try await holdsCopiedDrakkarFolder(worktree) {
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

    /// The workspace settings of `project`, its files read on its machine now.
    ///
    /// - Throws: When the machine cannot be asked.
    func settings(of project: URL, preferences: ProjectPreferences) async throws -> ProjectWorkspaceSettings {
        let files = try await workspaceSettings.files(of: project, copyListFiles: agents.copyListFiles)
        return ProjectWorkspaceSettings.read(files, preferences: preferences, agents: agents)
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
