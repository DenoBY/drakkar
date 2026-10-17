import DrakkarCore
import Foundation
import Synchronization

/// What ``CLIGitClient`` keeps between reads of a stopped merge or rebase, so a refresh while nothing
/// stopped costs no git call, and one while it waits does not read the refs again.
final class OperationCache: Sendable {
    /// What git says of a stop that does not change while it waits.
    struct Incoming: Sendable {
        /// The commits it was read for: the incoming one and the one being replayed.
        var key: String
        var name: String
        /// Files the merge or the replayed commit brings.
        var brought: Set<String>
    }

    /// Where git keeps the state files, by working copy: `rebase-merge`, `rebase-apply`, `MERGE_HEAD`.
    private let statePaths = Mutex<[String: [String]]>([:])
    private let incoming = Mutex<[String: Incoming]>([:])

    func statePaths(of repository: URL) -> [String]? {
        statePaths.withLock { $0[repository.path(percentEncoded: false)] }
    }

    func setStatePaths(_ paths: [String], of repository: URL) {
        statePaths.withLock { $0[repository.path(percentEncoded: false)] = paths }
    }

    func incoming(of repository: URL, key: String) -> Incoming? {
        incoming.withLock { $0[repository.path(percentEncoded: false)] }.flatMap { $0.key == key ? $0 : nil }
    }

    func setIncoming(_ value: Incoming, of repository: URL) {
        incoming.withLock { $0[repository.path(percentEncoded: false)] = value }
    }
}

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
        let incoming = try await incoming(of: stopped, branch: branch, in: repository)
        var conflicted: [String] = []
        var terminal: [String] = []
        for entry in entries {
            let state =
                entry.isContentConflict
                ? WorkTreeFile.textState(at: repository.appending(path: entry.path).path(percentEncoded: false))
                : .unreadable
            switch state {
            case .resolved: continue
            case .marked: conflicted.append(entry.path)
            case .unreadable:
                conflicted.append(entry.path)
                terminal.append(entry.path)
            }
        }
        let unmerged = entries.map(\.path)
        let staged = status.changes.filter(\.isStaged).flatMap { [$0.path] + ($0.oldPath.map { [$0] } ?? []) }
        var sinceStop = Set<String>()
        let stagedSinceStop = staged.filter {
            !incoming.brought.contains($0) && !unmerged.contains($0) && sinceStop.insert($0).inserted
        }
        return GitOperation(
            kind: stopped.kind,
            branch: branch,
            incoming: incoming.name,
            incomingCommit: stopped.incoming,
            origHead: stopped.origHead,
            headName: stopped.headName,
            unmergedPaths: unmerged,
            conflictedPaths: conflicted,
            terminalPaths: terminal,
            stagedSinceStop: stagedSinceStop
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
        // Only text files without markers are left unmerged here: every other kind counts as conflicted
        // until `git add` or `git rm` in a terminal resolved it.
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

    /// The name of what comes in and the files it brings, read again only when the commits change.
    private func incoming(of stopped: Stopped, branch: String?, in repository: URL) async throws
        -> OperationCache.Incoming
    {
        let replayed = stopped.kind == .merge ? nil : try await revision("REBASE_HEAD", in: repository)
        let key = [stopped.incoming, replayed ?? "", branch ?? ""].joined(separator: " ")
        if let known = operationCache.incoming(of: repository, key: key) { return known }
        let brought: [String]
        if let replayed {
            brought = GitParser.pathList(
                try await git(
                    ["diff-tree", "-r", "--root", "--no-commit-id", "--no-renames", "--name-only", "-z", replayed],
                    in: repository
                ).stdoutText
            )
        } else if stopped.kind == .merge, let base = try await mergeBase("HEAD", stopped.incoming, in: repository) {
            brought = GitParser.pathList(
                try await git(
                    ["diff", "--no-renames", "--name-only", "-z", base, stopped.incoming, "--"],
                    in: repository
                ).stdoutText
            )
        } else {
            brought = []
        }
        let name = GitOperation.incomingName(of: stopped.incoming, branch: branch, refs: try await refs(in: repository))
        let made = OperationCache.Incoming(key: key, name: name, brought: Set(brought))
        operationCache.setIncoming(made, of: repository)
        return made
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
