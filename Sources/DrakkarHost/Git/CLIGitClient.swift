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

/// `GitClient` that runs the `git` command line through a `ProcessRunner`: the host's git, which its
/// clients reach through `git.*` calls.
package struct CLIGitClient: GitClient {
    /// Limit for commands that talk to a remote.
    static let networkTimeout: Duration = .seconds(120)

    let runner: any ProcessRunner
    /// Where a choice that resolves a conflict moves what it removes from the work tree.
    let trash: Trash
    let log: DrakkarLog
    /// What git runs with, on top of its own, when it talks to a remote from a repository, or with `nil` from none.
    let remoteEnvironment: @Sendable (_ repository: URL?) async -> [String: String]
    /// What reads of a stopped merge or rebase keep between refreshes; copies of the client share it.
    let operationCache = OperationCache()

    /// Moves an item of the work tree to the Trash.
    package typealias Trash = @Sendable (URL) throws -> Void

    /// A Trash that takes nothing: a choice that would remove an item fails with `GitError.trashFailed`.
    package static let noTrash: Trash = { _ in throw CocoaError(.featureUnsupported) }

    /// Creates a client that starts `git` (looked up in `PATH`) through `runner`, moves what a conflict's
    /// choice removes to `trash`, reaches remotes with `remoteEnvironment` and writes what went wrong to `log`.
    package init(
        runner: any ProcessRunner,
        trash: @escaping Trash = noTrash,
        log: DrakkarLog = .silent,
        remoteEnvironment: @escaping @Sendable (_ repository: URL?) async -> [String: String] = { _ in [:] }
    ) {
        self.runner = runner
        self.trash = trash
        self.log = log
        self.remoteEnvironment = remoteEnvironment
    }

    // MARK: - Running git

    /// Runs git in `repository` and throws on an exit status outside `accepting`.
    @discardableResult
    func git(
        _ arguments: [String],
        in repository: URL,
        input: Data? = nil,
        timeout: Duration? = nil,
        accepting: Set<Int32> = [0],
        environment: [String: String] = [:]
    ) async throws -> ProcessResult {
        let indexCopy = Self.refreshesIndex(arguments) ? IndexCopy(of: repository) : nil
        defer { indexCopy?.remove() }
        let own = indexCopy.map { ["GIT_INDEX_FILE": $0.file.path(percentEncoded: false)] } ?? [:]
        let request = gitRequest(
            arguments,
            in: repository,
            input: input,
            timeout: timeout,
            environment: own.merging(environment) { _, given in given }
        )
        let result: ProcessResult
        do {
            result = try await runner.run(request)
        } catch {
            throw Self.gitError(error, arguments)
        }
        guard accepting.contains(result.status) else {
            let command = Self.commandName(arguments)
            let stderr = Self.firstLine(result.stderrText)
            // Without a reason the message stays empty: the store names the command and its exit status.
            let stdout = Self.refusingOnStdout.contains(command) ? Self.lastLine(result.stdoutText) : ""
            let error = GitError.commandFailed(
                command: command,
                status: result.status,
                message: Self.tail(stderr.isEmpty ? stdout : stderr),
                output: Self.tail(result.stderrText)
            )
            // Many runs fail by design, as probes do: a caller that needs the command logs its failure itself.
            log.info("git \(command) failed with exit status \(result.status)", detail: Self.tail(result.stderrText))
            throw error
        }
        return result
    }

    /// Whether git run with `arguments` may rewrite the index to refresh its stat data despite
    /// `GIT_OPTIONAL_LOCKS`: porcelain `git diff` does, and runs on an ``IndexCopy``.
    static func refreshesIndex(_ arguments: [String]) -> Bool {
        commandName(arguments) == "diff" && !arguments.contains("--no-index")
    }

    /// How many times a command that writes the index runs while another git holds `index.lock`, and the pause
    /// between: two seconds in all.
    static let indexLockTries = 40
    static let indexLockPause = Duration.milliseconds(50)

    /// Runs git that writes the index, again while another git holds `index.lock` for a moment.
    ///
    /// The user's git, or an editor's, can hold the lock right when a choice needs it: their `git diff` takes it
    /// to refresh stale stat data, as right after a merge stops, whatever `GIT_OPTIONAL_LOCKS` says. Only for a
    /// command that takes the lock before it changes anything, so a refused run left nothing to undo.
    @discardableResult
    func gitWritingIndex(_ arguments: [String], in repository: URL) async throws -> ProcessResult {
        for _ in 1..<Self.indexLockTries {
            do {
                return try await git(arguments, in: repository)
            } catch GitError.commandFailed(_, _, let message, _) where message.contains("index.lock") {
                try await Task.sleep(for: Self.indexLockPause)
            }
        }
        return try await git(arguments, in: repository)
    }

    /// Runs git with `arguments` that talk to a remote, with ``remoteEnvironment``, and throws on an exit status outside
    /// `accepting`.
    @discardableResult
    func remoteGit(_ arguments: [String], in repository: URL, accepting: Set<Int32> = [0]) async throws
        -> ProcessResult
    {
        // Git's words in English: a failed fetch and a refused push are read from stderr.
        let english = ["LC_ALL": "C"]
        return try await git(
            arguments,
            in: repository,
            timeout: Self.networkTimeout,
            accepting: accepting,
            environment: english.merging(await remoteEnvironment(repository)) { _, own in own }
        )
    }

    /// Bytes of git's words a failure keeps: a hook that prints megabytes would not fit the answer.
    static let failureTextLimit = 64 * 1024

    /// The end of `text`, where git says what failed, within ``failureTextLimit`` bytes; a cut text starts with `…`.
    static func tail(_ text: String) -> String {
        guard text.utf8.count > failureTextLimit else { return text }
        // Starts at a whole character: the bytes that continue one cut in two are dropped.
        let bytes = text.utf8.suffix(failureTextLimit - 3).drop { $0 & 0b1100_0000 == 0b1000_0000 }
        return "…" + (String(bytes: Array(bytes), encoding: .utf8) ?? "")
    }

    /// The request that runs git with `arguments` in `repository`.
    func gitRequest(
        _ arguments: [String],
        in repository: URL,
        input: Data? = nil,
        timeout: Duration? = nil,
        environment: [String: String] = [:]
    ) -> ProcessRequest {
        let base = [
            // No credential prompt: there is no terminal to answer it, the command would hang.
            "GIT_TERMINAL_PROMPT": "0",
            // Merges and rebases must never wait for an editor.
            "GIT_EDITOR": "true",
            // Background status calls must not take index.lock from the user's own git; `diff` ignores it
            // and runs on an `IndexCopy`.
            "GIT_OPTIONAL_LOCKS": "0",
        ]
        return ProcessRequest(
            executable: "git",
            arguments: GitOptions.config + arguments,
            currentDirectory: repository,
            environment: base.merging(environment) { _, own in own },
            input: input,
            timeout: timeout
        )
    }

    /// `error` from running git with `arguments`, as a `GitError` when it is the runner's.
    static func gitError(_ error: any Error, _ arguments: [String]) -> any Error {
        switch error {
        case ProcessError.executableNotFound: GitError.gitNotFound
        case ProcessError.timedOut: GitError.timedOut(command: commandName(arguments))
        case ProcessError.launchFailed(_, let reason):
            GitError.commandFailed(command: commandName(arguments), status: -1, message: reason)
        default: error
        }
    }

    private static func commandName(_ arguments: [String]) -> String {
        arguments.first { !$0.hasPrefix("-") } ?? "git"
    }

    /// Commands that give the reason of a refusal on stdout only, after the status they print: `commit` ends
    /// "On branch main …" with "nothing to commit, working tree clean".
    private static let refusingOnStdout: Set<String> = ["commit"]

    static func firstLine(_ text: String) -> String {
        messageLines(text).first ?? ""
    }

    private static func lastLine(_ text: String) -> String {
        messageLines(text).last ?? ""
    }

    private static func messageLines(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline)
            .map { $0.trimming(.whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("hint:") }
    }

    static func trimmed(_ result: ProcessResult) -> String {
        result.stdoutText.trimming(.whitespacesAndNewlines)
    }

    /// Ends options so paths starting with `-` are not read as flags, and marks each path literal.
    ///
    /// Only for commands that take pathspecs: `check-ignore` and `diff --no-index` read `:(literal)` as part
    /// of the file name.
    static func pathspec(_ paths: [String]) -> [String] {
        paths.isEmpty ? [] : ["--"] + paths.map(literal)
    }

    /// Paths a command takes on its command line; past them they go in a pathspec file, as the system starts
    /// no program with thousands of arguments.
    static let pathsOnCommandLine = 1000

    /// Runs a git command that reads `--pathspec-from-file` (add, commit, restore, rm) with `paths` as literal
    /// pathspecs: on the command line while there are few, from a file of its own while there are many.
    @discardableResult
    func git(
        _ arguments: [String],
        paths: [String],
        in repository: URL,
        input: Data? = nil
    ) async throws -> ProcessResult {
        guard paths.count > Self.pathsOnCommandLine else {
            return try await git(arguments + Self.pathspec(paths), in: repository, input: input)
        }
        let folder = FileManager.default.temporaryDirectory.appending(
            path: "drakkar-pathspec-\(UUID().uuidString)",
            directoryHint: .isDirectory
        )
        let file = folder.appending(path: "paths", directoryHint: .notDirectory)
        // The paths name the user's files: a folder of its own, 0700, and the file 0600, made by this call alone.
        do {
            guard mkdir(folder.path(percentEncoded: false), 0o700) == 0 else { throw Descriptor.lastError }
            let descriptor = open(file.path(percentEncoded: false), O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
            guard descriptor >= 0 else { throw Descriptor.lastError }
            try Descriptor(descriptor).writeAll(Data(paths.map { Self.literal($0) + "\0" }.joined().utf8))
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw GitError.commandFailed(
                command: arguments.first ?? "git",
                status: -1,
                message: ErrorText.of(error)
            )
        }
        defer { try? FileManager.default.removeItem(at: folder) }
        return try await git(
            arguments + ["--pathspec-from-file=\(file.path(percentEncoded: false))", "--pathspec-file-nul"],
            in: repository,
            input: input
        )
    }

    /// A path git matches as it is: `routes/[id].ts` must not also match `routes/d.ts`.
    ///
    /// Per path rather than `GIT_LITERAL_PATHSPECS`, which the user's hooks would inherit, so that their own
    /// `git diff -- '*.swift'` would match nothing.
    static func literal(_ path: String) -> String {
        ":(literal)\(path)"
    }

    // MARK: - Repository

    package func repositoryRoot(containing folder: URL) async throws -> URL? {
        let result = try await git(["rev-parse", "--show-toplevel"], in: folder, accepting: [0, 128])
        guard result.succeeded else { return nil }
        return URL(filePath: Self.trimmed(result), directoryHint: .isDirectory)
    }

    package func initRepository(at folder: URL) async throws {
        try await git(["init", "--quiet"], in: folder)
    }

    package func hasCommits(in repository: URL) async throws -> Bool {
        try await git(["rev-parse", "--verify", "--quiet", "HEAD"], in: repository, accepting: [0, 1]).succeeded
    }

    /// The tree of an empty repository, the base of diffs before the first commit, in the repository's own
    /// hash (SHA-1 or SHA-256).
    func emptyTree(in repository: URL) async throws -> String {
        Self.trimmed(try await git(["hash-object", "-t", "tree", "--stdin"], in: repository, input: Data()))
    }

    package func gitPath(_ path: String, in repository: URL) async throws -> URL {
        let printed = Self.trimmed(try await git(["rev-parse", "--git-path", path], in: repository))
        // Printed relative to the working directory when the git directory is inside it.
        return printed.hasPrefix("/") ? URL(filePath: printed) : repository.appending(path: printed)
    }

    // MARK: - Status and diff

    package func status(in repository: URL) async throws -> StatusSnapshot {
        GitParser.status(try await git(GitOutput.statusArguments, in: repository).stdoutText)
    }

    package func diff(
        _ target: DiffTarget,
        paths: [String],
        contextLines: Int,
        in repository: URL
    ) async throws -> [FileDiff] {
        let format = GitOutput.unifiedDiffArguments(contextLines: contextLines)
        var diffs = GitParser.unifiedDiff(try await diffOutput(target, format: format, paths: paths, in: repository))
        try await markBinariesWithoutPatch(&diffs, of: target, in: repository)
        return diffs
    }

    /// Marks binary the files git printed no patch for: a binary renamed or copied unchanged, or with only its mode
    /// changed, has no `Binary files` line, and only numstat tells it from text.
    private func markBinariesWithoutPatch(_ diffs: inout [FileDiff], of target: DiffTarget, in repository: URL)
        async throws
    {
        let unsure = diffs.indices.filter { diffs[$0].hunks.isEmpty && diffs[$0].unreadable == nil }
        guard !unsure.isEmpty else { return }
        // Both sides of a rename: numstat finds it only with both in the pathspec.
        let paths = Set(unsure.flatMap { [diffs[$0].change.path] + (diffs[$0].change.oldPath.map { [$0] } ?? []) })
        let stats = try await numstat(target, paths: Array(paths), in: repository)
        let binary = Set(stats.filter(\.isBinary).map(\.path))
        for index in unsure where binary.contains(diffs[index].change.path) { diffs[index].unreadable = .binary }
    }

    package func numstat(_ target: DiffTarget, paths: [String], in repository: URL) async throws -> [DiffStat] {
        GitParser.numstat(
            try await diffOutput(target, format: GitOutput.numstatArguments, paths: paths, in: repository)
        )
    }

    package func changedFiles(_ target: DiffTarget, in repository: URL) async throws -> [FileChange] {
        GitParser.changedFiles(
            try await diffOutput(target, format: GitOutput.changedFilesArguments, paths: [], in: repository)
        )
    }

    /// Runs the diff of `target`.
    ///
    /// `diff` and `show` read no pathspec file: past ``pathsOnCommandLine`` paths the diff runs a batch of them at
    /// a time, in the order git sorts them, and their output is joined.
    private func diffOutput(
        _ target: DiffTarget,
        format: [String],
        paths: [String],
        in repository: URL
    ) async throws -> String {
        guard paths.count > Self.pathsOnCommandLine else {
            return try await diffOutput(target, format: format, batch: paths, in: repository)
        }
        let sorted = paths.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
        var output = ""
        for start in stride(from: 0, to: sorted.count, by: Self.pathsOnCommandLine) {
            let batch = Array(sorted[start..<min(start + Self.pathsOnCommandLine, sorted.count)])
            output += try await diffOutput(target, format: format, batch: batch, in: repository)
        }
        return output
    }

    /// Runs the diff of `target` for paths that fit the command line.
    ///
    /// `--merge-base` refuses a base that shares several merge bases with `HEAD` (criss-cross merges);
    /// the diff then starts at the one `git merge-base` picks, as `git diff base...HEAD` does.
    private func diffOutput(
        _ target: DiffTarget,
        format: [String],
        batch paths: [String],
        in repository: URL
    ) async throws -> String {
        let arguments = try await diffArguments(target, format: format, in: repository)
        do {
            return try await git(arguments + Self.pathspec(paths), in: repository).stdoutText
        } catch GitError.commandFailed(let command, let status, let message, let output)
            where message.contains("multiple merge bases")
        {
            let base: String
            let tip: [String]
            switch target {
            case .sinceMergeBase(let named): (base, tip) = (named, [])
            case .committedSinceMergeBase(let named): (base, tip) = (named, ["HEAD"])
            default: throw GitError.commandFailed(command: command, status: status, message: message, output: output)
            }
            guard let fork = try await mergeBase(base, "HEAD", in: repository) else {
                throw GitError.commandFailed(command: command, status: status, message: message, output: output)
            }
            return try await git(["diff"] + format + [fork] + tip + Self.pathspec(paths), in: repository).stdoutText
        }
    }

    /// The diff command for `target` with `format` options, without paths.
    func diffArguments(_ target: DiffTarget, format: [String], in repository: URL) async throws -> [String] {
        switch target {
        case .workingTree:
            let base = try await hasCommits(in: repository) ? "HEAD" : try await emptyTree(in: repository)
            return ["diff"] + format + [base]
        case .sinceMergeBase(let base):
            return ["diff"] + format + ["--merge-base", base]
        case .committedSinceMergeBase(let base):
            return ["diff"] + format + ["--merge-base", base, "HEAD"]
        case .commit(let commit):
            // `--diff-merges=first-parent` keeps a merge commit as one plain diff.
            return ["show", "--format=", "--diff-merges=first-parent"] + format + [commit]
        case .commitAgainst(let commit, let parent):
            return ["diff"] + format + [parent, commit]
        case .staged(let base):
            return ["diff", "--cached"] + format + [base]
        case .unstaged:
            return ["diff"] + format
        }
    }

    package func mergeBase(_ first: String, _ second: String, in repository: URL) async throws -> String? {
        let result = try await git(["merge-base", first, second], in: repository, accepting: [0, 1])
        return result.succeeded ? Self.trimmed(result) : nil
    }

    package func commitCount(_ revisions: String, in repository: URL) async throws -> Int {
        // `--` keeps a revision that is also a file name from being read as a path.
        Int(Self.trimmed(try await git(["rev-list", "--count", revisions, "--"], in: repository))) ?? 0
    }

    // MARK: - History

    package func log(_ query: LogQuery, in repository: URL) async throws -> [Commit] {
        GitParser.log(try await git(Self.logArguments(query), in: repository).stdoutText)
    }

    static func logArguments(_ query: LogQuery) -> [String] {
        // `log.showSignature` in the user's config would mix gpg output into the records.
        var arguments = ["log"] + GitParser.logArguments + ["--no-show-signature", "--no-color"]
        arguments += ["--max-count=\(query.limit)", "--skip=\(query.skip)"]
        if let author = query.author {
            arguments += ["--fixed-strings", "--author=\(author)"]
        }
        if let since = query.since {
            arguments.append("--since=@\(Int(since.timeIntervalSince1970))")
        }
        if let until = query.until {
            arguments.append("--until=@\(Int(until.timeIntervalSince1970))")
        }
        switch query.scope {
        case .head:
            arguments.append("HEAD")
        case .all:
            // The stash's WIP commits are not history; --exclude must come before --all.
            arguments += ["--exclude=refs/stash", "--all"]
        case .revisions(let revisions):
            arguments += revisions
        }
        // Always end with `--` so a revision named like a file is not read as a path.
        return arguments + ["--"] + query.paths.map(literal)
    }

    package func refs(in repository: URL) async throws -> [BranchRef] {
        GitParser.branchRefs(try await git(GitParser.branchRefArguments, in: repository).stdoutText)
    }

    package func fileContents(_ path: String, at revision: Revision, in repository: URL) async throws -> Data? {
        try await blob(path, at: revision, filtered: false, in: repository)
    }

    package func fileContents(_ path: String, at revision: Revision, in repository: URL, readingAtMost limit: Int)
        async throws -> Data?
    {
        let object = Self.object(path, at: revision)
        let exists = try await git(["cat-file", "-e", object], in: repository, accepting: [0, 1, 128])
        guard exists.succeeded else { return nil }
        var data = Data()
        var status: Int32 = 0
        var stderr = Data()
        do {
            // Ending the stream once enough came stops git: a large blob is never read whole.
            for try await event in runner.stream(gitRequest(["cat-file", "blob", object], in: repository)) {
                switch event {
                case .stdout(let piece):
                    data.append(piece)
                    if data.count >= limit { return Data(data.prefix(limit)) }
                case .stderr(let piece): stderr.append(piece)
                case .exited(let code): status = code
                }
            }
        } catch {
            throw Self.gitError(error, ["cat-file"])
        }
        guard status == 0 else {
            throw GitError.commandFailed(
                command: "cat-file",
                status: status,
                message: Self.tail(Self.firstLine(String(bytes: stderr, encoding: .utf8) ?? ""))
            )
        }
        return data
    }

    package func checkoutContents(_ path: String, at revision: Revision, in repository: URL) async throws -> Data? {
        try await blob(path, at: revision, filtered: true, in: repository)
    }

    /// The name git gives the blob of `path` at `revision`.
    static func object(_ path: String, at revision: Revision) -> String {
        switch revision {
        case .index: ":\(path)"
        case .ref(let ref): "\(ref):\(path)"
        case .stage(let stage): ":\(stage):\(path)"
        }
    }

    /// Reads a blob; `filtered` runs it through the path's eol and smudge filters, as a checkout does.
    private func blob(_ path: String, at revision: Revision, filtered: Bool, in repository: URL) async throws
        -> Data?
    {
        let object = Self.object(path, at: revision)
        let exists = try await git(["cat-file", "-e", object], in: repository, accepting: [0, 1, 128])
        guard exists.succeeded else { return nil }
        return try await git(["cat-file", filtered ? "--filters" : "blob", object], in: repository).stdout
    }

    // MARK: - Changes

    package func commit(message: String, paths: [String], amend: Bool, in repository: URL) async throws -> String {
        var arguments = ["commit", "--quiet", "--file=-"]
        if amend { arguments.append("--amend") }
        // The merge commit takes the whole index; any other commit only the chosen paths.
        var committed: [String] = []
        if paths.isEmpty {
            if amend { arguments.append("--only") }
        } else {
            let status = try await status(in: repository)
            try refuseConflictMarkers(in: paths, status: status, repository: repository)
            let stop = try await stoppedKind(in: repository)
            let merging = stop == .merge || stop == .cherryPick
            if merging {
                // git refuses a partial commit during a merge or a cherry-pick; its commit takes the whole index,
                // so it goes ahead only when the chosen paths cover everything the stop staged.
                let staged = status.changes.filter { $0.isStaged || $0.kind == .conflicted }
                    .flatMap { [$0.path] + ($0.oldPath.map { [$0] } ?? []) }
                guard Set(staged).isSubset(of: paths) else { throw stop?.inProgressError ?? GitError.mergeInProgress }
            }
            // `commit -- <paths>` refuses untracked paths, and `add -A` also records deletions.
            try await git(["add", "--all"], paths: paths, in: repository)
            if !merging { committed = paths }
        }
        try await git(arguments, paths: committed, in: repository, input: Data(message.utf8))
        return Self.trimmed(try await git(["rev-parse", "HEAD"], in: repository))
    }

    /// Throws when an unmerged path among `paths` still holds conflict markers: `add` would mark it
    /// resolved and the markers would go into the commit.
    private func refuseConflictMarkers(in paths: [String], status: StatusSnapshot, repository: URL) throws {
        let chosen = Set(paths)
        let unmerged = status.changes.filter { $0.kind == .conflicted && chosen.contains($0.path) }.map(\.path)
        let marked = Self.markedPaths(unmerged, in: repository)
        if !marked.isEmpty { throw GitError.unresolvedConflicts(paths: marked) }
    }

    /// The ones of `paths` whose file in the work tree still holds conflict markers.
    static func markedPaths(_ paths: [String], in repository: URL) -> [String] {
        paths.filter { path in
            // A side that deleted the file leaves nothing to read, and so no markers. A very large file is
            // not read: it is taken as resolved, as git itself would take it on `add`. A link is not followed.
            WorkTreeFile.hasMarkers(
                at: repository.appending(path: path).path(percentEncoded: false),
                limit: Self.markerScanLimit
            )
        }
    }

    /// Size up to which an unmerged file is read to look for conflict markers.
    static let markerScanLimit = 8 << 20

    /// Returns true while a merge stopped halfway: `MERGE_HEAD` exists.
    func isMerging(in repository: URL) async throws -> Bool {
        try await git(["rev-parse", "--verify", "--quiet", "MERGE_HEAD"], in: repository, accepting: [0, 1])
            .succeeded
    }

    /// Returns true while a rebase stopped halfway: git keeps its state in `rebase-merge` or `rebase-apply`.
    func isRebasing(in repository: URL) async throws -> Bool {
        for folder in ["rebase-merge", "rebase-apply"] {
            let state = try await gitPath(folder, in: repository)
            if FileManager.default.fileExists(atPath: state.path(percentEncoded: false)) { return true }
        }
        return false
    }

    package func rollback(paths: [String], to revision: String, deletingAdded: Bool, in repository: URL) async throws {
        guard !paths.isEmpty else { return }
        let present = try await existing(paths, at: revision, in: repository)
        let restored = paths.filter(present.contains)
        let added = paths.filter { !present.contains($0) }
        if !restored.isEmpty {
            try await git(
                ["restore", "--source=\(revision)", "--staged", "--worktree"] + Self.pathspec(restored),
                in: repository
            )
        }
        if !added.isEmpty {
            // `--force`: the index holds content the revision lacks, which plain `rm` refuses to drop.
            // An untracked path matches nothing in the index and stays as it is.
            let keepOnDisk = deletingAdded ? [] : ["--cached"]
            try await git(
                ["rm", "--quiet", "--force", "--ignore-unmatch"] + keepOnDisk + Self.pathspec(added),
                in: repository
            )
        }
    }

    /// The ones of `paths` that `revision` has; none before the first commit.
    private func existing(_ paths: [String], at revision: String, in repository: URL) async throws -> Set<String> {
        if revision == "HEAD", try await !hasCommits(in: repository) { return [] }
        let listed = try await git(
            ["ls-tree", "-r", "-z", "--name-only", "--full-tree", revision] + Self.pathspec(paths),
            in: repository
        )
        return Set(listed.stdoutText.split(separator: "\0").map(String.init))
    }

    package func add(paths: [String], in repository: URL) async throws {
        guard !paths.isEmpty else { return }
        try await git(["add"], paths: paths, in: repository)
    }

    package func stage(_ contents: Data, at path: String, in repository: URL) async throws {
        let listed = try await git(GitParser.indexEntryArguments + Self.pathspec([path]), in: repository)
        guard let entry = GitParser.indexEntries(listed.stdoutText).first(where: { $0.path == path && $0.stage == 0 })
        else {
            throw GitError.commandFailed(command: "ls-files", status: 0, message: "\(path) is not in the index")
        }
        // `--path` cleans the contents as `git add` would: eol conversion and the path's filters.
        let object = Self.trimmed(
            try await git(["hash-object", "-w", "--stdin", "--path=\(path)"], in: repository, input: contents)
        )
        try await git(["update-index", "--cacheinfo", "\(entry.mode),\(object),\(path)"], in: repository)
    }

    // MARK: - Branches

    package func createBranch(_ name: String, at startPoint: String?, checkout: Bool, in repository: URL) async throws {
        let track = try await tracking(name, from: startPoint, in: repository)
        let command = checkout ? ["switch", track, "--create", name] : ["branch", track, name]
        try await git(command + (startPoint.map { [$0] } ?? []), in: repository)
    }

    /// `--track` when `startPoint` is the remote branch of the same name, as for `feature-x` from
    /// `origin/feature-x`; `--no-track` otherwise.
    ///
    /// With git's default `branch.autoSetupMerge`, `origin/main` would become the upstream of a new `feature`,
    /// and Push would then send its commits into `main`.
    private func tracking(_ name: String, from startPoint: String?, in repository: URL) async throws -> String {
        guard let startPoint else { return "--no-track" }
        let remotes = try await remotes(in: repository)
        guard remotes.contains(where: { startPoint == "\($0)/\(name)" }),
            try await refExists("refs/remotes/\(startPoint)", in: repository)
        else { return "--no-track" }
        return "--track"
    }

    package func checkout(_ branch: String, track: Bool, in repository: URL) async throws {
        // `--` keeps a name git cannot resolve from being taken for a file to restore over its edits.
        try await git(["checkout", "--quiet"] + (track ? ["--track"] : []) + [branch, "--"], in: repository)
    }

    package func deleteBranch(_ name: String, force: Bool, in repository: URL) async throws {
        try await git(["branch", force ? "-D" : "-d", name], in: repository)
    }

    package func deleteBranch(_ name: String, at tip: String, in repository: URL) async throws {
        // `update-ref -d` deletes a branch under a worktree without a word, leaving it on an unborn branch.
        if let holder = try await worktrees(in: repository).first(where: { $0.branch == name }) {
            throw GitError.checkedOutElsewhere(branch: name, folder: holder.path)
        }
        // The old value makes it a compare-and-swap: git refuses should the branch move after the check.
        try await git(["update-ref", "-d", "refs/heads/\(name)", tip], in: repository)
        // As `branch -D` does: a new branch of that name must not take over the old one's upstream. A branch
        // without config has no section, and git exits with 128.
        try await git(["config", "--remove-section", "branch.\(name)"], in: repository, accepting: [0, 128])
    }

    package func renameBranch(_ name: String, to newName: String, in repository: URL) async throws {
        try await git(["branch", "--move", name, newName], in: repository)
    }

    package func branchExists(_ name: String, in repository: URL) async throws -> Bool {
        try await refExists("refs/heads/\(name)", in: repository)
    }

    package func remoteBranchExists(_ name: String, remote: String, in repository: URL) async throws -> Bool {
        try await refExists("refs/remotes/\(remote)/\(name)", in: repository)
    }

    package func uniqueCommits(branches: [String], in repository: URL) async throws -> Int {
        guard !branches.isEmpty else { return 0 }
        // `--exclude` (a name without `refs/heads/`) skips the branches themselves and only applies to the next
        // `--branches`.
        let arguments =
            ["rev-list", "--count"] + branches.map { "refs/heads/\($0)" } + ["--not"]
            + branches.map { "--exclude=\($0)" } + ["--branches", "--remotes"]
        return Int(Self.trimmed(try await git(arguments, in: repository))) ?? 0
    }

    package func reflogTips(of name: String, in repository: URL) async throws -> [String] {
        // One commit per reflog entry, newest first, a rename's entry too. Without a reflog git prints nothing.
        let arguments = ["rev-list", "--walk-reflogs", "refs/heads/\(name)", "--"]
        let output = try await git(arguments, in: repository).stdoutText
        return output.split(whereSeparator: \.isNewline).map(String.init)
    }

    package func renames(of name: String, in repository: URL) async throws -> [BranchRename] {
        // Without a reflog git prints nothing and exits 0.
        let arguments = GitParser.renamesArguments(of: name)
        return GitParser.renames(of: name, reflog: try await git(arguments, in: repository).stdoutText)
    }

    package func headReflog(depth: Int, in repository: URL) async throws -> [ReflogEntry] {
        // HEAD that never moved has no reflog: git exits 128.
        let result = try await git(GitParser.headReflogArguments(depth: depth), in: repository, accepting: [0, 128])
        return result.succeeded ? GitParser.headReflog(result.stdoutText) : []
    }

    package func mergeFile(current: URL, base: URL, other: URL, in repository: URL) async throws -> Data? {
        let files = [current, base, other].map { $0.path(percentEncoded: false) }
        // The exit status counts the overlaps, up to 127; above that it is an error.
        let result = try await git(["merge-file", "-p", "--"] + files, in: repository, accepting: Set(0...127))
        return result.succeeded ? result.stdout : nil
    }

    package func joinFile(current: URL, base: URL, other: URL, labels: [String], in repository: URL) async throws
        -> Data
    {
        let files = [current, base, other].map { $0.path(percentEncoded: false) }
        let names = labels.flatMap { ["-L", $0] }
        // The exit status counts the overlaps, up to 127; the text holds them between markers.
        let arguments = ["merge-file", "-p"] + names + ["--"] + files
        return try await git(arguments, in: repository, accepting: Set(0...127)).stdout
    }

    private func refExists(_ ref: String, in repository: URL) async throws -> Bool {
        try await git(["show-ref", "--verify", "--quiet", ref], in: repository, accepting: [0, 1]).succeeded
    }

    // MARK: - Remotes

    package func fetch(in repository: URL) async throws {
        // `--no-write-fetch-head`: a background fetch must not replace the FETCH_HEAD a running pull checks its
        // stopped merge or rebase against.
        try await remoteGit(["fetch", "--all", "--prune", "--quiet", "--no-write-fetch-head"], in: repository)
    }

    package func cloneWithoutCheckout(_ url: String, into folder: URL) async throws {
        try await git(
            [
                "clone", "--depth", "1", "--no-checkout", "--no-recurse-submodules", "--quiet", "--", url,
                folder.path(percentEncoded: false),
            ],
            in: folder.deletingLastPathComponent(),
            timeout: Self.networkTimeout,
            // No repository yet: one the parent folder is in has a config of its own, not the clone's.
            environment: await remoteEnvironment(nil)
        )
    }

    /// The longest `ls-tree` record read before the listing counts as not one: a path git writes is far shorter.
    static let treeRecordLimit = 1 << 20

    package func symbolicLinks(_ paths: [String], at revision: String, in repository: URL) async throws
        -> Set<String>
    {
        guard !paths.isEmpty else { return [] }
        let listed = try await git(["ls-tree", "-z", "--full-tree", revision] + Self.pathspec(paths), in: repository)
        return GitParser.symbolicLinks(listed.stdoutText)
    }

    package func treeSize(in repository: URL, stoppingPast limit: GitTreeSize) async throws -> GitTreeSize {
        let arguments = GitParser.treeSizeArguments
        let request = gitRequest(arguments, in: repository, timeout: Self.networkTimeout)
        var size = GitTreeSize(files: 0, bytes: 0)
        var pending = Data()
        var stderr = Data()
        var status: Int32 = -1
        do {
            for try await event in runner.stream(request) {
                switch event {
                case .stdout(let data):
                    pending.append(data)
                    while let end = pending.firstIndex(of: 0) {
                        size.add(record: pending[pending.startIndex..<end])
                        pending.removeSubrange(pending.startIndex...end)
                        // Ending the stream stops git: the rest of the listing is never read.
                        if size.exceeds(limit) { return size }
                    }
                    guard pending.count <= Self.treeRecordLimit else {
                        throw GitError.commandFailed(command: "ls-tree", status: -1, message: "unexpected output")
                    }
                case .stderr(let data):
                    if stderr.count < Self.treeRecordLimit { stderr.append(data) }
                case .exited(let code):
                    status = code
                }
            }
        } catch {
            throw Self.gitError(error, arguments)
        }
        try Task.checkCancellation()
        guard status == 0 else {
            throw GitError.commandFailed(command: "ls-tree", status: status, message: Self.firstLine(stderr.lossyUTF8))
        }
        return size
    }

    package func checkoutHead(in repository: URL) async throws {
        // LFS smudge filters fetch while checking out.
        try await remoteGit(["checkout", "--quiet", "--force", "HEAD"], in: repository)
    }

    package func pull(_ mode: PullMode, from source: UpstreamRef?, in repository: URL) async throws
        -> UncommittedRestore
    {
        // Undoing a stop below must never undo a merge or rebase the user started.
        if try await isMerging(in: repository) { throw GitError.mergeInProgress }
        if try await isRebasing(in: repository) { throw GitError.rebaseInProgress }
        let status = try await status(in: repository)
        let hasStashable = !status.stashablePaths.isEmpty
        let stashBefore = try await stashTop(in: repository)
        let modeFlag =
            switch mode {
            case .merge: "--no-rebase"
            case .rebase: "--rebase"
            case .fastForward: "--ff-only"
            }
        // A branch without an upstream names what to bring in: plain `git pull` has nothing to go by.
        let from = source.map { [$0.remote, "refs/heads/\($0.branch)"] } ?? []
        do {
            try await remoteGit(["pull", modeFlag, "--autostash", "--no-edit", "--quiet"] + from, in: repository)
        } catch {
            // Exit status 1 is a merge or rebase that stopped on conflicts; any other failure changed nothing.
            if case GitError.commandFailed(_, 1, _, _) = error {
                try await undoStoppedUpdate(mode, of: "FETCH_HEAD", in: repository)
            }
            throw error
        }
        return try await autostashRestore(after: stashBefore, stashed: hasStashable, in: repository)
    }

    package func update(_ mode: PullMode, onto upstream: String, in repository: URL) async throws
        -> UncommittedRestore
    {
        // Undoing a stop below must never undo a merge or rebase the user started.
        if try await isMerging(in: repository) { throw GitError.mergeInProgress }
        if try await isRebasing(in: repository) { throw GitError.rebaseInProgress }
        guard let target = try await revision("\(upstream)^{commit}", in: repository) else {
            throw GitError.commandFailed(command: "rev-parse", status: 1, message: "\(upstream) is not a commit")
        }
        let status = try await status(in: repository)
        let fastForward = try await isAncestor("HEAD", of: target, in: repository)
        if mode == .fastForward, !fastForward { throw GitError.notFastForward }
        // A branch with no commits of its own has nothing to replay: Rebase moves it forward like a merge.
        let rebases = mode == .rebase && !fastForward
        let stashes =
            rebases
            ? !status.stashablePaths.isEmpty
            : try await updateMeetsUncommitted(status, at: target, in: repository)
        // The commit read above, not the name: a background fetch may move the upstream meanwhile, and the
        // stash decision and the undo below are about this commit. A merge commit still names the upstream, as
        // git's own message for it would.
        let command =
            rebases
            ? ["rebase"]
            : mode == .merge
                ? ["merge", "--no-edit", "-m", "Merge remote-tracking branch '\(upstream)'"] : ["merge", "--ff-only"]
        let stashBefore = try await stashTop(in: repository)
        do {
            // The flag either way: the user's `merge.autoStash` or `rebase.autoStash` must not decide it.
            try await git(command + [stashes ? "--autostash" : "--no-autostash", "--quiet", target], in: repository)
        } catch {
            if case GitError.commandFailed(_, 1, _, _) = error {
                try await undoStoppedUpdate(rebases ? .rebase : .merge, of: target, in: repository)
            }
            // A commit that came after the check above: `--ff-only` refused it and changed nothing.
            if mode == .fastForward, try await !isAncestor("HEAD", of: target, in: repository) {
                throw GitError.notFastForward
            }
            throw error
        }
        return try await autostashRestore(after: stashBefore, stashed: stashes, in: repository)
    }

    /// Returns true when a merge of `target` into HEAD meets the uncommitted changes of `status`, so they go
    /// into the stash for it: something is staged, or a changed tracked file is one the update changes.
    ///
    /// Untracked files never go into the stash; git refuses an update that would overwrite one.
    func updateMeetsUncommitted(_ status: StatusSnapshot, at target: String, in repository: URL)
        async throws -> Bool
    {
        let local = status.stashablePaths
        guard !local.isEmpty else { return false }
        if status.changes.contains(where: { $0.isStaged || $0.kind == .conflicted }) { return true }
        // Without rename detection a file the update moves counts at both of its paths.
        let changed = try await git(
            ["diff", "--name-only", "-z", "--no-renames", "HEAD", target, "--"],
            in: repository
        )
        return changed.stdoutText.split(separator: "\0").contains { local.contains(String($0)) }
    }

    /// What became of the changes `--autostash` set aside, `stashed` telling whether it did.
    ///
    /// git exits 0 when the update went through but putting the changes back clashed: the stash keeps them under
    /// a new entry of its own, above `before`.
    func autostashRestore(after before: String?, stashed: Bool, in repository: URL) async throws
        -> UncommittedRestore
    {
        let after = try await stashTop(in: repository)
        if let after, after != before, try await stashSubject(in: repository) == "autostash" {
            return .keptInStash(commit: after)
        }
        return stashed ? .restored : .nothingToRestore
    }

    /// The reflog subject of `stash@{0}`: `autostash` for the entry `pull --autostash` leaves behind.
    private func stashSubject(in repository: URL) async throws -> String {
        Self.trimmed(
            try await git(["log", "--walk-reflogs", "-1", "--format=%gs", "refs/stash", "--"], in: repository)
        )
    }

    /// Undoes the merge or rebase that an update left halfway on conflicts, which also puts the autostashed
    /// changes back.
    ///
    /// Only its own: the stopped merge must be of `incoming` (`MERGE_HEAD`), the stopped rebase onto it. One that
    /// something else started meanwhile is left as it is.
    /// - Parameters:
    ///   - mode: Whether the update merged or rebased.
    ///   - incoming: What the update brought in: `FETCH_HEAD` for a pull, the upstream's commit otherwise.
    ///   - repository: The working copy.
    /// - Throws: `GitError.updateConflicted` once it is undone; nothing when there is nothing of its own to undo.
    private func undoStoppedUpdate(_ mode: PullMode, of incoming: String, in repository: URL) async throws {
        guard let fetched = try await revision(incoming, in: repository) else { return }
        let stoppedAt =
            mode == .rebase ? try await rebaseOnto(in: repository) : try await revision("MERGE_HEAD", in: repository)
        guard stoppedAt == fetched else { return }
        let conflicted = try await status(in: repository).changes.filter { $0.kind == .conflicted }.map(\.path)
        // A stop without conflicts is not one this pull can explain; the user decides what to do with it.
        guard !conflicted.isEmpty else { return }
        let abort = mode == .rebase ? ["rebase", "--abort"] : ["merge", "--abort"]
        let undo = try await git(abort, in: repository, accepting: [0, 1, 128])
        guard undo.succeeded else {
            log.error("git \(abort.joined(separator: " ")) after a stopped pull failed")
            return
        }
        throw GitError.updateConflicted(paths: conflicted)
    }

    package func revision(_ name: String, in repository: URL) async throws -> String? {
        // rev-parse takes `--end-of-options` only from git 2.30, older than some servers' git.
        guard !name.hasPrefix("-") else { return nil }
        let result = try await git(
            ["rev-parse", "--verify", "--quiet", name],
            in: repository,
            accepting: [0, 1]
        )
        return result.succeeded ? Self.trimmed(result) : nil
    }

    /// The commit a stopped rebase replays onto, from its state folder; `nil` when no rebase stopped.
    private func rebaseOnto(in repository: URL) async throws -> String? {
        for folder in ["rebase-merge", "rebase-apply"] {
            let file = try await gitPath("\(folder)/onto", in: repository).path(percentEncoded: false)
            if let data = FileManager.default.contents(atPath: file), let text = String(bytes: data, encoding: .utf8) {
                return text.trimming(.whitespacesAndNewlines)
            }
        }
        return nil
    }

    package func push(_ request: PushRequest, in repository: URL) async throws {
        try await runPush(Self.pushArguments(request), in: repository)
    }

    /// Runs a `git push --porcelain` and throws on the remote's refusal.
    func runPush(_ arguments: [String], in repository: URL) async throws {
        let result = try await remoteGit(arguments, in: repository, accepting: [0, 1])
        if let rejection = GitParser.pushRejection(result.stdoutText, errors: result.stderrText) {
            throw GitError.pushRejected(rejection)
        }
        guard result.succeeded else {
            throw GitError.commandFailed(
                command: "push",
                status: result.status,
                message: Self.firstLine(result.stderrText)
            )
        }
    }

    static func pushArguments(_ request: PushRequest) -> [String] {
        var arguments = ["push", "--porcelain"]
        if request.setUpstream { arguments.append("--set-upstream") }
        let destination = request.remoteBranch ?? request.branch
        if request.forceWithLease {
            // The lease alone expects whatever the last fetch saw, and background fetches run all the time:
            // `--force-if-includes` also wants that tip in the local branch's reflog, so commits fetched but
            // never seen locally are not overwritten. An expected SHA in the lease would switch that check off.
            arguments += ["--force-with-lease=refs/heads/\(destination)", "--force-if-includes"]
        }
        return arguments + [request.remote, "refs/heads/\(request.branch):refs/heads/\(destination)"]
    }

    // MARK: - Worktrees

    package func worktrees(in repository: URL) async throws -> [Worktree] {
        GitParser.worktrees(try await git(GitOutput.worktreeArguments, in: repository).stdoutText)
    }

    package func addWorktree(at path: URL, newBranch branch: String, base: String, in repository: URL) async throws {
        // `--end-of-options` came in git 2.24, after the git of some servers.
        guard !base.hasPrefix("-") else {
            throw GitError.commandFailed(command: "git worktree add", status: 128, message: "\(base) is no revision")
        }
        let track = try await tracking(branch, from: base, in: repository)
        try await git(
            ["worktree", "add", "--quiet", track, "-b", branch, path.path(percentEncoded: false), base],
            in: repository
        )
    }

    package func removeWorktree(at path: URL, force: WorktreeRemovalForce, in repository: URL) async throws {
        let flags =
            switch force {
            case .none: [String]()
            case .dirty: ["--force"]
            case .locked: ["--force", "--force"]
            }
        try await git(["worktree", "remove"] + flags + [path.path(percentEncoded: false)], in: repository)
    }

    package func removeWorktree(at path: URL, ifHeadIs head: String, in repository: URL) async throws {
        // Read in the same call as the removal: a caller's own read leaves a call's time for a commit.
        guard try await revision("HEAD", in: path) == head else { throw GitError.headMoved(folder: path) }
        try await removeWorktree(at: path, force: .none, in: repository)
    }

    package func unlockWorktree(at path: URL, in repository: URL) async throws {
        try await git(["worktree", "unlock", path.path(percentEncoded: false)], in: repository)
    }

    package func repairWorktree(at path: URL, in repository: URL) async throws {
        try await git(["worktree", "repair", path.path(percentEncoded: false)], in: repository)
    }

    package func commonDir(in repository: URL) async throws -> URL {
        let printed = Self.trimmed(try await git(["rev-parse", "--git-common-dir"], in: repository))
        // Printed relative to the working directory when the git directory is inside it.
        return printed.hasPrefix("/") ? URL(filePath: printed) : repository.appending(path: printed)
    }

    /// How long a snapshot of the working copy may take: `add -A` hashes every changed file.
    static let snapshotTimeout = Duration.seconds(60)

    package func worktreeTree(in repository: URL) async throws -> String {
        try await withWorkTreeIndex(in: repository, trackedOnly: false) { environment in
            Self.trimmed(
                try await git(["write-tree"], in: repository, timeout: Self.snapshotTimeout, environment: environment)
            )
        }
    }

    /// Runs `body` with the environment of a scratch index that holds the working copy as it is now:
    /// tracked files, and with `trackedOnly` false untracked ones too; ignored ones left out.
    ///
    /// With `paths`, only those are read from the work tree, the rest of the index left as it is.
    ///
    /// The index is a copy and new objects go to a scratch store, so the user's index, staging,
    /// `index.lock` and `.git/objects` are untouched; both are deleted after `body`.
    func withWorkTreeIndex<Result>(
        in repository: URL,
        trackedOnly: Bool,
        paths: [String] = [],
        _ body: ([String: String]) async throws -> Result
    ) async throws -> Result {
        let index = try await gitPath("index", in: repository)
        let objects = try await gitPath("objects", in: repository)
        let scratch = FileManager.default.temporaryDirectory.appending(
            path: "drakkar-tree-\(UUID().uuidString)",
            directoryHint: .isDirectory
        )
        // Only the tree's id is wanted: the blobs and trees written for it go with the folder.
        defer { try? FileManager.default.removeItem(at: scratch) }
        let copy = scratch.appending(path: "index")
        let store = scratch.appending(path: "objects", directoryHint: .isDirectory)
        do {
            try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
        } catch {
            throw GitError.commandFailed(command: "write-tree", status: -1, message: ErrorText.of(error))
        }
        // A copy keeps the index's stat cache, so only files changed since it was written are hashed.
        // Without an index (no commit yet) git starts an empty one at the path.
        if FileManager.default.fileExists(atPath: index.path(percentEncoded: false)), !IndexCopy.copy(index, to: copy) {
            throw GitError.commandFailed(command: "write-tree", status: -1, message: "The index could not be copied.")
        }
        // New objects go to the scratch store; the repository's own are read through the alternate,
        // so nothing is added to `.git/objects`.
        let own = [
            "GIT_INDEX_FILE": copy.path(percentEncoded: false),
            "GIT_OBJECT_DIRECTORY": store.path(percentEncoded: false),
            "GIT_ALTERNATE_OBJECT_DIRECTORIES": Self.quotedAlternate(objects.path(percentEncoded: false)),
        ]
        try await git(
            ["add", trackedOnly ? "-u" : "-A"] + Self.pathspec(paths),
            in: repository,
            timeout: Self.snapshotTimeout,
            environment: own
        )
        return try await body(own)
    }

    /// `path` as one entry of `GIT_ALTERNATE_OBJECT_DIRECTORIES`: C-quoted, so a `:` in it does not split it.
    static func quotedAlternate(_ path: String) -> String {
        let escaped = path.replacing("\\", with: "\\\\").replacing("\"", with: "\\\"")
        return "\"\(escaped)\""
    }
}
