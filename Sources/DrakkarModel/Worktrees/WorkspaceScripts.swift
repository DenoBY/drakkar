#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// How a setup or teardown command ended.
package enum SetupOutcome: Sendable, Hashable, Codable {
    /// The command ran; its status may still be non-zero.
    case finished(ProcessResult)
    /// The task was cancelled and the command was stopped with its process group.
    ///
    /// `output` is what it printed until then, stdout then stderr.
    case cancelled(output: String = "")
    /// The command ran longer than it may and was stopped with its process group.
    case timedOut
    /// The shell could not be started.
    case couldNotStart(reason: String)
    /// A file of the workspace's `.drakkar/workspace/` was changed there and is not committed: the command would
    /// need the main checkout's over it, so it did not run and the file stays.
    case keptChanges(path: String)
    /// The command runs only once approved, such as one from the repository's `.drakkar/workspace/workspace.json`,
    /// and the user has not approved it; it did not run.
    ///
    /// Approving means adding `commands` to `ProjectPreferences.approvedCommands`.
    case needsApproval(command: String, commands: WorkspaceCommands, origin: SetupOrigin = .repository)

    /// True when the command ran and succeeded.
    package var succeeded: Bool {
        if case .finished(let result) = self {
            return result.succeeded
        }
        return false
    }
}

extension ProjectWorkspaceSettings {
    /// Returns `needsApproval` when `command` runs only once approved and the user has not approved it.
    ///
    /// - Returns: `nil` when the command may run.
    package func approvalNeeded(for command: String, preferences: ProjectPreferences) -> SetupOutcome? {
        guard let commands = commandSource.approvable, !preferences.approvedCommands.contains(commands) else {
            return nil
        }
        return .needsApproval(command: command, commands: commands, origin: commandSource.origin)
    }
}

/// A workspace's own `.drakkar/workspace/` that a teardown moved aside so the main checkout's scripts could run.
package struct SetAsideScripts: Sendable, Hashable, Codable {
    /// The first changed file, by path from the workspace root, such as `.drakkar/workspace/teardown.sh`.
    package var file: String
    /// Where the folder went, such as `.drakkar.kept`.
    package var folder: String

    package init(file: String, folder: String) {
        self.file = file
        self.folder = folder
    }
}

extension WorkspaceCommandRun {
    /// The run a setup or teardown came to.
    ///
    /// - Parameters:
    ///   - outcome: How the command ended.
    ///   - command: The command, as it was to run.
    ///   - started: When it started.
    ///   - duration: How long it took; kept only for a command that ran.
    package init(_ outcome: SetupOutcome, command: String, started: Date, duration: Duration) {
        let seconds = Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
        switch outcome {
        case .finished(let result):
            let output = [result.stdoutText, result.stderrText]
                .map { $0.trimming(.newlines) }
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
            self.init(
                command: command,
                started: started,
                duration: seconds,
                result: result.succeeded ? .succeeded : .failed(status: result.status),
                output: output
            )
        // Stopped before it ended either way: "Did not finish".
        case .cancelled(let output):
            let output = output.trimming(.newlines)
            self.init(command: command, started: started, duration: seconds, result: .cancelled, output: output)
        case .timedOut:
            self.init(command: command, started: started, duration: seconds, result: .cancelled, output: "")
        case .couldNotStart(let reason):
            self.init(
                command: command,
                started: started,
                duration: nil,
                result: .couldNotStart(reason: reason),
                output: ""
            )
        case .keptChanges(let path):
            self.init(command: command, started: started, duration: nil, result: .keptChanges(path: path), output: "")
        case .needsApproval(let waiting, _, _):
            self.init(command: waiting, started: started, duration: nil, result: .notApproved, output: "")
        }
    }
}

/// A command of a workspace's settings that runs in it.
package enum WorkspaceScript: String, Sendable, Hashable, Codable {
    case setup
    case fullSetup
    case teardown
}

/// The variables a setup or teardown gets, as the workspace's panes do.
package enum ScriptVariables: Sendable, Hashable, Codable {
    /// Those of a workspace just made: its name and its block of ports; in a project of a workspace of several
    /// repositories, also where the workspace's block starts and its projects.
    case given(name: String, ports: PortBlock?, groupPorts: PortBlock?, projects: [String]?)
    /// Those the worktree's marker keeps, as they were given at creation, with `$DRAKKAR_PROJECTS` of a workspace of
    /// several repositories as its record names them now, `nil` for any other workspace.
    case marker(projects: [String]?)
}

/// A setup, full setup or teardown to run in a workspace on its machine.
package struct ScriptRequest: Sendable, Hashable, Codable {
    /// Names the run, so the caller can stop it.
    package var id: UUID
    package var script: WorkspaceScript
    /// The workspace, or a project's worktree in a workspace of several repositories.
    package var workspace: URL
    /// Root of the main checkout, whose settings and `.drakkar/workspace/` the command runs with.
    package var project: URL
    /// The project's own commands and approvals.
    package var preferences: ProjectPreferences
    package var variables: ScriptVariables

    package init(
        id: UUID = UUID(),
        script: WorkspaceScript,
        workspace: URL,
        project: URL,
        preferences: ProjectPreferences,
        variables: ScriptVariables
    ) {
        self.id = id
        self.script = script
        self.workspace = workspace
        self.project = project
        self.preferences = preferences
        self.variables = variables
    }
}

/// A setup or teardown that was to run: how it ended, the run the workspace run log keeps, and where the
/// workspace's own `.drakkar/workspace/` went if it was moved aside first.
package struct RanScript: Sendable, Hashable, Codable {
    package var outcome: SetupOutcome
    package var run: WorkspaceCommandRun
    package var setAside: SetAsideScripts?

    package init(outcome: SetupOutcome, run: WorkspaceCommandRun, setAside: SetAsideScripts? = nil) {
        self.outcome = outcome
        self.run = run
        self.setAside = setAside
    }
}

/// What readying a workspace's teardown for the purge of its trashed folder came to.
package enum ReadiedTeardown: Sendable, Hashable, Codable {
    /// The project has no teardown.
    case none
    /// What would stop the teardown then stops it now, so nothing runs at the purge.
    case refused(RanScript)
    /// The teardown waits for the purge; the workspace's own `.drakkar/workspace/` went where `setAside` says, if
    /// anywhere.
    case readied(TrashedWorktree.Teardown, setAside: SetAsideScripts?)
}

/// Runs the setup and teardown of workspaces on their machine.
///
/// Every command, the repository's and those typed in Drakkar, runs with the main checkout's `.drakkar/workspace/`:
/// the workspace's branch or its agent may have changed the scripts it calls. One the user did not type runs only
/// when that copy is exactly what was approved. Uncommitted changes there are never erased for it: setup does not
/// run then, teardown moves them aside first.
package protocol WorkspaceScripts: Sendable {
    /// Runs a setup, full setup or teardown in a workspace, unless it needs an approval it lacks.
    ///
    /// Cancelling the calling task stops the command with its whole process group: it ends `.cancelled`, with what
    /// it printed until then.
    ///
    /// - Parameters:
    ///   - request: The command, where it runs and with what.
    ///   - started: Told the command right before it starts, once nothing keeps it from running.
    /// - Returns: How it ended and its run; `nil` when the project has no such command.
    /// - Throws: When the machine cannot be asked.
    func run(_ request: ScriptRequest, started: @escaping @Sendable (String) -> Void) async throws -> RanScript?

    /// Does at Delete everything a teardown needs but the run, for a worktree going to the trash: the approval,
    /// the main checkout's `.drakkar/workspace/` in the worktree, the workspace's own moved aside, and the variables.
    ///
    /// - Parameters:
    ///   - request: The teardown and where it runs; its `script` is not read.
    ///   - workspaceName: The workspace's name in Drakkar's tools, kept with the teardown for the run log.
    /// - Returns: The teardown readied, why it may not run, or that there is none.
    /// - Throws: When the machine cannot be asked.
    func readyTeardown(_ request: ScriptRequest, workspaceName: String) async throws -> ReadiedTeardown

    /// Runs a teardown Delete readied, in `folder`: the trashed worktree at the purge, or the worktree itself right
    /// before it is erased instead. The repository's approved command runs only while `.drakkar/workspace/` there is
    /// still what was approved.
    ///
    /// - Parameters:
    ///   - teardown: The command and its variables.
    ///   - folder: Where it runs.
    ///   - limit: How long it may run before it is stopped with its process group; `nil` for no limit.
    /// - Returns: How it ended and its run.
    /// - Throws: When the machine cannot be asked.
    func runReadied(_ teardown: TrashedWorktree.Teardown, in folder: URL, limit: Duration?) async throws -> RanScript

    /// Returns true when the workspace's `.drakkar/workspace/` is exactly what Drakkar last copied there: its changes
    /// in git's eyes are Drakkar's, not anyone's work.
    ///
    /// - Throws: When git cannot locate the workspace's note, or the machine cannot be asked.
    func holdsCopiedDrakkarFolder(_ workspace: URL) async throws -> Bool

    /// Removes the `.drakkar/workspace/` Drakkar copied into the folder of a workspace without git, while it is still
    /// what was copied, and the `.drakkar` it leaves empty; anything else stays.
    ///
    /// - Throws: The error of removing it; when the machine cannot be asked, its error.
    func removeCopiedDrakkarFolder(in folder: URL) async throws
}
