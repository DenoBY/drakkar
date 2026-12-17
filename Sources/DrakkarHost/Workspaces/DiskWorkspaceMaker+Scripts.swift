import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

/// What a command needs of a workspace's `.drakkar/workspace/` before it runs.
enum DrakkarFolderUse {
    /// Setup: a change made there stays, and the command does not run.
    case setup
    /// Teardown before the folder goes: a change made there is moved aside into `.drakkar.kept/`, which goes to the
    /// trash with the folder, and the approved scripts run.
    case teardown
}

/// Where a setup or teardown command runs.
struct CommandPlace {
    let workspace: URL
    /// Root of the main checkout, whose `.drakkar/workspace/` the command runs with.
    let project: URL
    let use: DrakkarFolderUse
}

/// What a setup or teardown command found before it could start.
struct ReadyCommand {
    /// Why it must not run, `nil` when it may.
    var refusal: SetupOutcome?
    /// The fingerprints of the `.drakkar/workspace/` it may run with, when it is the repository's approved command.
    var approvedFiles: [String: String]?
    /// Where the workspace's own `.drakkar/workspace/` went, if it was moved aside.
    var setAside: SetAsideScripts?
}

extension DiskWorkspaceMaker: WorkspaceScripts {
    package func run(_ request: ScriptRequest, started: @escaping @Sendable (String) -> Void) async -> RanScript? {
        let settings = await settings(of: request.project, preferences: request.preferences)
        let command: String? =
            switch request.script {
            case .setup: settings.setup
            case .fullSetup: settings.fullSetup
            case .teardown: settings.teardown
            }
        guard let command else { return nil }
        // A full setup takes `.setup` too: a changed `.drakkar/workspace/` of the workspace stays, and it does not run.
        let place = CommandPlace(
            workspace: request.workspace,
            project: request.project,
            use: request.script == .teardown ? .teardown : .setup
        )
        let environment = await variables(request.variables, of: request.workspace)
        let begin = Date()
        let clock = ContinuousClock()
        let start = clock.now
        let ready = await ready(command, settings: settings, preferences: request.preferences, in: place)
        let outcome: SetupOutcome
        if let refusal = ready.refusal {
            outcome = refusal
        } else {
            started(command)
            outcome = await launch(command, in: place.workspace, environment: environment)
        }
        return RanScript(
            outcome: outcome,
            run: WorkspaceCommandRun(outcome, command: command, started: begin, duration: clock.now - start),
            setAside: ready.setAside
        )
    }

    package func readyTeardown(_ request: ScriptRequest, workspaceName: String) async -> ReadiedTeardown {
        let settings = await settings(of: request.project, preferences: request.preferences)
        guard let command = settings.teardown else { return .none }
        let place = CommandPlace(workspace: request.workspace, project: request.project, use: .teardown)
        let environment = await variables(request.variables, of: request.workspace)
        let ready = await ready(command, settings: settings, preferences: request.preferences, in: place)
        if let refusal = ready.refusal {
            let run = WorkspaceCommandRun(refusal, command: command, started: Date(), duration: .zero)
            return .refused(RanScript(outcome: refusal, run: run, setAside: ready.setAside))
        }
        let teardown = TrashedWorktree.Teardown(
            command: command,
            environment: environment,
            approvedFiles: ready.approvedFiles,
            workspace: workspaceName
        )
        return .readied(teardown, setAside: ready.setAside)
    }

    package func runReadied(_ teardown: TrashedWorktree.Teardown, in folder: URL, limit: Duration?) async -> RanScript {
        let begin = Date()
        let clock = ContinuousClock()
        let start = clock.now
        let outcome: SetupOutcome
        if let approved = teardown.approvedFiles, ScriptsFolder.fingerprints(in: folder) != approved {
            let reason = "\(DrakkarFolder.workspacePath)/ is not the approved version (it changed since Delete)."
            outcome = .couldNotStart(reason: reason)
        } else {
            outcome = await launch(teardown.command, in: folder, environment: teardown.environment, limit: limit)
        }
        let run = WorkspaceCommandRun(outcome, command: teardown.command, started: begin, duration: clock.now - start)
        return RanScript(outcome: outcome, run: run)
    }

    package func holdsCopiedDrakkarFolder(_ workspace: URL) async throws -> Bool {
        let record = try await copiedFolderRecord(of: workspace)
        guard let copied = WorktreeMarkers.copiedFolder(at: record, log: platform.log) else { return false }
        return ScriptsFolder.contents(in: workspace) == copied
    }

    package func removeCopiedDrakkarFolder(in folder: URL) async throws {
        guard let notes = WorkspaceNotes.folder(of: folder) else { return }
        let record = notes.appending(path: WorktreeMarkers.copiedFolderFile)
        guard let copied = WorktreeMarkers.copiedFolder(at: record, log: platform.log),
            ScriptsFolder.contents(in: folder) == copied
        else { return }
        let manager = FileManager.default
        let entry = ScriptsFolder.entry(in: folder)
        var info = stat()
        if lstat(entry.path(percentEncoded: false), &info) == 0 { try manager.removeItem(at: entry) }
        let holder = folder.appending(path: DrakkarFolder.name)
        guard let entries = try? manager.contentsOfDirectory(atPath: holder.path(percentEncoded: false)),
            entries.allSatisfy({ $0 == ".DS_Store" })
        else { return }
        try manager.removeItem(at: holder)
    }

    // MARK: - Running

    /// The variables a command gets in `worktree`.
    ///
    /// A project of a workspace of several repositories is named after its project, so its name and its blocks come
    /// from its marker, never counted again.
    private func variables(_ variables: ScriptVariables, of worktree: URL) async -> [String: String] {
        switch variables {
        case .given(let name, let ports, let groupPorts, let projects):
            return Self.variables(name: name, ports: ports, groupPorts: groupPorts, projects: projects)
        case .marker(let projects):
            let marker: DrakkarWorktreeMarker?
            do {
                marker = WorktreeMarkers.read(
                    at: try await git.gitPath(DrakkarWorktreeMarker.fileName, in: worktree),
                    log: platform.log
                )
            } catch {
                platform.log.error("Reading a marker for the environment failed", error: error)
                marker = nil
            }
            guard let marker else {
                return WorkspaceEnvironment.variables(for: worktree)
                    .merging(WorkspaceEnvironment.variables(projects: projects)) { _, names in names }
            }
            return Self.variables(
                name: marker.name,
                ports: marker.ports,
                groupPorts: marker.groupPorts,
                projects: projects
            )
        }
    }

    private static func variables(
        name: String,
        ports: PortBlock?,
        groupPorts: PortBlock?,
        projects: [String]?
    ) -> [String: String] {
        WorkspaceEnvironment.variables(name: name)
            .merging(WorkspaceEnvironment.variables(ports: ports)) { _, port in port }
            .merging(WorkspaceEnvironment.variables(groupPorts: groupPorts)) { _, port in port }
            .merging(WorkspaceEnvironment.variables(projects: projects)) { _, names in names }
    }

    /// Checks the command's approval and makes the workspace's `.drakkar/workspace/` the main checkout's, as a command
    /// needs before it starts.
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

    /// Makes the workspace's `.drakkar/workspace/` the main checkout's before a command.
    ///
    /// - Returns: Why the command must not run, `nil` when it may, and where the workspace's own
    ///   `.drakkar/workspace/` went if it was moved aside.
    private func prepareScripts(
        approved: WorkspaceCommands?,
        in place: CommandPlace
    ) async -> (refusal: SetupOutcome?, setAside: SetAsideScripts?) {
        switch await copyDrakkarFolder(from: place.project, to: place.workspace, for: place.use) {
        case .done(let setAside):
            guard let approved, ScriptsFolder.fingerprints(in: place.workspace) != approved.files else {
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

    /// Starts the command with the login shell in `folder` and waits for it.
    ///
    /// A cancel ends it with its process group. The engine's stop does too, and waits until it is gone.
    private func launch(
        _ command: String,
        in folder: URL,
        environment: [String: String],
        limit: Duration? = nil
    ) async -> SetupOutcome {
        var request = ProcessRequest(
            executable: platform.shell,
            arguments: ["-l"],
            currentDirectory: folder,
            environment: environment,
            timeout: limit
        )
        // A script file, not `-c`: Foundation would hand the shell `й` decomposed.
        request.script = command
        // Its servers and watchers go with it, not only the shell.
        request.stopsProcessGroup = true
        let runner = platform.processes
        return await scripts.run { [request] stop in
            var request = request
            request.stop = stop
            return await Self.read(request, runner: runner, stop: stop)
        }
    }

    /// Runs `request` and reads it to its end: once `stop` came or the reader was cancelled, the outcome is
    /// `.cancelled`, with what the command printed until then.
    private static func read(
        _ request: ProcessRequest,
        runner: any ProcessRunner,
        stop: ProcessStop
    ) async -> SetupOutcome {
        guard !stop.isStopped, !Task.isCancelled else { return .cancelled(output: "") }
        var (stdout, stderr) = (CommandOutputTail(), CommandOutputTail())
        var status: Int32 = -1
        let printed = { stdout.kept.lossyUTF8 + stderr.kept.lossyUTF8 }
        do {
            for try await event in runner.stream(request) {
                switch event {
                case .stdout(let data): stdout.append(data)
                case .stderr(let data): stderr.append(data)
                case .exited(let exit): status = exit
                }
            }
            // A cancelled stream ends without an error; what it printed so far stays for Show output.
            if stop.isStopped || Task.isCancelled { return .cancelled(output: printed()) }
            return .finished(ProcessResult(status: status, stdout: stdout.kept, stderr: stderr.kept))
        } catch is CancellationError {
            return .cancelled(output: printed())
        } catch {
            return outcome(of: error)
        }
    }

    /// What a run that failed with `error` came to.
    private static func outcome(of error: any Error) -> SetupOutcome {
        switch error {
        case ProcessError.timedOut: .timedOut
        case let ProcessError.launchFailed(_, reason): .couldNotStart(reason: reason)
        case ProcessError.executableNotFound(let executable): .couldNotStart(reason: "\(executable) was not found.")
        default: .couldNotStart(reason: ErrorText.of(error))
        }
    }
}
