import DrakkarCore
import Foundation

extension CLIGitClient {
    /// git's own name for a side of a stopped merge or rebase.
    enum GitSide: Equatable {
        /// Stage 2, HEAD's side.
        case ours
        /// Stage 3.
        case theirs

        /// The option of `git checkout` that takes this side's version.
        var checkoutOption: String {
            switch self {
            case .ours: "--ours"
            case .theirs: "--theirs"
            }
        }
    }

    /// git's name for `side` at `stop`, by the stage ``ConflictSide/stage(at:)`` gives it.
    static func gitSide(_ side: ConflictSide, at stop: GitOperation) -> GitSide {
        side.stage(at: stop) == 2 ? .ours : .theirs
    }

    /// What our and their side did to the file of `entry`, as its status code tells.
    static func gitChanges(of entry: UnmergedEntry) -> (ours: ConflictChange, theirs: ConflictChange) {
        switch entry.code {
        case "AA": (.added, .added)
        case "DU": (.deleted, .modified)
        case "UD": (.modified, .deleted)
        // Added by one side alone: the other has no file of that name, as after a rename the other side
        // deleted.
        case "AU": (.added, .deleted)
        case "UA": (.deleted, .added)
        case "DD": (.deleted, .deleted)
        default: (.modified, .modified)
        }
    }

    /// The file of `entry` with its sides named as Drakkar names them at `stop`.
    static func unmergedFile(_ entry: UnmergedEntry, at stop: GitOperation) -> UnmergedFile {
        let changes = gitChanges(of: entry)
        func change(on side: ConflictSide) -> ConflictChange {
            switch gitSide(side, at: stop) {
            case .ours: changes.ours
            case .theirs: changes.theirs
            }
        }
        return UnmergedFile(path: entry.path, branch: change(on: .branch), incoming: change(on: .incoming))
    }

    package func startMerge(_ target: String, in repository: URL) async throws -> OperationStart {
        try await start(["merge", "--no-ff", "--no-commit", "--no-autostash", "--quiet", target], in: repository)
    }

    package func startRebase(onto target: String, in repository: URL) async throws -> OperationStart {
        try await start(["rebase", "--no-autostash", "--quiet", target], in: repository)
    }

    /// Exit statuses of a merge or rebase that went through, stopped or was refused: 1 for conflicts and for
    /// a rebase's refusal, 2 for a merge's refusal, 128 for git's fatal errors.
    private static let startStatuses: Set<Int32> = [0, 1, 2, 128]

    /// Runs the merge or rebase that `arguments` start and reads what came of it.
    private func start(_ arguments: [String], in repository: URL) async throws -> OperationStart {
        if let kind = try await stoppedKind(in: repository) {
            throw kind == .merge ? GitError.mergeInProgress : GitError.rebaseInProgress
        }
        let result = try await git(arguments, in: repository, accepting: Self.startStatuses)
        // A stop, not the exit status, tells a merge or rebase that waits from a refusal: a rebase exits 1 for
        // both, and a merge without its commit stops even when it merged cleanly.
        if let stop = try await operationInProgress(in: repository) { return .stopped(stop) }
        guard result.succeeded else {
            throw GitError.commandFailed(
                command: arguments[0],
                status: result.status,
                message: Self.firstLine(result.stderrText),
                output: result.stderrText
            )
        }
        return .finished
    }

    package func unmergedFiles(of operation: GitOperation, in repository: URL) async throws -> [UnmergedFile] {
        Self.distinct(try await status(in: repository).unmerged).map { Self.unmergedFile($0, at: operation) }
    }

    package func accept(
        _ side: ConflictSide,
        paths: [String],
        of operation: GitOperation,
        in repository: URL
    ) async throws {
        let (stop, entries) = try await sameStop(as: operation, in: repository)
        let wanted = Set(paths)
        let files = entries.filter { wanted.contains($0.path) }.map { Self.unmergedFile($0, at: stop) }
        let kept = files.filter { $0.change(on: side) != .deleted }.map(\.path)
        let removed = files.filter { $0.change(on: side) == .deleted }.map(\.path)
        if !kept.isEmpty {
            let option = Self.gitSide(side, at: stop).checkoutOption
            try await git(["checkout", option] + Self.pathspec(kept), in: repository)
            try await git(["add"] + Self.pathspec(kept), in: repository)
        }
        if !removed.isEmpty {
            try await git(["rm", "--quiet"] + Self.pathspec(removed), in: repository)
        }
    }

    package func workTreeContents(_ path: String, in repository: URL) async -> Data? {
        WorkTreeFile.contents(at: repository.appending(path: path).path(percentEncoded: false))
    }

    package func resolve(
        _ path: String,
        with contents: Data,
        replacing onDisk: Data?,
        of operation: GitOperation,
        in repository: URL
    ) async throws {
        _ = try await sameStop(as: operation, in: repository)
        let replaced: Bool
        do {
            let file = repository.appending(path: path).path(percentEncoded: false)
            replaced = try WorkTreeFile.replace(with: contents, expecting: onDisk, at: file)
        } catch {
            throw GitError.commandFailed(
                command: "write",
                status: (error as? POSIXError)?.code.rawValue ?? -1,
                message: "\(path): \(error.localizedDescription)"
            )
        }
        guard replaced else { throw GitError.changedOnDisk(path: path) }
        try await git(["add"] + Self.pathspec([path]), in: repository)
    }

    /// The stop in progress in `repository` and its unmerged entries, once it is checked to be `seen`.
    private func sameStop(as seen: GitOperation, in repository: URL) async throws -> (GitOperation, [UnmergedEntry]) {
        let status = try await status(in: repository)
        guard let current = try await operationInProgress(in: repository, status: status) else {
            throw GitError.operationChanged(isMerge: seen.isMerge)
        }
        try Self.requireSameStop(current, as: seen)
        return (current, Self.distinct(status.unmerged))
    }

    /// `entries` with one entry per path.
    private static func distinct(_ entries: [UnmergedEntry]) -> [UnmergedEntry] {
        var seen = Set<String>()
        return entries.filter { seen.insert($0.path).inserted }
    }
}
