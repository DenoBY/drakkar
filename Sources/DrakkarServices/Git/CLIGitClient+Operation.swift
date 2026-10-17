import DrakkarCore
import Foundation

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
        operation.incoming = try await incomingName(of: operation, in: repository)
        let attributes = try await mergeAttributes(
            of: entries.filter(\.isContentConflict),
            stop: operation,
            in: repository
        )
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
            }
        }
        if operation.isMerge {
            // Off the caller's path, once per stop: the refresh that found the stop does not wait for it.
            let client = self
            let key = operation.stopKey
            operationCache.startSnapshot(of: repository, key: key) {
                await client.mergeSnapshot(key: key, incoming: stopped.incoming, in: repository)
            }
        }
        return operation
    }

    package func changesSinceStop(_ operation: GitOperation, in repository: URL) async throws -> [String] {
        let unmerged = Set(operation.unmergedPaths)
        let staged = try await changedFromHead(staged: true, in: repository)
        guard operation.isMerge else {
            // A rebase starts from a clean tree, and `rebase --abort` resets it hard: every change from HEAD
            // but the replayed commit's and the conflicts' was made since the stop.
            let onDisk = try await changedFromHead(staged: false, in: repository)
            let replayed = try await replayedFiles(in: repository)
            return staged.union(onDisk).subtracting(unmerged).subtracting(replayed).sorted()
        }
        // `merge --abort` keeps unstaged edits of files the merge left alone; it loses what is staged beyond
        // the merge's own, and later edits of the files the merge brought.
        let brought = try await broughtFiles(of: operation, in: repository)
        var lost = staged.subtracting(unmerged).subtracting(brought)
        if let before = await operationCache.snapshot(of: repository, key: operation.stopKey) {
            let now = try await snapshot(of: brought, in: repository)
            lost.formUnion(
                brought.subtracting(unmerged).filter {
                    before.index[$0] != now.index[$0] || before.workTree[$0] != now.workTree[$0]
                }
            )
        }
        return lost.sorted()
    }

    /// Tracked files whose index (`staged`) or work-tree content differs from HEAD.
    private func changedFromHead(staged: Bool, in repository: URL) async throws -> Set<String> {
        let arguments = ["diff", "--name-only", "-z", "--no-renames"] + (staged ? ["--cached"] : []) + ["HEAD", "--"]
        return Set(GitParser.pathList(try await git(arguments, in: repository).stdoutText))
    }

    /// The files of the commit a rebase is replaying (`REBASE_HEAD`); none when it is not there.
    private func replayedFiles(in repository: URL) async throws -> Set<String> {
        guard let replayed = try await revision("REBASE_HEAD", in: repository) else { return [] }
        let arguments = ["diff-tree", "-r", "--root", "--no-commit-id", "--no-renames", "--name-only", "-z", replayed]
        return Set(GitParser.pathList(try await git(arguments, in: repository).stdoutText))
    }

    /// The files a stopped merge brings: changed from the merge base to `MERGE_HEAD`; read once per stop.
    private func broughtFiles(of operation: GitOperation, in repository: URL) async throws -> Set<String> {
        try await broughtFiles(key: operation.stopKey, incoming: operation.incomingCommit, in: repository)
    }

    private func broughtFiles(key: String, incoming: String, in repository: URL) async throws -> Set<String> {
        if let known = operationCache.brought(of: repository, key: key) { return known }
        guard let base = try await mergeBase("HEAD", incoming, in: repository) else { return [] }
        let printed = try await git(
            ["diff", "--name-only", "-z", "--no-renames", base, incoming, "--"],
            in: repository
        )
        let paths = Set(GitParser.pathList(printed.stdoutText))
        operationCache.setBrought(paths, of: repository, key: key)
        return paths
    }

    /// The files a merge brought as they are when Drakkar first reads its stop; `nil` when that failed.
    private func mergeSnapshot(key: String, incoming: String, in repository: URL) async -> OperationCache.Snapshot? {
        do {
            let brought = try await broughtFiles(key: key, incoming: incoming, in: repository)
            return try await snapshot(of: brought, in: repository)
        } catch {
            // Without it Abort names only the staged changes since the stop.
            Self.log.error("Snapshot of a stop failed: \(String(describing: error), privacy: .private)")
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
        try await git(operation.isMerge ? ["merge", "--abort"] : ["rebase", "--abort"], in: repository)
    }

    package func continueOperation(_ operation: GitOperation, in repository: URL) async throws -> GitOperation? {
        // Read again rather than trusted: the user may have edited a file back into conflict since.
        guard let current = try await operationInProgress(in: repository) else { return nil }
        try Self.requireSameStop(current, as: operation)
        if current.hasConflicts { throw GitError.unresolvedConflicts(paths: current.conflictedPaths) }
        // Only text files merged with markers and without any left are unmerged here: every other kind
        // counts as conflicted until `git add` or `git rm` in a terminal resolved it.
        if !current.unmergedPaths.isEmpty {
            try await git(["add"] + Self.pathspec(current.unmergedPaths), in: repository)
        }
        if current.isMerge {
            try await git(["commit", "--no-edit", "--quiet"], in: repository)
            return try await operationInProgress(in: repository)
        }
        let result = try await git(["rebase", "--continue"], in: repository, accepting: [0, 1])
        let after = try await operationInProgress(in: repository)
        // Exit status 1 is also a stop on the conflicts of a later commit: the rebase goes on, nothing failed.
        if !result.succeeded, after?.unmergedPaths.isEmpty ?? true {
            throw GitError.commandFailed(
                command: "rebase",
                status: result.status,
                message: Self.firstLine(result.stderrText)
            )
        }
        return after
    }

    /// Throws when what stopped is no longer what the user looked at.
    private static func requireSameStop(_ current: GitOperation, as seen: GitOperation) throws {
        guard current.isSameStop(as: seen) else { throw GitError.operationChanged(isMerge: seen.isMerge) }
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

    /// Reads git's state files; `nil` when no merge or rebase stopped.
    private func stoppedOperation(in repository: URL) async throws -> Stopped? {
        let paths = try await statePaths(in: repository)
        // A rebase that replays a merge stops with `MERGE_HEAD` as well: the rebase is what goes on.
        if let rebase = Self.rebase(in: paths[0], step: "msgnum", total: "end") { return rebase }
        if let rebase = Self.rebase(in: paths[1], step: "next", total: "last") { return rebase }
        guard FileManager.default.fileExists(atPath: paths[2]),
            let head = try await revision("MERGE_HEAD", in: repository)
        else { return nil }
        return Stopped(kind: .merge, incoming: head)
    }

    /// Where git keeps `rebase-merge`, `rebase-apply` and `MERGE_HEAD` for the working copy; asked once.
    private func statePaths(in repository: URL) async throws -> [String] {
        if let known = operationCache.statePaths(of: repository) { return known }
        let names = ["rebase-merge", "rebase-apply", "MERGE_HEAD"]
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
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return Stopped(
            kind: .rebase(step: read(step).flatMap(Int.init) ?? 0, total: read(total).flatMap(Int.init) ?? 0),
            headName: read("head-name"),
            origHead: read("orig-head"),
            incoming: read("onto") ?? ""
        )
    }
}
