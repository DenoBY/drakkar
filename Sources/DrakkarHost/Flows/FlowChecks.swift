import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A flow line whose check may run, and where.
struct FlowCheckTarget: Sendable, Equatable {
    let line: FlowLine
    /// The folder of the pane's tab, where the command runs.
    let folder: URL
    /// The folder and the folders its agent reads beside it (`--add-dir`), whose files a check on changed files
    /// compares.
    let folders: [URL]
}

/// Runs the checks of flow lines that the agents' hooks post to `/flow`, and decides what the agent hears.
///
/// Which line runs, and where, the engine reads on each call (``FlowCheckTarget``): the pane from `X-Drakkar-Agent`,
/// the flow of its project from the host's copy of the Mac's flows, the line only while it runs there and reads as
/// its hook was written (`FlowLine.checkFingerprint`); again after the command, so a line turned off or changed
/// meanwhile says nothing. An around-tools check runs only for a tool its line names.
///
/// A check that blocks once (``FlowBlocking/once``) lets a failing command through when this line had shown the agent
/// of the session every line of its output before the command started; what it showed it keeps in memory only, by
/// session and line, and forgets when the line's check changes.
///
/// A command runs from a private temporary file, byte for byte as the user wrote it and never spliced into another
/// command line: as a script of `/bin/sh`, or, when it starts with `#!`, as a program the system starts by that line.
/// It runs in the pane's folder, with the call's body on stdin and without `DRAKKAR_TOKEN`; an after-tool check gets
/// the edited file in `$FILE`. It is stopped at the line's time limit. The ``FlowCheckDialect`` of the agent that
/// posted the call reads it and writes the reply.
actor FlowChecks {
    /// Reads the tree of a working copy as git would commit it (`GitClient.worktreeTree(in:)`).
    typealias TreeReader = @Sendable (URL) async throws -> String

    private let tree: TreeReader
    private let commands: any ProcessRunner
    private let log: DrakkarLog
    /// Trees of the working copies when the user sent the last message, by session id, then folder.
    private var snapshots: [String: [String: String]] = [:]
    /// Session ids of ``snapshots``, oldest first.
    private var snapshotOrder: [String] = []
    /// How long reading the trees of all folders may take.
    private let snapshotLimit: Duration
    /// The output lines each line that blocks once showed the agent, by session id, then line id.
    private var shown: [String: [String: ShownObjections]] = [:]
    /// Session ids of ``shown``, oldest first.
    private var shownOrder: [String] = []

    /// How many sessions keep a snapshot, and how many keep what their checks showed; the oldest goes first.
    static let maxSessions = 64

    /// The output lines a line that blocks once showed the agent of a session, as the line's check read then.
    private struct ShownObjections {
        /// The line's `FlowLine.checkFingerprint` when it showed them.
        var check: String
        var lines: Set<String>
    }

    /// - Parameters:
    ///   - tree: Reads the tree of a working copy, for a check on the files a reply changed.
    ///   - commands: Runs the lines' commands.
    ///   - log: Where what went wrong goes.
    ///   - snapshotLimit: How long reading the trees of a pane's folders may take.
    init(tree: @escaping TreeReader, commands: any ProcessRunner, log: DrakkarLog, snapshotLimit: Duration) {
        self.tree = tree
        self.commands = commands
        self.log = log
        self.snapshotLimit = snapshotLimit
    }

    /// Answers a flow line's check call.
    ///
    /// - Parameters:
    ///   - body: The call's body as the agent's hook sent it.
    ///   - dialect: How the agent that posted it asks checks.
    ///   - target: The line the call asks, and where it runs, as the engine has them now; `nil` when it may not run.
    /// - Returns: The reply body, `nil` for an empty reply: the line does not apply, may not run, or has nothing to
    ///   say.
    func reply(
        to body: Data,
        dialect: any FlowCheckDialect,
        target: @Sendable () async -> FlowCheckTarget?
    ) async -> Data? {
        guard let first = await target(), let input = dialect.checkInput(from: body) else { return nil }
        let decision = await decide(first, input: input, body: body, dialect: dialect)
        // Re-check after await: the line may have been turned off or changed while its command ran.
        guard let current = await target(), current.line == first.line else { return nil }
        if let shown = decision.shown { remember(shown) }
        return dialect.reply(decision.verdict, to: input)
    }

    // MARK: - Deciding

    /// What a check says, and what a line that blocks once shows the agent with it: remembered only when the reply goes
    /// out, as the agent does not see a reply the re-check drops.
    private struct Decision {
        var verdict: FlowVerdict
        var shown: Shown?

        init(_ verdict: FlowVerdict, shown: Shown? = nil) {
            self.verdict = verdict
            self.shown = shown
        }
    }

    /// The objections a line that blocks once shows the agent of a session, as its check reads now.
    private struct Shown {
        let session: String
        let line: String
        let check: String
        let objections: Set<String>
    }

    private func decide(
        _ target: FlowCheckTarget,
        input: FlowCheckInput,
        body: Data,
        dialect: any FlowCheckDialect
    ) async -> Decision {
        let line = target.line
        switch (line.kind, input.moment) {
        case (.messageCommand(let command), .prompt):
            let result = await run(command.command, line: line, in: target.folder, input: body)
            return Decision(.messageOutput(title: line.title, result: result))
        case (.finishCheck(let check), .prompt):
            if check.condition == .filesChanged {
                await snapshot(session: input.sessionID, folders: target.folders)
            }
            return Decision(.proceed)
        case (.finishCheck(let check), .beforeFinish):
            return await finish(check, target, input: input, body: body, dialect: dialect)
        case (.toolCheck(let check), let moment)
        where check.timing.moment == moment && dialect.toolMatches(input.tool, tools: check.tools):
            switch check.action {
            case .command(let command):
                let file = check.timing == .before ? nil : input.file
                let before = shownLines(session: input.sessionID, line: line)
                let result = await run(command, line: line, in: target.folder, input: body, file: file)
                return decision(
                    on: result,
                    of: line,
                    blocking: check.blocking,
                    session: input.sessionID,
                    before: before
                )
            case .reminder(let text):
                return Decision(.context(text))
            }
        case (.roleDone(let done), .roleDone):
            guard !input.alreadyHeld, input.subagentRole == done.role else {
                return Decision(.proceed)
            }
            let result = await run(done.command, line: line, in: target.folder, input: body)
            return Decision(.check(title: line.title, result: result))
        default:
            return Decision(.proceed)
        }
    }

    /// A check before finishing: at most once per reply, and only on changed files when it says so.
    private func finish(
        _ check: FlowFinishCheck,
        _ target: FlowCheckTarget,
        input: FlowCheckInput,
        body: Data,
        dialect: any FlowCheckDialect
    ) async -> Decision {
        guard !input.alreadyHeld else { return Decision(.proceed) }
        if check.condition == .filesChanged, await !changed(session: input.sessionID, folders: target.folders) {
            return Decision(.proceed)
        }
        switch check.action {
        case .command(let command):
            let before = shownLines(session: input.sessionID, line: target.line)
            let result = await run(command, line: target.line, in: target.folder, input: body)
            return decision(
                on: result,
                of: target.line,
                blocking: check.blocking,
                session: input.sessionID,
                before: before
            )
        case .handTo(let role, let message):
            return Decision(dialect.handTo(role: role, message: message))
        case .reminder(let text):
            return Decision(.context(text))
        }
    }

    // MARK: - Blocking once

    /// What a check's command says; when the line blocks once, a failure whose every output line is in `before`
    /// lets it through, and one with a new line blocks and shows them.
    ///
    /// - Parameter before: What the line had shown the agent of `session` when the command started: a reply another
    ///   call sent meanwhile reached the agent after this tool call was made, so its objections are not yet seen.
    private func decision(
        on result: FlowCommandResult,
        of line: FlowLine,
        blocking: FlowBlocking,
        session: String,
        before: Set<String>
    ) -> Decision {
        let verdict = FlowVerdict.check(title: line.title, result: result)
        guard blocking == .once, case .block = verdict, case .finished(_, let output) = result, !session.isEmpty,
            let check = line.checkFingerprint
        else { return Decision(verdict) }
        let objections = Self.objections(in: output)
        if objections.isSubset(of: before) { return Decision(.proceed) }
        return Decision(verdict, shown: Shown(session: session, line: line.id, check: check, objections: objections))
    }

    /// The output lines `line`, as its check reads now, showed the agent of `session`.
    private func shownLines(session: String, line: FlowLine) -> Set<String> {
        guard let check = line.checkFingerprint else { return [] }
        return shownLines(session: session, line: line.id, check: check)
    }

    private func shownLines(session: String, line: String, check: String) -> Set<String> {
        shown[session]?[line].flatMap { $0.check == check ? $0.lines : nil } ?? []
    }

    private func remember(_ new: Shown) {
        let before = shownLines(session: new.session, line: new.line, check: new.check)
        shown[new.session, default: [:]][new.line] = ShownObjections(
            check: new.check,
            lines: before.union(new.objections)
        )
        shownOrder.removeAll { $0 == new.session }
        shownOrder.append(new.session)
        while shownOrder.count > Self.maxSessions {
            shown[shownOrder.removeFirst()] = nil
        }
    }

    /// The objections of a failing command: its output lines that are not blank, without the blanks around them; an
    /// output with none is one empty objection, so a silent failure too blocks once.
    private static func objections(in output: String) -> Set<String> {
        let lines = output.split(whereSeparator: \.isNewline).map { $0.trimming(.whitespaces) }.filter { !$0.isEmpty }
        return lines.isEmpty ? [""] : Set(lines)
    }

    // MARK: - Commands

    /// Runs `command` for `line` within the line's time limit.
    ///
    /// - Parameters:
    ///   - command: The command as the user wrote it, run by its `#!` line or by `/bin/sh` as a script.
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
        let interpreter = Self.interpreter(of: command)
        var request = ProcessRequest(
            executable: interpreter ?? "/bin/sh",
            currentDirectory: folder,
            environment: file.map { ["FILE": $0] } ?? [:],
            input: input,
            timeout: limit
        )
        // Not `-c`: Foundation decomposes accented letters in arguments, and `grep 'й'` would not
        // match the composed text on stdin.
        request.script = command
        request.scriptIsProgram = interpreter != nil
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
            // The deadline passed: nobody reads the decision any more.
            return .notStarted(reason: "cancelled")
        } catch {
            log.error("A flow check's command did not run", error: error)
            return .notStarted(reason: ErrorText.of(error))
        }
    }

    /// The program the `#!` line of `command` names, which the system starts it with; `nil` for a command without
    /// one, a script of `/bin/sh`.
    private static func interpreter(of command: String) -> String? {
        guard command.hasPrefix("#!") else { return nil }
        let program = command.dropFirst(2).drop { $0 == " " || $0 == "\t" }.prefix { !$0.isWhitespace }
        return program.isEmpty ? "#!" : String(program)
    }

    // MARK: - Files changed in the reply

    /// Remembers the trees of `folders` as the reply of `session` starts.
    private func snapshot(session: String, folders: [URL]) async {
        guard !session.isEmpty else { return }
        // A snapshot that did not finish in time is none: the reply then counts as changed.
        let trees = await trees(of: folders)
        snapshots[session] = trees
        snapshotOrder.removeAll { $0 == session }
        snapshotOrder.append(session)
        while snapshotOrder.count > Self.maxSessions {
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
    ///   of the line's budget the hook's listener and the agent wait for.
    private func trees(of folders: [URL]) async -> [String: String]? {
        let tree = self.tree
        let log = self.log
        let reading = Task { () -> [String: String]? in
            var trees: [String: String] = [:]
            for folder in folders {
                do {
                    trees[PathKey.normalized(folder)] = try await tree(folder)
                } catch {
                    if Task.isCancelled { return nil }
                    log.error("Snapshot of a working copy failed", detail: String(describing: error))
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
        // The listener's deadline cancels the caller; the reading stops with it.
        let trees = await withTaskCancellationHandler {
            await reading.value
        } onCancel: {
            reading.cancel()
        }
        if trees == nil {
            log.info("Snapshot of the working copies took too long; the reply counts as changed")
        }
        return trees
    }
}
