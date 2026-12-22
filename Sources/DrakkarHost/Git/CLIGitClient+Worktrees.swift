import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension CLIGitClient {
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
