import DrakkarCore
import Foundation
import os

/// `GitClient` that runs the `git` command line through a `ProcessRunner`.
package struct CLIGitClient: GitClient {
    /// Limit for commands that talk to a remote.
    static let networkTimeout: Duration = .seconds(120)
    /// Tree of an empty repository: the base of diffs before the first commit.
    static let emptyTree = "4b825dc642cb6eb9a060e54bf8d69288fbee4904"

    static let log = Logger(subsystem: "dev.drakkar", category: "git")

    let runner: any ProcessRunner
    private let executable: String

    /// Creates a client that starts `executable` (looked up in `PATH`) through `runner`.
    package init(runner: any ProcessRunner, executable: String = "git") {
        self.runner = runner
        self.executable = executable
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
        let request = ProcessRequest(
            executable: executable,
            // Non-ASCII paths come out as they are instead of octal escapes.
            arguments: ["-c", "core.quotepath=off"] + arguments,
            currentDirectory: repository,
            environment: [
                // No credential prompt: there is no terminal to answer it, the command would hang.
                "GIT_TERMINAL_PROMPT": "0",
                // Merges and rebases must never wait for an editor.
                "GIT_EDITOR": "true",
                // Background status calls must not take index.lock from the user's own git.
                "GIT_OPTIONAL_LOCKS": "0",
            ].merging(environment) { _, own in own },
            input: input,
            timeout: timeout
        )
        let result: ProcessResult
        do {
            result = try await runner.run(request)
        } catch ProcessError.executableNotFound {
            throw GitError.gitNotFound
        } catch ProcessError.timedOut {
            throw GitError.timedOut(command: Self.commandName(arguments))
        } catch ProcessError.launchFailed(_, let reason) {
            throw GitError.commandFailed(command: Self.commandName(arguments), status: -1, message: reason)
        }
        guard accepting.contains(result.status) else {
            let error = GitError.commandFailed(
                command: Self.commandName(arguments),
                status: result.status,
                message: Self.firstLine(result.stderrText)
            )
            Self.log.error("git \(Self.commandName(arguments), privacy: .public) failed: \(result.stderrText)")
            throw error
        }
        return result
    }

    private static func commandName(_ arguments: [String]) -> String {
        arguments.first { !$0.hasPrefix("-") } ?? "git"
    }

    static func firstLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty && !$0.hasPrefix("hint:") } ?? ""
    }

    static func trimmed(_ result: ProcessResult) -> String {
        result.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Ends options so paths starting with `-` are not read as flags.
    static func pathspec(_ paths: [String]) -> [String] {
        paths.isEmpty ? [] : ["--"] + paths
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
        return GitParser.unifiedDiff(try await diffOutput(target, format: format, paths: paths, in: repository))
    }

    package func numstat(_ target: DiffTarget, paths: [String], in repository: URL) async throws -> [DiffStat] {
        GitParser.numstat(
            try await diffOutput(target, format: GitOutput.numstatArguments, paths: paths, in: repository)
        )
    }

    /// Runs the diff of `target`.
    ///
    /// `--merge-base` refuses a base that shares several merge bases with `HEAD` (criss-cross merges);
    /// the diff then starts at the one `git merge-base` picks, as `git diff base...HEAD` does.
    private func diffOutput(
        _ target: DiffTarget,
        format: [String],
        paths: [String],
        in repository: URL
    ) async throws -> String {
        let arguments = try await diffArguments(target, format: format, in: repository)
        do {
            return try await git(arguments + Self.pathspec(paths), in: repository).stdoutText
        } catch GitError.commandFailed(let command, let status, let message)
            where message.contains("multiple merge bases")
        {
            guard case .sinceMergeBase(let base) = target, let fork = try await mergeBase(base, "HEAD", in: repository)
            else { throw GitError.commandFailed(command: command, status: status, message: message) }
            return try await git(["diff"] + format + [fork] + Self.pathspec(paths), in: repository).stdoutText
        }
    }

    /// The diff command for `target` with `format` options, without paths.
    func diffArguments(_ target: DiffTarget, format: [String], in repository: URL) async throws -> [String] {
        switch target {
        case .workingTree:
            let base = try await hasCommits(in: repository) ? "HEAD" : Self.emptyTree
            return ["diff"] + format + [base]
        case .sinceMergeBase(let base):
            return ["diff"] + format + ["--merge-base", base]
        case .commit(let commit):
            // `--diff-merges=first-parent` keeps a merge commit as one plain diff.
            return ["show", "--format=", "--diff-merges=first-parent"] + format + [commit]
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
        return arguments + ["--"] + query.paths
    }

    package func refs(in repository: URL) async throws -> [BranchRef] {
        GitParser.branchRefs(try await git(GitParser.branchRefArguments, in: repository).stdoutText)
    }

    package func fileContents(_ path: String, at revision: Revision, in repository: URL) async throws -> Data? {
        let object =
            switch revision {
            case .index: ":\(path)"
            case .ref(let ref): "\(ref):\(path)"
            }
        let exists = try await git(["cat-file", "-e", object], in: repository, accepting: [0, 1, 128])
        guard exists.succeeded else { return nil }
        return try await git(["cat-file", "blob", object], in: repository).stdout
    }

    // MARK: - Changes

    package func commit(message: String, paths: [String], amend: Bool, in repository: URL) async throws -> String {
        var arguments = ["commit", "--quiet", "--file=-"]
        if amend { arguments.append("--amend") }
        if paths.isEmpty {
            if amend { arguments.append("--only") }
        } else {
            // `commit -- <paths>` refuses untracked paths, and `add -A` also records deletions.
            try await git(["add", "--all"] + Self.pathspec(paths), in: repository)
            arguments += Self.pathspec(paths)
        }
        try await git(arguments, in: repository, input: Data(message.utf8))
        return Self.trimmed(try await git(["rev-parse", "HEAD"], in: repository))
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
        try await git(["add"] + Self.pathspec(paths), in: repository)
    }

    // MARK: - Branches

    package func createBranch(_ name: String, at startPoint: String?, checkout: Bool, in repository: URL) async throws {
        let command = checkout ? ["switch", "--create", name] : ["branch", name]
        try await git(command + (startPoint.map { [$0] } ?? []), in: repository)
    }

    package func checkout(_ branch: String, track: Bool, in repository: URL) async throws {
        try await git(["checkout", "--quiet"] + (track ? ["--track"] : []) + [branch], in: repository)
    }

    package func deleteBranch(_ name: String, force: Bool, in repository: URL) async throws {
        try await git(["branch", force ? "-D" : "-d", name], in: repository)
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

    package func uniqueCommits(branch: String, in repository: URL) async throws -> Int {
        // `--exclude` (a name without `refs/heads/`) skips the branch itself and only applies to the next `--branches`.
        let arguments = [
            "rev-list", "--count", "refs/heads/\(branch)", "--not",
            "--exclude=\(branch)", "--branches", "--remotes",
        ]
        return Int(Self.trimmed(try await git(arguments, in: repository))) ?? 0
    }

    package func reflogTips(of name: String, in repository: URL) async throws -> [String] {
        // One commit per reflog entry, newest first, a rename's entry too. Without a reflog git prints nothing.
        let arguments = ["rev-list", "--walk-reflogs", "refs/heads/\(name)", "--"]
        let output = try await git(arguments, in: repository).stdoutText
        return output.split(whereSeparator: \.isNewline).map(String.init)
    }

    private func refExists(_ ref: String, in repository: URL) async throws -> Bool {
        try await git(["show-ref", "--verify", "--quiet", ref], in: repository, accepting: [0, 1]).succeeded
    }

    // MARK: - Remotes

    package func fetch(in repository: URL) async throws {
        try await git(["fetch", "--all", "--prune", "--quiet"], in: repository, timeout: Self.networkTimeout)
    }

    package func clone(_ url: String, into folder: URL) async throws {
        try await git(
            [
                "clone", "--depth", "1", "--no-recurse-submodules", "--quiet", "--", url,
                folder.path(percentEncoded: false),
            ],
            in: folder.deletingLastPathComponent(),
            timeout: Self.networkTimeout
        )
    }

    package func pull(_ mode: PullMode, in repository: URL) async throws {
        let modeFlag = mode == .rebase ? "--rebase" : "--no-rebase"
        try await git(
            ["pull", modeFlag, "--autostash", "--no-edit", "--quiet"],
            in: repository,
            timeout: Self.networkTimeout
        )
    }

    package func push(_ request: PushRequest, in repository: URL) async throws {
        let result = try await git(
            Self.pushArguments(request),
            in: repository,
            timeout: Self.networkTimeout,
            accepting: [0, 1]
        )
        if let rejection = GitParser.pushRejection(result.stdoutText) {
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
        if request.forceWithLease { arguments.append("--force-with-lease") }
        let destination = request.remoteBranch ?? request.branch
        return arguments + [request.remote, "refs/heads/\(request.branch):refs/heads/\(destination)"]
    }

    // MARK: - Worktrees

    package func worktrees(in repository: URL) async throws -> [Worktree] {
        GitParser.worktrees(try await git(GitOutput.worktreeArguments, in: repository).stdoutText)
    }

    package func addWorktree(at path: URL, newBranch branch: String, base: String, in repository: URL) async throws {
        try await git(
            ["worktree", "add", "--quiet", "-b", branch, path.path(percentEncoded: false), base],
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
        try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
        // A copy keeps the index's stat cache, so only files changed since it was written are hashed.
        // Without an index (no commit yet) git starts an empty one at the path.
        if FileManager.default.fileExists(atPath: index.path(percentEncoded: false)) {
            try FileManager.default.copyItem(at: index, to: copy)
        }
        // New objects go to the scratch store; the repository's own are read through the alternate,
        // so nothing is added to `.git/objects`.
        let own = [
            "GIT_INDEX_FILE": copy.path(percentEncoded: false),
            "GIT_OBJECT_DIRECTORY": store.path(percentEncoded: false),
            "GIT_ALTERNATE_OBJECT_DIRECTORIES": Self.quotedAlternate(objects.path(percentEncoded: false)),
        ]
        try await git(["add", "-A"], in: repository, timeout: Self.snapshotTimeout, environment: own)
        return Self.trimmed(
            try await git(["write-tree"], in: repository, timeout: Self.snapshotTimeout, environment: own)
        )
    }

    /// `path` as one entry of `GIT_ALTERNATE_OBJECT_DIRECTORIES`: C-quoted, so a `:` in it does not split it.
    static func quotedAlternate(_ path: String) -> String {
        let escaped = path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }
}
