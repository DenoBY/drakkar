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
}
