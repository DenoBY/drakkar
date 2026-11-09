import DrakkarCore
import DrakkarModel
import Foundation

/// `WorktreeManager` on `git worktree`.
package struct GitWorktreeManager: WorktreeManager {
    static let namePrefix = WorkspaceEnvironment.namePrefix
    /// Hides the workspace root from Spotlight: agents' copies hold thousands of duplicate files.
    private static let noIndexFileName = ".metadata_never_index"

    let git: any GitClient
    /// Reads the files of the projects' workspace settings on their machine.
    let workspaceSettings: any WorkspaceSettingsStore
    private let runner: any ProcessRunner
    private let shell: String
    let home: URL
    let markers: WorktreeMarkerStore
    let copier: WorkspaceCopier
    let trash: WorktreeTrash
    /// The teardowns Delete readied, kept where the repository cannot write: the purge runs only these.
    let teardowns: TrashTeardownLedger
    /// Shared by every copy of the manager, so creations that run at once add their worktrees in turn.
    let addGate = WorktreeAddGate()
    /// Hands out the workspaces' blocks of ports, inside the add gate.
    let ports: PortLedger
    /// The agents whose files workspaces sync and whose copy folders git leaves out.
    let agents: AgentRegistry

    /// Creates a manager.
    /// - Parameters:
    ///   - git: Client for the git commands.
    ///   - workspaceSettings: Reads the files of the projects' workspace settings.
    ///   - runner: Runner for the setup and teardown commands and the copy listing.
    ///   - shell: Login shell for the setup and teardown commands, so they see the user's `PATH`.
    ///   - home: The user's home folder, for a Location setting starting with `~/`.
    ///   - trash: Moves deleted worktrees aside for Undo.
    ///   - teardowns: Keeps the teardowns Delete readied for the purge, in Drakkar's data folder.
    ///   - ports: Hands out the workspaces' blocks of ports.
    ///   - agents: The agents whose files workspaces sync and whose copy folders git leaves out.
    package init(
        git: any GitClient,
        workspaceSettings: any WorkspaceSettingsStore,
        runner: any ProcessRunner,
        shell: String,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        trash: WorktreeTrash = WorktreeTrash(),
        teardowns: TrashTeardownLedger = TrashTeardownLedger(file: nil),
        ports: PortLedger = PortLedger(),
        agents: AgentRegistry = AgentAdapters.registry
    ) {
        self.agents = agents
        self.trash = trash
        self.teardowns = teardowns
        self.ports = ports
        self.git = git
        self.workspaceSettings = workspaceSettings
        self.runner = runner
        self.shell = shell
        self.home = home
        markers = WorktreeMarkerStore(git: git)
        copier = WorkspaceCopier(git: git, agents: agents)
    }

    package func layout(for project: URL, settings: Settings) async throws -> WorktreeLayout {
        let commonDir = try await gitCall { try await git.commonDir(in: project) }
        // Every project read once counts: its workspaces may lie where no other project looks for blocks.
        await ports.remember([commonDir])
        return WorktreeLayout(
            settings: settings,
            repoName: project.standardizedFileURL.lastPathComponent,
            commonDir: commonDir.resolvingSymlinksInPath(),
            home: home
        )
    }

    package func nextFreeName(in project: URL, layout: WorktreeLayout, excluding: Set<String>) async throws -> String {
        // Not while a worktree is being added: git fails to list one whose files it has not written yet.
        try await addGate.run { try await freeName(in: project, layout: layout, excluding: excluding) }
    }

    /// The first `ws-N` neither used nor in `excluding`, read without the add gate: for callers inside it.
    func freeName(in project: URL, layout: WorktreeLayout, excluding: Set<String>) async throws -> String {
        let used = try await usedNames(in: project, layout: layout).union(excluding)
        var number = 1
        while used.contains("\(Self.namePrefix)\(number)") {
            number += 1
        }
        return "\(Self.namePrefix)\(number)"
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
        // Name, branch and the add in one turn: a creation alongside then sees this one's folder and branch.
        let (workspace, block) = try await addGate.run {
            try await addWorkspace(options, in: project, layout: layout)
        }
        reports.added?(workspace)
        return await prepare(
            workspace,
            ports: block,
            in: project,
            agentFilesBase: options.parent,
            preferences: preferences,
            progress: reports.progress,
            setupStarted: reports.setupStarted
        )
    }

    /// Chooses the name, the branch and the ports and adds the worktree with its marker; nothing is
    /// copied or run.
    private func addWorkspace(
        _ options: WorkspaceOptions,
        in project: URL,
        layout: WorktreeLayout
    ) async throws -> (Workspace, PortBlock?) {
        let name = try await chooseName(options.name, in: project, layout: layout)
        let branch = try await chooseBranch(options.branch, name: name, in: project)
        let path = layout.workspacesFolder(project: project).appending(path: name, directoryHint: .isDirectory)
        if let root = layout.root {
            try Self.prepareRoot(root)
            // A Location inside the repository: its workspaces and copies are not the main checkout's work.
            if let folder = layout.rootFolder(inside: project) {
                try await excludeFromStatus(folder, in: project)
            }
        } else {
            try await excludeFromStatus(layout.legacyFolder, in: project)
        }
        // Best effort: an unreadable info/exclude must not stop a workspace from being made.
        if let exclude = try? await gitCall({ try await git.gitPath("info/exclude", in: project) }) {
            try? await WorkspaceFiles.excludeAgentCopyFolders(of: agents, excludeFile: exclude)
        }
        var marker = Self.marker(
            name: name,
            branch: branch,
            base: options.base,
            project: project,
            parent: options.parent,
            parentBranch: options.parentBranch,
            task: options.task,
            createdBy: options.createdBy
        )
        marker.parentID = await markerID(of: options.parent)
        marker.paneID = options.paneID
        marker.sessionID = options.sessionID
        marker.ports = await allocatePorts(for: [project], layout: layout)
        do {
            try await addWorktree(at: path, project: project, marker: marker)
        } catch {
            // git may refuse after making the worktree, as when a post-checkout hook fails: it goes back too.
            // What can't be taken back stays an ordinary worktree, which the project's next refresh lists.
            if await holdsWorktree(at: path, on: branch, in: project) {
                _ = await rollBack([(project, path)], branch: branch, folder: path)
            }
            throw error
        }
        return (Workspace(name: name, path: path, branch: branch, isMain: false), marker.ports)
    }

    /// Adds the worktree on the marker's new branch from its base and leaves the marker; nothing is
    /// copied or run yet.
    ///
    /// - Throws: `WorktreeError`; when only the marker failed, the worktree is taken back first.
    func addWorktree(at path: URL, project: URL, marker: DrakkarWorktreeMarker) async throws {
        let git = git
        // To its end before a failure takes the worktree back: a host's `worktree add` goes on when the caller
        // is cancelled.
        try await gitCall {
            try await toItsEnd {
                try await git.addWorktree(at: path, newBranch: marker.branch, base: marker.base, in: project)
            }
        }
        try await writeMarker(marker, at: path, project: project)
    }

    /// Returns the marker id of the workspace a new one is made from, so its child finds it by id; `nil`
    /// for the main checkout or a parent without a readable marker, whose children go by path alone.
    func markerID(of parent: URL?) async -> UUID? {
        guard let parent else { return nil }
        // Without the id the child is matched by path, as before markers kept it; not worth failing for.
        return try? await markers.read(in: parent)?.id
    }

    /// Returns the marker of a new workspace of `project`.
    ///
    /// - Parameters:
    ///   - name: The workspace's folder name.
    ///   - branch: Its new branch.
    ///   - base: The ref the branch starts from.
    ///   - project: Root of the main checkout.
    ///   - groupID: The workspace of a folder of several repositories it is a project of, `nil` for none.
    ///   - parent: The workspace it is made from, `nil` for the main checkout.
    ///   - parentBranch: The branch of `parent` at creation.
    ///   - task: What the workspace is made to do.
    ///   - createdBy: Who asked for it.
    /// - Returns: The marker with a new id.
    static func marker(
        name: String,
        branch: String,
        base: String,
        project: URL,
        groupID: UUID? = nil,
        parent: URL? = nil,
        parentBranch: String? = nil,
        task: String? = nil,
        createdBy: WorkspaceCreator = .user
    ) -> DrakkarWorktreeMarker {
        DrakkarWorktreeMarker(
            id: UUID(),
            projectRoot: project.resolvingSymlinksInPath().path(percentEncoded: false),
            name: name,
            branch: branch,
            base: base,
            parent: parent.map { $0.resolvingSymlinksInPath().path(percentEncoded: false) },
            parentBranch: parentBranch,
            groupID: groupID,
            task: task,
            createdBy: createdBy
        )
    }

    package func renameMarkerBranch(_ old: String, to branch: String, of worktree: URL) async throws {
        try await markers.update(in: worktree) { marker in
            if marker.branch == old {
                marker.branch = branch
            }
        }
    }

    package func setRequester(paneID: String, sessionID: String, of worktree: URL) async throws {
        try await markers.update(in: worktree) { marker in
            marker.paneID = paneID
            marker.sessionID = sessionID
        }
    }

    /// Copies the chosen files into a worktree that was just added, gives it its own copy of the synced
    /// files of `agentFilesBase` git ignores (``AgentFileCopies``) and runs the setup command.
    ///
    /// The files git sees of a copied line that waits for the user's Allow are not copied
    /// (``ProjectWorkspaceSettings/markedCopyLines(_:)``).
    ///
    /// The workspace exists by then: failures go into the result, never into a throw. Setup sees the
    /// name `workspace` carries and `ports`, and in a project of a workspace of several repositories
    /// `groupPorts` and `projects`; without `runsSetup` it does not run, for a caller that runs it later.
    /// Cancelled once `setupStarted` was called, only the setup stops: it ends as `.cancelled`.
    func prepare(
        _ workspace: Workspace,
        ports: PortBlock?,
        groupPorts: PortBlock? = nil,
        projects: [String]? = nil,
        in project: URL,
        agentFilesBase: URL? = nil,
        preferences: ProjectPreferences,
        progress: (@Sendable (CopyProgress) -> Void)?,
        runsSetup: Bool = true,
        setupStarted: (@Sendable (String) -> Void)? = nil
    ) async -> CreatedWorkspace {
        var created = CreatedWorkspace(workspace: workspace, ports: ports)
        let settings: ProjectWorkspaceSettings
        do {
            settings = try await self.settings(of: project, preferences: preferences)
        } catch {
            // Nothing is copied or run with settings nobody could read.
            created.failedCopies = [FailedCopy(path: WorkspaceConfig.relativePath, reason: Self.reason(error))]
            return created
        }
        let synced = settings.syncedRoots
        let copy = await copier.copy(
            settings.copy,
            from: project,
            to: workspace.path,
            synced: synced,
            marked: settings.markedCopyLines(preferences.pendingLines),
            progress: progress
        )
        // After the copy, so the files it copies, such as `.claude/settings.local.json`, stay the workspace's own.
        await provideAgentFiles(from: agentFilesBase ?? project, into: workspace.path, roots: synced)
        created.copied = copy.copied
        created.failedCopies = copy.failures
        // A `.drakkar/workspace/` the checkout lacks, such as one kept out of git, comes along; the branch's own
        // stays until a command needs the main checkout's scripts, so the new workspace starts clean.
        let folder = workspace.path.appending(path: DrakkarFolder.workspacePath, directoryHint: .isDirectory)
        if !FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)),
            case .failed(let failures) = await copyDrakkarFolder(from: project, to: workspace.path, for: .setup)
        {
            created.failedCopies += failures
        }
        guard runsSetup else { return created }
        let ran = await runSetup(
            settings: settings,
            in: workspace.path,
            project: project,
            preferences: preferences,
            environment: Self.scriptEnvironment(
                name: workspace.name,
                ports: ports,
                groupPorts: groupPorts,
                projects: projects
            ),
            setupStarted: setupStarted
        )
        created.setup = ran?.outcome
        created.setupRun = ran?.run
        return created
    }

    /// Gives the folder the entries the root's copy list copies, cloned, with their fingerprints noted, the
    /// root's synced files their own copy with a snapshot, as a workspace's are (``AgentFileCopies``), and the
    /// root's `.drakkar/workspace/`: through a link the agent and setup would write into the root itself.
    package func provideRootFiles(
        _ root: URL,
        into folder: URL,
        leaving: [URL],
        preferences: ProjectPreferences
    ) async -> [FailedCopy] {
        let settings: ProjectWorkspaceSettings
        do {
            settings = try await self.settings(of: root, preferences: preferences)
        } catch {
            return [FailedCopy(path: WorkspaceConfig.relativePath, reason: Self.reason(error))]
        }
        var failures: [FailedCopy] = []
        var copies = PlainRootCopies(synced: settings.syncedRoots)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            // A root repository's copy list is its window's: only its agent files come along.
            if PlainWorkspaceNotes.folder(of: root) != nil {
                let entries = try RootFileLinks.linkedNames(root: root, leaving: leaving, agents: agents)
                copies = PlainRootCopies(settings: settings, root: root, entries: entries, agents: agents)
            }
        } catch {
            return [FailedCopy(path: root.path(percentEncoded: false), reason: error.localizedDescription)]
        }
        failures += copies.refused.map { FailedCopy(path: $0, reason: PlainRootCopies.nestedReason) }
        // Only what is not there yet is copied and noted: an entry left from before may hold edits.
        let fresh = copies.copied.filter { name in
            var info = stat()
            return lstat(folder.appending(path: name).path(percentEncoded: false), &info) != 0
        }
        let copied = await copier.copy(
            paths: fresh + copies.copiedInside,
            from: root,
            to: folder,
            progress: nil
        )
        failures += copied.failures
        do {
            try await Self.noteCopies(fresh, in: folder)
        } catch {
            // Unnoted, the copies count as edited: Delete leaves them in the folder.
            failures.append(FailedCopy(path: PlainWorkspaceNotes.name, reason: error.localizedDescription))
        }
        await provideAgentFiles(from: root, into: folder, roots: copies.synced)
        if case .failed(let more) = await copyDrakkarFolder(from: root, to: folder, for: .setup) {
            failures += more
        }
        return failures
    }

    /// Gives `folder` its own copy of the synced files of `base` (``AgentFileCopies``), recorded for the
    /// default agent.
    private func provideAgentFiles(from base: URL, into folder: URL, roots: [String]) async {
        guard let files = agents[.defaultAgent]?.files else { return }
        await AgentFileCopies.provide(from: base, into: folder, roots: roots, files: files, runner: runner)
    }

    @concurrent
    private static func noteCopies(_ names: [String], in folder: URL) async throws {
        try PlainRootCopies.note(names, in: folder)
    }

    /// Gives the worktree of a root that is a repository its agent files and the `.drakkar/workspace/` its checkout
    /// lacks, as
    /// ``prepare(_:ports:groupPorts:projects:in:agentFilesBase:preferences:progress:runsSetup:setupStarted:)``
    /// does, without its copy list.
    func provideOwnRootFiles(_ root: URL, into folder: URL, preferences: ProjectPreferences) async
        -> [FailedCopy]
    {
        let settings: ProjectWorkspaceSettings
        do {
            settings = try await self.settings(of: root, preferences: preferences)
        } catch {
            return [FailedCopy(path: WorkspaceConfig.relativePath, reason: Self.reason(error))]
        }
        await provideAgentFiles(from: root, into: folder, roots: settings.syncedRoots)
        let drakkar = folder.appending(path: DrakkarFolder.workspacePath, directoryHint: .isDirectory)
        guard !FileManager.default.fileExists(atPath: drakkar.path(percentEncoded: false)),
            case .failed(let failures) = await copyDrakkarFolder(from: root, to: folder, for: .setup)
        else { return [] }
        return failures
    }

    /// Runs the setup command of `settings` in a workspace that was just made, as `prepare` does last.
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

    private func chooseName(_ chosen: String?, in project: URL, layout: WorktreeLayout) async throws -> String {
        guard let chosen else {
            return try await freeName(in: project, layout: layout, excluding: [])
        }
        guard !chosen.isEmpty, chosen != ".", chosen != "..", !chosen.contains("/") else {
            throw WorktreeError.fileOperationFailed(path: chosen, reason: "A workspace name is one folder name.")
        }
        guard try await !usedNames(in: project, layout: layout).contains(chosen) else {
            throw WorktreeError.nameTaken(chosen)
        }
        return chosen
    }

    func chooseBranch(_ chosen: String?, name: String, in project: URL) async throws -> String {
        let branch = chosen ?? name
        guard BranchName.isValid(branch) else {
            throw chosen == nil ? WorktreeError.nameTaken(name) : WorktreeError.invalidBranch(branch)
        }
        guard try await !gitCall({ try await git.branchExists(branch, in: project) }) else {
            throw chosen == nil ? WorktreeError.nameTaken(name) : WorktreeError.branchTaken(branch)
        }
        return branch
    }

    /// Creates the workspace root, hidden from Spotlight and Time Machine.
    static func prepareRoot(_ root: URL) throws {
        let fileManager = FileManager.default
        do {
            try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
            let noIndex = root.appending(path: noIndexFileName)
            if !fileManager.fileExists(atPath: noIndex.path(percentEncoded: false)) {
                try Data().write(to: noIndex)
            }
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var url = root
            try url.setResourceValues(values)
        } catch {
            throw WorktreeError.fileOperationFailed(
                path: root.path(percentEncoded: false),
                reason: error.localizedDescription
            )
        }
    }

    /// Leaves Drakkar's marker in the new worktree's gitdir, or takes the worktree back.
    ///
    /// Without the marker a workspace under the root would look like someone else's worktree.
    private func writeMarker(_ marker: DrakkarWorktreeMarker, at path: URL, project: URL) async throws {
        do {
            try await markers.write(marker, in: path)
        } catch {
            // The worktree and its branch were made a moment ago and hold nothing yet; the marker
            // error is the one to report, so a failed cleanup is not.
            try? await git.removeWorktree(at: path, force: .none, in: project)
            try? await git.deleteBranch(marker.branch, force: true, in: project)
            if let error = error as? GitError {
                throw WorktreeError.git(error)
            }
            throw error
        }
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

    /// Returns the names a new `ws-N` must not take: folders in the workspace folders, the subagents'
    /// copies folder, worktrees and local branches.
    func usedNames(in project: URL, layout: WorktreeLayout) async throws -> Set<String> {
        var used = Set<String>()
        var folders = [project.appending(path: layout.legacyFolder, directoryHint: .isDirectory)]
        if layout.root != nil {
            // Subagents' copies live in `<root>/<repo key>/agents` even before the folder exists.
            used.insert(WorktreeLocation.agentsFolder)
            folders.append(layout.workspacesFolder(project: project))
            // A new workspace would take the copies an earlier one of the name left in its agents' folder.
            used.formUnion(Self.agentsFoldersWithCopies(in: layout.workspacesFolder(project: project)))
        }
        for folder in folders {
            if let entries = try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)) {
                used.formUnion(entries)
            }
        }
        let worktrees = try await gitCall { try await git.worktrees(in: project) }
        used.formUnion(worktrees.dropFirst().map(\.path.lastPathComponent))
        let refs = try await gitCall { try await git.refs(in: project) }
        for ref in refs where ref.kind == .local {
            used.insert(ref.name)
            // Older versions named the branch of `ws-3` `worktree-ws-3`.
            if ref.name.hasPrefix(Settings.legacyBranchPrefix) {
                used.insert(String(ref.name.dropFirst(Settings.legacyBranchPrefix.count)))
            }
        }
        return used
    }

    /// The names of the folders under `<workspaces>/agents` that hold anything but Finder's files.
    private static func agentsFoldersWithCopies(in workspaces: URL) -> [String] {
        let agents = workspaces.appending(path: WorktreeLocation.agentsFolder, directoryHint: .isDirectory)
        let files = FileManager.default
        let names = (try? files.contentsOfDirectory(atPath: agents.path(percentEncoded: false))) ?? []
        return names.filter { name in
            let folder = agents.appending(path: name).path(percentEncoded: false)
            let entries = try? files.contentsOfDirectory(atPath: folder)
            return entries?.contains { $0 != ".DS_Store" } ?? false
        }
    }

    /// Adds `/<folder>/` to `info/exclude`: in-repository worktrees would otherwise show up as
    /// untracked files of the main checkout.
    ///
    /// - Throws: `WorktreeError.fileOperationFailed` when the file cannot be read or written.
    private func excludeFromStatus(_ folder: String, in project: URL) async throws {
        let exclude = try await gitCall { try await git.gitPath("info/exclude", in: project) }
        do {
            try await WorkspaceFiles.excludeFolder(folder, excludeFile: exclude)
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
