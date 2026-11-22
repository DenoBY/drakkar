import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension CLIGitClient {
    /// What git's state files say stopped, before the work tree is looked at.
    private struct Stopped {
        var kind: GitOperation.Kind
        /// The ref a rebase rebases, such as `refs/heads/main`; a merge's branch is the checked-out one.
        var headName: String?
        /// Where a rebase started from.
        var origHead: String?
        /// `MERGE_HEAD`, or the commit a rebase replays onto.
        var incoming: String

        /// The branch of `headName`.
        var branch: String? {
            headName.flatMap { $0.hasPrefix("refs/heads/") ? String($0.dropFirst("refs/heads/".count)) : nil }
        }
    }

    package func operationInProgress(in repository: URL, status known: StatusSnapshot?) async throws -> GitOperation? {
        guard let stopped = try await stoppedOperation(in: repository) else { return nil }
        let status: StatusSnapshot
        if let known { status = known } else { status = try await self.status(in: repository) }
        var seen = Set<String>()
        let entries = status.unmerged.filter { seen.insert($0.path).inserted }
        let branch = stopped.branch ?? status.branch
        var operation = GitOperation(
            kind: stopped.kind,
            branch: branch,
            incoming: "",
            incomingCommit: stopped.incoming,
            origHead: stopped.origHead,
            headName: stopped.headName,
            unmergedPaths: entries.map(\.path),
            conflictedPaths: []
        )
        operation.incoming =
            operation.kind == .cherryPick
            ? String(operation.incomingCommit.prefix(7)) : try await incomingName(of: operation, in: repository)
        if operation.isRebase {
            operation.replayed = try await replayedCommit(in: repository)
            operation.isCommitted = try await amendCommit(in: repository) != nil
        }
        let attributes = try await mergeAttributes(
            of: entries.filter(\.isContentConflict),
            stop: operation,
            in: repository
        )
        var terminal: [UnmergedEntry] = []
        for entry in entries {
            let readable =
                entry.isContentConflict && UnmergedEntry.mergesWithMarkers(attribute: attributes[entry.path])
            let state =
                readable
                ? WorkTreeFile.textState(at: repository.appending(path: entry.path).path(percentEncoded: false))
                : .unreadable
            switch state {
            case .resolved: continue
            case .marked: operation.conflictedPaths.append(entry.path)
            case .unreadable:
                operation.conflictedPaths.append(entry.path)
                operation.terminalPaths.append(entry.path)
                terminal.append(entry)
            }
        }
        operation.conflictKinds = try await conflictKinds(of: terminal, among: entries, stop: operation, in: repository)
        // Off the caller's path, once per stop: the refresh that found the stop does not wait for it.
        let client = self
        let stop = operation
        operationCache.startSnapshot(of: repository, key: stop.stopKey) {
            await client.stopSnapshot(of: stop, in: repository)
        }
        return operation
    }

    package func changesSinceStop(_ operation: GitOperation, in repository: URL) async throws -> [String] {
        let unmerged = Set(operation.unmergedPaths)
        var changed = try await changedFromHead(staged: true, in: repository)
        // A rebase starts from a clean tree, and `rebase --abort` resets it hard: every change from HEAD
        // counts. `merge --abort` and `cherry-pick --abort` keep unstaged edits of files the stop left alone: only
        // staged ones count.
        if operation.isRebase { changed.formUnion(try await changedFromHead(staged: false, in: repository)) }
        // The stop's own files hold what the merge brought or what the replayed commit changes: only their
        // edits after the snapshot are lost with the stop.
        let own = try await stopFiles(of: operation, in: repository)
        var lost = changed.subtracting(unmerged).subtracting(own)
        if let before = await operationCache.snapshot(of: repository, key: operation.stopKey) {
            let now = try await snapshot(of: own, in: repository)
            lost.formUnion(
                own.subtracting(unmerged).filter {
                    before.index[$0] != now.index[$0] || before.workTree[$0] != now.workTree[$0]
                }
            )
        }
        // `rebase --abort` goes back to where the rebase started: what a commit made at the stop changed, as
        // `commit --amend` at an edit stop, is lost too.
        if operation.isRebase, let step = try await stepHead(in: repository) {
            let since = try await changedOnDisk(since: step.commit, in: repository).subtracting(unmerged)
            // After a step that committed, the work tree held that commit: every difference came later. At a
            // conflict stop the stop's own files differ from it by the stop itself; their later edits are the
            // snapshot's.
            lost.formUnion(step.committed ? since : since.subtracting(own))
        }
        return lost.sorted()
    }

    /// Where the rebase's last step left HEAD.
    private struct StepHead {
        var commit: String
        /// True at a stop after the step made its commit, as `edit`: nothing was left to resolve.
        var committed: Bool
    }

    /// HEAD as git left it at a stop after the step made its commit, as `edit`; `nil` at any other stop.
    ///
    /// git writes it to `rebase-merge/amend` only then, and `commit --amend` leaves it as is.
    private func amendCommit(in repository: URL) async throws -> String? {
        let amend = try await statePaths(in: repository)[0] + "/amend"
        let commit = Self.trimmedText(atPath: amend)
        return commit?.isEmpty == false ? commit : nil
    }

    /// The trimmed text of the file at `path`, `nil` when it cannot be read.
    private static func trimmedText(atPath path: String) -> String? {
        FileManager.default.contents(atPath: path)
            .flatMap { String(bytes: $0, encoding: .utf8) }?
            .trimming(.whitespacesAndNewlines)
    }

    /// How far back HEAD's reflog is read for the rebase's last step.
    private static let stopReflogDepth = 100

    /// Where the rebase's last step left HEAD, when that may differ from HEAD now; `nil` when it cannot, or the
    /// reflog does not reach that step.
    private func stepHead(in repository: URL) async throws -> StepHead? {
        if let commit = try await amendCommit(in: repository) { return StepHead(commit: commit, committed: true) }
        // Exit status 128: HEAD has no reflog.
        let reflog = try await git(
            GitParser.headReflogArguments(depth: Self.stopReflogDepth),
            in: repository,
            accepting: [0, 128]
        )
        guard reflog.succeeded, let commit = GitParser.headBeforeOwnCommits(reflog.stdoutText) else { return nil }
        return StepHead(commit: commit, committed: false)
    }

    /// The files that differ on disk from `commit`.
    ///
    /// Against the work tree rather than HEAD: a `reset` that only takes a commit apart, its changes left on
    /// disk, loses nothing that `rebase --abort` would not bring back. Unstaged edits come too; they count
    /// from HEAD anyway.
    private func changedOnDisk(since commit: String, in repository: URL) async throws -> Set<String> {
        let printed = try await git(["diff", "--name-only", "-z", "--no-renames", commit, "--"], in: repository)
        return Set(GitParser.pathList(printed.stdoutText))
    }

    /// Tracked files whose index (`staged`) or work-tree content differs from HEAD.
    private func changedFromHead(staged: Bool, in repository: URL) async throws -> Set<String> {
        let arguments = ["diff", "--name-only", "-z", "--no-renames"] + (staged ? ["--cached"] : []) + ["HEAD", "--"]
        return Set(GitParser.pathList(try await git(arguments, in: repository).stdoutText))
    }

    /// The files of the stop itself, read once per stop: what a merge brings, or what the commit a rebase
    /// replays or a cherry-pick picks changes.
    private func stopFiles(of operation: GitOperation, in repository: URL) async throws -> Set<String> {
        let key = operation.stopKey
        if let known = operationCache.stopFiles(of: repository, key: key) { return known }
        let paths =
            switch operation.kind {
            case .merge: try await broughtFiles(incoming: operation.incomingCommit, in: repository)
            case .rebase: try await replayedFiles(in: repository)
            case .cherryPick: try await commitFiles(operation.incomingCommit, in: repository)
            }
        operationCache.setStopFiles(paths, of: repository, key: key)
        return paths
    }

    /// The files of the commit a rebase is replaying; none at a step that replays no commit (`exec`, `break`).
    ///
    /// git writes `REBASE_HEAD` at every stop on a commit, conflicted or not (`edit`, a failed `reword`, a
    /// pick that untracked files block), and deletes it before each step: during a rebase it never names an
    /// earlier step's commit. Only `rebase --quit` leaves one behind, and no rebase is in progress then.
    private func replayedFiles(in repository: URL) async throws -> Set<String> {
        guard let replayed = try await replayedHash(in: repository) else { return [] }
        return try await commitFiles(replayed, in: repository)
    }

    /// The files `commit` changes against its first parent.
    private func commitFiles(_ commit: String, in repository: URL) async throws -> Set<String> {
        let arguments = ["diff-tree", "-r", "--root", "--no-commit-id", "--no-renames", "--name-only", "-z", commit]
        return Set(GitParser.pathList(try await git(arguments, in: repository).stdoutText))
    }

    /// The files a stopped merge brings: changed from the merge base to `incoming` (`MERGE_HEAD`).
    private func broughtFiles(incoming: String, in repository: URL) async throws -> Set<String> {
        guard let base = try await mergeBase("HEAD", incoming, in: repository) else { return [] }
        let printed = try await git(
            ["diff", "--name-only", "-z", "--no-renames", base, incoming, "--"],
            in: repository
        )
        return Set(GitParser.pathList(printed.stdoutText))
    }

    /// The stop's own files as they are when Drakkar first reads the stop; `nil` when that failed.
    private func stopSnapshot(of operation: GitOperation, in repository: URL) async -> OperationCache.Snapshot? {
        do {
            return try await snapshot(of: try await stopFiles(of: operation, in: repository), in: repository)
        } catch {
            // Without it Abort names only the changes beyond the stop's own files.
            log.error("Snapshot of a stop failed")
            return nil
        }
    }

    /// The index entries and the work-tree content of `paths` as they are now.
    private func snapshot(of paths: Set<String>, in repository: URL) async throws -> OperationCache.Snapshot {
        guard !paths.isEmpty else { return OperationCache.Snapshot(index: [:], workTree: [:]) }
        let index = GitParser.indexEntries(try await git(GitParser.indexEntryArguments, in: repository).stdoutText)
        let workTree = try await withWorkTreeIndex(in: repository, trackedOnly: true) { environment in
            GitParser.indexEntries(
                try await git(
                    GitParser.indexEntryArguments,
                    in: repository,
                    timeout: Self.snapshotTimeout,
                    environment: environment
                ).stdoutText
            )
        }
        return OperationCache.Snapshot(
            index: Dictionary(
                index.filter { paths.contains($0.path) }.map { ($0.path, "\($0.mode) \($0.object) \($0.stage)") },
                uniquingKeysWith: { first, second in first + " " + second }
            ),
            workTree: Dictionary(
                workTree.filter { paths.contains($0.path) }.map { ($0.path, "\($0.mode) \($0.object)") },
                uniquingKeysWith: { first, _ in first }
            )
        )
    }

    package func abort(_ operation: GitOperation, in repository: URL) async throws {
        guard let current = try await operationInProgress(in: repository) else { return }
        try Self.requireSameStop(current, as: operation)
        try await git([operation.kind.noun, "--abort"], in: repository)
    }

    package func continueOperation(_ operation: GitOperation, in repository: URL) async throws -> GitOperation? {
        // Read again rather than trusted: the user may have edited a file back into conflict since.
        guard let current = try await operationInProgress(in: repository) else { return nil }
        try Self.requireSameStop(current, as: operation)
        if current.hasConflicts { throw GitError.unresolvedConflicts(paths: current.conflictedPaths) }
        // Only text files merged with markers and without any left are unmerged here: every other kind
        // counts as conflicted until a choice or `git add` / `git rm` resolved it.
        if !current.unmergedPaths.isEmpty {
            try await git(["add"] + Self.pathspec(current.unmergedPaths), in: repository)
        }
        // A range picked in a terminal goes on through git's sequencer: a commit would conclude only the pick it
        // stopped at and leave the rest waiting.
        let sequenced = try await sequencerPick(in: repository) != nil
        let picksRange = current.kind == .cherryPick && sequenced
        if !current.isRebase, !picksRange {
            // A commit concludes a merge, and a cherry-pick with the picked commit's message and author.
            try await git(["commit", "--no-edit", "--quiet"], in: repository)
            return try await operationInProgress(in: repository)
        }
        let command = picksRange ? "cherry-pick" : "rebase"
        let result = try await git([command, "--continue"], in: repository, accepting: [0, 1])
        let after = try await operationInProgress(in: repository)
        // Exit status 1 is also a stop on the conflicts of a later commit: the rebase or the range goes on, nothing
        // failed.
        if !result.succeeded, after?.unmergedPaths.isEmpty ?? true {
            throw GitError.commandFailed(
                command: command,
                status: result.status,
                message: Self.firstLine(result.stderrText)
            )
        }
        return after
    }

    package func skip(_ operation: GitOperation, in repository: URL) async throws -> GitOperation? {
        guard let current = try await operationInProgress(in: repository) else { return nil }
        try Self.requireSameStop(current, as: operation)
        guard current.canSkip else { throw GitError.operationChanged(noun: current.kind.noun) }
        let result = try await git(["rebase", "--skip"], in: repository, accepting: [0, 1])
        let after = try await operationInProgress(in: repository)
        // Exit status 1 after the commit was left out is a later stop, on conflicts or not (a failed `exec`,
        // a pick that untracked files block): only the same stop means git refused.
        if !result.succeeded, after?.isSameStop(as: current) == true {
            throw GitError.commandFailed(
                command: "rebase",
                status: result.status,
                message: Self.firstLine(result.stderrText)
            )
        }
        return after
    }

    /// The commit a stopped rebase replays, its subject read once per commit; `nil` at a step on no commit.
    ///
    /// `REBASE_HEAD` names it at every stop on a commit and never an earlier step's (``replayedFiles(in:)``).
    private func replayedCommit(in repository: URL) async throws -> ReplayedCommit? {
        guard let hash = try await replayedHash(in: repository) else { return nil }
        if let subject = operationCache.subject(of: repository, commit: hash) {
            return ReplayedCommit(hash: hash, subject: subject)
        }
        let printed = try await git(["log", "-1", "-z", "--format=%s", hash, "--"], in: repository)
        let subject = printed.stdoutText.trimming(ScalarSet(charactersIn: "\u{0}\n"))
        operationCache.setSubject(subject, of: repository, commit: hash)
        return ReplayedCommit(hash: hash, subject: subject)
    }

    /// The full hash of `REBASE_HEAD`, `nil` when there is none.
    ///
    /// Read from its file when git keeps it in one, so each status refresh of a stop starts no `rev-parse`;
    /// asked of git otherwise, as with the reftable backend.
    private func replayedHash(in repository: URL) async throws -> String? {
        if let text = Self.trimmedText(atPath: try await statePaths(in: repository)[3]),
            [40, 64].contains(text.count), text.allSatisfy(\.isHexDigit)
        {
            return text
        }
        return try await revision("REBASE_HEAD", in: repository)
    }

    /// Throws when what stopped is no longer what the user looked at.
    static func requireSameStop(_ current: GitOperation, as seen: GitOperation) throws {
        guard current.isSameStop(as: seen) else { throw GitError.operationChanged(noun: seen.kind.noun) }
    }

    /// The name of what comes in, read again only for another stop or branch.
    private func incomingName(of operation: GitOperation, in repository: URL) async throws -> String {
        let key = operation.stopKey + " " + (operation.branch ?? "")
        if let known = operationCache.incomingName(of: repository, key: key) { return known }
        let name = GitOperation.incomingName(
            of: operation.incomingCommit,
            branch: operation.branch,
            refs: try await refs(in: repository)
        )
        operationCache.setIncomingName(name, of: repository, key: key)
        return name
    }

    /// The `merge` attribute of `entries`, read once per stop and set of paths.
    private func mergeAttributes(of entries: [UnmergedEntry], stop: GitOperation, in repository: URL) async throws
        -> [String: String]
    {
        guard !entries.isEmpty else { return [:] }
        let paths = entries.map(\.path)
        let key = stop.stopKey + "\u{0}" + paths.joined(separator: "\u{0}")
        if let known = operationCache.attributes(of: repository, key: key) { return known }
        // `check-attr` takes paths as they are, without pathspec magic.
        let printed = try await git(["check-attr", "-z", "merge", "--"] + paths, in: repository)
        let values = GitParser.attributeValues(printed.stdoutText)
        operationCache.setAttributes(values, of: repository, key: key)
        return values
    }

    /// Which operation stopped, read from git's state files alone; `nil` when no merge or rebase did.
    func stoppedKind(in repository: URL) async throws -> GitOperation.Kind? {
        try await stoppedOperation(in: repository)?.kind
    }

    /// Reads git's state files; `nil` when no merge or rebase stopped.
    private func stoppedOperation(in repository: URL) async throws -> Stopped? {
        let paths = try await statePaths(in: repository)
        // A rebase that replays a merge stops with `MERGE_HEAD` as well: the rebase is what goes on.
        if let rebase = Self.rebase(in: paths[0], step: "msgnum", total: "end") { return rebase }
        if let rebase = Self.rebase(in: paths[1], step: "next", total: "last") { return rebase }
        if FileManager.default.fileExists(atPath: paths[2]), let head = try await revision("MERGE_HEAD", in: repository)
        {
            return Stopped(kind: .merge, incoming: head)
        }
        if FileManager.default.fileExists(atPath: paths[4]),
            let picked = try await revision("CHERRY_PICK_HEAD", in: repository)
        {
            return Stopped(kind: .cherryPick, incoming: picked)
        }
        // Between the picks of a range: the stop was resolved and committed by hand, the rest waits for
        // `git cherry-pick --continue`. The stop is named by the first pick git still lists.
        guard let next = Self.firstPick(inSequencer: paths[5]),
            let picked = try await revision(next + "^{commit}", in: repository)
        else { return nil }
        return Stopped(kind: .cherryPick, incoming: picked)
    }

    /// The first commit git's sequencer still lists for a cherry-pick of a range, `nil` when no range is picked.
    func sequencerPick(in repository: URL) async throws -> String? {
        Self.firstPick(inSequencer: try await statePaths(in: repository)[5])
    }

    /// The commit of the first line of `folder/todo` when it is a `pick`; `nil` for no sequencer, an empty one or a
    /// revert, which git keeps there too.
    private static func firstPick(inSequencer folder: String) -> String? {
        guard let data = FileManager.default.contents(atPath: folder + "/todo"),
            let text = String(bytes: data, encoding: .utf8)
        else { return nil }
        let line = text.split(whereSeparator: \.isNewline).first { !$0.hasPrefix("#") && !$0.isEmpty }
        let words = line?.split(separator: " ") ?? []
        guard words.count > 1, words[0] == "pick" || words[0] == "p" else { return nil }
        return String(words[1])
    }

    /// Where git keeps `rebase-merge`, `rebase-apply`, `MERGE_HEAD`, `REBASE_HEAD`, `CHERRY_PICK_HEAD` and `sequencer`
    /// for the working copy; asked once.
    private func statePaths(in repository: URL) async throws -> [String] {
        if let known = operationCache.statePaths(of: repository) { return known }
        let names = ["rebase-merge", "rebase-apply", "MERGE_HEAD", "REBASE_HEAD", "CHERRY_PICK_HEAD", "sequencer"]
        let printed = try await git(["rev-parse"] + names.flatMap { ["--git-path", $0] }, in: repository)
        let paths = printed.stdoutText.split(whereSeparator: \.isNewline).map { line in
            // Printed relative to the working directory when the git directory is inside it.
            line.hasPrefix("/") ? String(line) : repository.appending(path: String(line)).path(percentEncoded: false)
        }
        guard paths.count == names.count else {
            throw GitError.commandFailed(command: "rev-parse", status: 0, message: "unexpected output")
        }
        operationCache.setStatePaths(paths, of: repository)
        return paths
    }

    /// The rebase whose state folder is `folder`, `nil` when there is none; `git am` keeps its state in
    /// `rebase-apply` too and is not a rebase.
    private static func rebase(in folder: String, step: String, total: String) -> Stopped? {
        let manager = FileManager.default
        guard manager.fileExists(atPath: folder), !manager.fileExists(atPath: folder + "/applying") else { return nil }
        func read(_ name: String) -> String? {
            manager.contents(atPath: folder + "/" + name)
                .flatMap { String(bytes: $0, encoding: .utf8) }?
                .trimming(.whitespacesAndNewlines)
        }
        return Stopped(
            kind: .rebase(step: read(step).flatMap(Int.init) ?? 0, total: read(total).flatMap(Int.init) ?? 0),
            headName: read("head-name"),
            origHead: read("orig-head"),
            incoming: read("onto") ?? ""
        )
    }
}
