import DrakkarModel
import DrakkarServices
import Foundation
import os

/// Runs the checks of flow lines that the agent's hooks post to `/flow`, and decides what the agent hears.
///
/// The pane comes from `X-Drakkar-Agent` only, and the flow from the pane's project as it is now. A
/// caller with the token and a live agent id thus cannot run another flow's allowed line in this
/// pane's folder. The line, by the request's id, runs only while it is enabled and allowed in that
/// flow and reads as its hook was written (the request's `check`, `FlowLine.checkFingerprint`): a
/// running session keeps the hooks it started with, so a line that changed, or another flow's line
/// with the same id after the project moved, stays silent until the agent restarts, while lines that
/// read the same go on. This is checked on every request and again after the command: turning a
/// line off works at once, without waiting for the plugins to be rebuilt. An around-tools check
/// runs only for a tool its line names.
///
/// A command runs as a script of `/bin/sh` from a private temporary file, byte for byte as the user
/// wrote it and never spliced into another command line, in the pane's workspace folder, with the
/// call's body on stdin and without `DRAKKAR_TOKEN`; an after-tool check gets the edited file in
/// `$FILE`. It is stopped at the line's time limit. The `FlowDialect` of the agent that posted the call reads it
/// and writes the reply.
final class FlowCheckRunner {
    weak var app: AppStore?

    private let git: any GitClient
    private let commands: any ProcessRunner
    /// Trees of the working copies when the user sent the last message, by session id, then folder.
    private var snapshots: [String: [String: String]] = [:]
    /// Session ids of ``snapshots``, oldest first.
    private var snapshotOrder: [String] = []

    /// How many sessions keep a snapshot; the oldest goes first.
    static let maxSnapshots = 64
    /// How long reading the trees of all folders may take; tests shorten it.
    var snapshotLimit = FlowLine.snapshotLimit

    private static let log = Logger(subsystem: "dev.drakkar", category: "flows")

    init(git: any GitClient, commands: any ProcessRunner) {
        self.git = git
        self.commands = commands
    }

    /// Answers a flow line's check call.
    ///
    /// - Returns: The reply body, `nil` for an empty reply: the line does not apply, may not run, or
    ///   has nothing to say.
    func reply(to request: FlowCheckRequest) async -> Data? {
        guard let target = target(of: request), let input = target.dialect.checkInput(from: request.body) else {
            return nil
        }
        let dialect = target.dialect
        let verdict = await decide(target, input: input, body: request.body, dialect: dialect)
        // Re-check after await: the line may have been turned off or changed while its command ran.
        guard let current = self.target(of: request), current.line == target.line else { return nil }
        return dialect.reply(verdict, to: input)
    }

    // MARK: - Deciding

    /// A line that may run, and where.
    private struct Target {
        let line: FlowLine
        /// The pane's workspace folder.
        let folder: URL
        /// The folder and the folders its agent reads beside it (`--add-dir`).
        let folders: [URL]
        /// How the agent that posted the call runs flows.
        let dialect: any FlowDialect
    }

    private func target(of request: FlowCheckRequest) -> Target? {
        guard let app, let agentID = request.agentID, let place = app.place(ofAgent: agentID),
            let flow = app.flows.flow(forProject: place.project.project.root),
            let line = app.flows.runnableLine(request.line, inFlow: flow.slug),
            let check = request.check, line.checkFingerprint == check,
            let dialect = app.services.adapters[request.agent]?.flowDialect
        else { return nil }
        let folder = place.tab.workspacePath
        return Target(
            line: line,
            folder: folder,
            folders: [folder] + place.project.additionalDirectories(of: place.tab),
            dialect: dialect
        )
    }

    private func decide(_ target: Target, input: FlowCheckInput, body: Data, dialect: any FlowDialect) async
        -> FlowVerdict
    {
        let line = target.line
        switch (line.kind, input.moment) {
        case (.messageCommand(let command), .prompt):
            let result = await run(command.command, line: line, in: target.folder, input: body)
            return .messageOutput(title: line.title, result: result)
        case (.finishCheck(let check), .prompt):
            if check.condition == .filesChanged {
                await snapshot(session: input.sessionID, folders: target.folders)
            }
            return .proceed
        case (.finishCheck(let check), .beforeFinish):
            return await finish(check, target, input: input, body: body, dialect: dialect)
        case (.toolCheck(let check), let moment)
        where check.timing.moment == moment && dialect.toolMatches(input.tool, tools: check.tools):
            switch check.action {
            case .command(let command):
                let file = check.timing == .before ? nil : input.file
                let result = await run(command, line: line, in: target.folder, input: body, file: file)
                return .check(title: line.title, result: result)
            case .reminder(let text):
                return .context(text)
            }
        case (.roleDone(let done), .roleDone):
            guard !input.alreadyHeld, input.subagentRole == done.role else {
                return .proceed
            }
            let result = await run(done.command, line: line, in: target.folder, input: body)
            return .check(title: line.title, result: result)
        default:
            return .proceed
        }
    }

    /// A check before finishing: at most once per reply, and only on changed files when it says so.
    private func finish(
        _ check: FlowFinishCheck,
        _ target: Target,
        input: FlowCheckInput,
        body: Data,
        dialect: any FlowDialect
    ) async -> FlowVerdict {
        guard !input.alreadyHeld else { return .proceed }
        if check.condition == .filesChanged, await !changed(session: input.sessionID, folders: target.folders) {
            return .proceed
        }
        switch check.action {
        case .command(let command):
            let result = await run(command, line: target.line, in: target.folder, input: body)
            return .check(title: target.line.title, result: result)
        case .handTo(let role, let message):
            return dialect.handTo(role: role, message: message)
        case .reminder(let text):
            return .context(text)
        }
    }

    // MARK: - Commands

    /// Runs `command` for `line` within the line's time limit.
    ///
    /// - Parameters:
    ///   - command: The command as the user wrote it, run by `/bin/sh` as a script.
    ///   - line: The line, for its time limit.
    ///   - folder: The working directory.
    ///   - input: The check call's body, written to the command's stdin.
    ///   - file: The file the tool call touched, as `$FILE`.
    /// - Returns: How the command ended.
    private func run(
        _ command: String,
        line: FlowLine,
        in folder: URL,
        input: Data,
        file: String? = nil
    ) async -> FlowCommandResult {
        let limit = line.timeLimit ?? FlowLine.defaultTimeLimit
        var request = ProcessRequest(
            executable: "/bin/sh",
            currentDirectory: folder,
            environment: file.map { ["FILE": $0] } ?? [:],
            input: input,
            timeout: limit
        )
        // Not `-c`: Foundation decomposes accented letters in arguments, and `grep 'й'` would not
        // match the composed text on stdin.
        request.script = command
        request.removedEnvironment = [DrakkarEnvironment.token]
        request.stopsProcessGroup = true
        do {
            let result = try await commands.run(request)
            return .finished(
                status: result.status,
                output: FlowCommandResult.tail(stdout: result.stdout, stderr: result.stderr)
            )
        } catch ProcessError.timedOut {
            return .timedOut(after: limit)
        } catch is CancellationError {
            // The server's deadline passed: nobody reads the decision any more.
            return .notStarted(reason: "cancelled")
        } catch {
            Self.log.error("A flow check's command did not run: \(String(describing: error), privacy: .private)")
            return .notStarted(reason: String(describing: error))
        }
    }

    // MARK: - Files changed in the reply

    /// Remembers the trees of `folders` as the reply of `session` starts.
    private func snapshot(session: String, folders: [URL]) async {
        guard !session.isEmpty else { return }
        // A snapshot that did not finish in time is none: the reply then counts as changed.
        snapshots[session] = await trees(of: folders)
        snapshotOrder.removeAll { $0 == session }
        snapshotOrder.append(session)
        while snapshotOrder.count > Self.maxSnapshots {
            snapshots[snapshotOrder.removeFirst()] = nil
        }
    }

    /// Whether a file in `folders` changed since the snapshot of `session`; true without one or
    /// when the trees cannot be read in time, as nothing tells it did not.
    private func changed(session: String, folders: [URL]) async -> Bool {
        guard let before = snapshots[session], let now = await trees(of: folders) else { return true }
        return folders.contains { folder in
            let key = PathKey.normalized(folder)
            guard let old = before[key], let new = now[key] else { return true }
            return old != new
        }
    }

    /// The tree of each folder, by normalized path; a folder git cannot read is left out.
    ///
    /// - Returns: `nil` when the folders together take longer than ``snapshotLimit``, which is part
    ///   of the line's budget the hook server and the agent wait for.
    private func trees(of folders: [URL]) async -> [String: String]? {
        let git = self.git
        let reading = Task { () -> [String: String]? in
            var trees: [String: String] = [:]
            for folder in folders {
                do {
                    trees[PathKey.normalized(folder)] = try await git.worktreeTree(in: folder)
                } catch {
                    if Task.isCancelled { return nil }
                    Self.log.error("Snapshot of a working copy failed: \(String(describing: error), privacy: .private)")
                }
            }
            return Task.isCancelled ? nil : trees
        }
        let limit = snapshotLimit
        let deadline = Task {
            try? await Task.sleep(for: limit)
            reading.cancel()
        }
        defer { deadline.cancel() }
        // The server's deadline cancels the caller; the reading stops with it.
        let trees = await withTaskCancellationHandler {
            await reading.value
        } onCancel: {
            reading.cancel()
        }
        if trees == nil {
            Self.log.warning("Snapshot of the working copies took too long; the reply counts as changed")
        }
        return trees
    }
}
