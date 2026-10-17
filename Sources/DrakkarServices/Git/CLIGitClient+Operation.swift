import DrakkarCore
import Foundation

extension CLIGitClient {
    /// What git's state files say stopped, before the work tree is looked at.
    private struct Stopped {
        var kind: GitOperation.Kind
        /// The branch a rebase runs on; a merge's is the checked-out one.
        var branch: String?
        /// `MERGE_HEAD`, or the commit a rebase replays onto.
        var incoming: String
    }

    package func operationInProgress(in repository: URL) async throws -> GitOperation? {
        guard let stopped = try await stoppedOperation(in: repository) else { return nil }
        let status = try await status(in: repository)
        var seen = Set<String>()
        let unmerged = status.changes.filter { $0.kind == .conflicted }.map(\.path).filter { seen.insert($0).inserted }
        let branch = stopped.branch ?? status.branch
        return GitOperation(
            kind: stopped.kind,
            branch: branch,
            incoming: GitOperation.incomingName(
                of: stopped.incoming,
                branch: branch,
                refs: try await refs(in: repository)
            ),
            unmergedPaths: unmerged,
            conflictedPaths: Self.markedPaths(unmerged, in: repository)
        )
    }

    package func abort(_ operation: GitOperation, in repository: URL) async throws {
        guard let stopped = try await stoppedOperation(in: repository) else { return }
        try Self.requireSameKind(stopped.kind, as: operation)
        try await git(operation.isMerge ? ["merge", "--abort"] : ["rebase", "--abort"], in: repository)
    }

    package func continueOperation(_ operation: GitOperation, in repository: URL) async throws -> GitOperation? {
        // Read again rather than trusted: the user may have edited a file back into conflict since.
        guard let current = try await operationInProgress(in: repository) else { return nil }
        try Self.requireSameKind(current.kind, as: operation)
        if current.hasConflicts { throw GitError.unresolvedConflicts(paths: current.conflictedPaths) }
        if !current.unmergedPaths.isEmpty {
            // `add -A` also records a side's deletion.
            try await git(["add", "--all"] + Self.pathspec(current.unmergedPaths), in: repository)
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

    /// Throws when the stopped operation is not of the kind the user acted on.
    private static func requireSameKind(_ kind: GitOperation.Kind, as operation: GitOperation) throws {
        switch (kind, operation.isMerge) {
        case (.merge, false): throw GitError.mergeInProgress
        case (.rebase, true): throw GitError.rebaseInProgress
        default: break
        }
    }

    /// Reads git's state files; `nil` when no merge or rebase stopped.
    private func stoppedOperation(in repository: URL) async throws -> Stopped? {
        let names = ["rebase-merge", "rebase-apply", "MERGE_HEAD"]
        let printed = try await git(["rev-parse"] + names.flatMap { ["--git-path", $0] }, in: repository)
        let paths = printed.stdoutText.split(whereSeparator: \.isNewline).map { line in
            // Printed relative to the working directory when the git directory is inside it.
            line.hasPrefix("/") ? String(line) : repository.appending(path: String(line)).path(percentEncoded: false)
        }
        guard paths.count == names.count else {
            throw GitError.commandFailed(command: "rev-parse", status: 0, message: "unexpected output")
        }
        // A rebase that replays a merge stops with `MERGE_HEAD` as well: the rebase is what goes on.
        if let rebase = Self.rebase(in: paths[0], step: "msgnum", total: "end") { return rebase }
        if let rebase = Self.rebase(in: paths[1], step: "next", total: "last") { return rebase }
        guard FileManager.default.fileExists(atPath: paths[2]),
            let head = try await revision("MERGE_HEAD", in: repository)
        else { return nil }
        return Stopped(kind: .merge, branch: nil, incoming: head)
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
        let headName = read("head-name")
        let branch = headName.flatMap { $0.hasPrefix("refs/heads/") ? String($0.dropFirst("refs/heads/".count)) : nil }
        return Stopped(
            kind: .rebase(step: read(step).flatMap(Int.init) ?? 0, total: read(total).flatMap(Int.init) ?? 0),
            branch: branch,
            incoming: read("onto") ?? ""
        )
    }
}
