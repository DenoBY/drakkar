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

    @discardableResult
    package func accept(
        _ side: ConflictSide,
        paths: [String],
        of operation: GitOperation,
        in repository: URL
    ) async throws -> [ConflictChoiceOutcome] {
        let (stop, entries) = try await sameStop(as: operation, in: repository)
        let wanted = Set(paths)
        let chosen = entries.filter { wanted.contains($0.path) }
        let texts = chosen.filter { stop.conflictKinds[$0.path] == nil }.map(\.path)
        if !texts.isEmpty {
            let option = Self.gitSide(side, at: stop).checkoutOption
            try await git(["checkout", option] + Self.pathspec(texts), in: repository)
            try await git(["add"] + Self.pathspec(texts), in: repository)
        }
        var outcomes: [ConflictChoiceOutcome] = []
        var resolved = Set<String>()
        for entry in chosen where stop.conflictKinds[entry.path] != nil && !resolved.contains(entry.path) {
            guard let details = try await conflictDetails(entry.path, of: stop, in: repository) else { continue }
            resolved.formUnion(details.paths)
            let outcome = try await resolve(
                details,
                choosing: details.kind.choice(accepting: side),
                of: stop,
                in: repository
            )
            if outcome != .resolved { outcomes.append(outcome) }
        }
        return outcomes
    }

    package func conflictDetails(_ path: String, of operation: GitOperation, in repository: URL) async throws
        -> ConflictDetails?
    {
        let (stop, entries) = try await sameStop(as: operation, in: repository)
        guard let kind = stop.conflictKinds[path] else { return nil }
        let members: [UnmergedEntry]
        if case .fileAgainstLink = kind {
            members = entries.filter { stop.conflictKinds[$0.path] == kind }
        } else {
            members = entries.filter { $0.path == path }
        }
        guard !members.isEmpty else { return nil }
        let sides = try await sideContents(of: kind, entries: members, at: stop, in: repository)
        return ConflictDetails(
            kind: kind,
            entries: members,
            branch: sides.branch,
            incoming: sides.incoming,
            onDisk: try await conflictDisk(of: members, kind: kind, in: repository)
        )
    }

    @discardableResult
    package func resolve(
        _ details: ConflictDetails,
        choosing choice: ConflictChoice,
        of operation: GitOperation,
        in repository: URL
    ) async throws -> ConflictChoiceOutcome {
        let (stop, entries) = try await sameStop(as: operation, in: repository)
        let path = details.paths.first ?? ""
        guard details.kind.choices.contains(choice) else {
            throw GitError.commandFailed(command: "resolve", status: -1, message: "\(path) has no such choice")
        }
        let paths = Set(details.paths)
        guard Set(entries.filter { paths.contains($0.path) }) == Set(details.entries),
            try await conflictDisk(of: details.entries, kind: details.kind, in: repository) == details.onDisk
        else { throw GitError.changedOnDisk(path: path) }
        if choice == .keepFile, case .fileAgainstFolder(let name, _) = details.kind,
            !details.onDisk.folderRepositories.isEmpty
        {
            throw GitError.holdsRepository(folder: name)
        }
        return try await apply(choice, to: details, at: stop, in: repository)
    }

    /// Makes `choice` for the conflict of `details`, checked to be still as it was read.
    ///
    /// Whatever goes from the work tree goes to the Trash before git changes the index, and a moved-aside file
    /// takes its name only once the folder or link it stood against is gone from both: a failure halfway leaves
    /// nothing that cannot be brought back.
    private func apply(
        _ choice: ConflictChoice,
        to details: ConflictDetails,
        at stop: GitOperation,
        in repository: URL
    ) async throws -> ConflictChoiceOutcome {
        let path = details.paths.first ?? ""
        let lost = Set(details.losses(choosing: choice))
        switch (choice, details.kind) {
        case (.keep, .deletedOnOneSide(let deleting)):
            try await keep(path, from: deleting.other, at: stop, in: repository)
        case (.delete, _):
            try moveToTrash(path, in: repository)
            try await git(["rm", "--cached", "--quiet"] + Self.pathspec([path]), in: repository)
        case (.accept(let side), .submodule):
            return try await acceptSubmodule(side, of: details, at: stop, in: repository)
        case (.accept(let side), _):
            try await take(path, from: side, trashing: lost.contains(path), at: stop, in: repository)
        case (.keepFolder, _):
            try await remove(details.movedFile, in: repository)
        case (.keepLink, .fileAgainstLink(let name, let fileSide)):
            try await remove(details.movedFile, in: repository)
            try await take(name, from: fileSide.other, trashing: lost.contains(name), at: stop, in: repository)
        case (.keepFile, .fileAgainstFolder(let name, let fileSide)),
            (.keepFile, .fileAgainstLink(let name, let fileSide)):
            guard let file = details.movedFile else { break }
            try await keepFile(file, as: name, from: fileSide, at: stop, in: repository)
        default:
            break
        }
        return .resolved
    }

    /// Stages `path` as the work tree holds it; with nothing there, `side`'s version, which kept it.
    private func keep(_ path: String, from side: ConflictSide, at stop: GitOperation, in repository: URL) async throws {
        if !Self.exists(path, in: repository) { try await checkOut(path, from: side, at: stop, in: repository) }
        try await git(["add"] + Self.pathspec([path]), in: repository)
    }

    /// Moves the folder or link `name` to the Trash and takes it out of the index, then gives the file `file`
    /// git moved aside, `side`'s, its name back and stages it.
    private func keepFile(
        _ file: String,
        as name: String,
        from side: ConflictSide,
        at stop: GitOperation,
        in repository: URL
    ) async throws {
        if !Self.exists(file, in: repository) { try await checkOut(file, from: side, at: stop, in: repository) }
        try moveToTrash(name, in: repository)
        try await git(["rm", "-r", "--cached", "--quiet", "--ignore-unmatch"] + Self.pathspec([name]), in: repository)
        do {
            try FileManager.default.moveItem(at: repository.appending(path: file), to: repository.appending(path: name))
        } catch {
            throw GitError.commandFailed(command: "move", status: -1, message: "\(file): \(error.localizedDescription)")
        }
        try await git(["rm", "--cached", "--quiet"] + Self.pathspec([file]), in: repository)
        try await git(["add"] + Self.pathspec([name]), in: repository)
    }

    /// Takes `side`'s version of `path`: checked out and staged; with `trashing`, what the work tree holds goes to
    /// the Trash first.
    private func take(
        _ path: String,
        from side: ConflictSide,
        trashing: Bool,
        at stop: GitOperation,
        in repository: URL
    ) async throws {
        if trashing { try moveToTrash(path, in: repository) }
        try await checkOut(path, from: side, at: stop, in: repository)
        try await git(["add"] + Self.pathspec([path]), in: repository)
    }

    /// Writes `side`'s version of the unmerged `path` to the work tree.
    private func checkOut(_ path: String, from side: ConflictSide, at stop: GitOperation, in repository: URL)
        async throws
    {
        try await git(["checkout", Self.gitSide(side, at: stop).checkoutOption] + Self.pathspec([path]), in: repository)
    }

    /// Moves `path` to the Trash, when anything is there, and takes it out of the index.
    private func remove(_ path: String?, in repository: URL) async throws {
        guard let path else { return }
        try moveToTrash(path, in: repository)
        try await git(["rm", "--cached", "--quiet"] + Self.pathspec([path]), in: repository)
    }

    /// Moves what is at `path` in the work tree to the Trash; nothing there, nothing happens.
    private func moveToTrash(_ path: String, in repository: URL) throws {
        guard Self.exists(path, in: repository) else { return }
        do {
            try trash(repository.appending(path: path))
        } catch {
            throw GitError.trashFailed(path: path, message: error.localizedDescription)
        }
    }

    /// Records `side`'s commit for the submodule of `details`, and moves its folder there when nothing in it
    /// would be lost.
    ///
    /// `checkout --theirs` leaves a submodule unmerged without a word: only the index entry resolves it.
    private func acceptSubmodule(
        _ side: ConflictSide,
        of details: ConflictDetails,
        at stop: GitOperation,
        in repository: URL
    ) async throws -> ConflictChoiceOutcome {
        guard let entry = details.entries.first else { return .resolved }
        let commit = entry.object(at: side.stage(at: stop))
        try await git(["update-index", "--cacheinfo", "160000,\(commit),\(entry.path)"], in: repository)
        let disk = details.onDisk
        guard let head = disk.submoduleHead else { return .submoduleLeft(path: entry.path, reason: .notCheckedOut) }
        if head == commit { return .resolved }
        if disk.submoduleChanged { return .submoduleLeft(path: entry.path, reason: .changed) }
        guard entry.stageObjects.contains(head) else { return .submoduleLeft(path: entry.path, reason: .ownCommits) }
        let folder = repository.appending(path: entry.path, directoryHint: .isDirectory)
        let has = try await git(["cat-file", "-e", commit + "^{commit}"], in: folder, accepting: [0, 1, 128])
        guard has.succeeded else { return .submoduleLeft(path: entry.path, reason: .missingCommit) }
        try await git(["checkout", "--quiet", "--detach", commit, "--"], in: folder)
        return .resolved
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
