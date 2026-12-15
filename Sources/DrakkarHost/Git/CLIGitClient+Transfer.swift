import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What moving a workspace and making a place on another machine ask of git: the host's own work, which no client
/// reaches through `git.*` calls.
extension CLIGitClient {
    // MARK: - Repository

    /// The working copy's own git directory: for a linked worktree, its entry under the common one.
    func gitDirectory(in repository: URL) async throws -> URL {
        let printed = Self.trimmed(try await git(["rev-parse", "--absolute-git-dir"], in: repository))
        return URL(filePath: printed, directoryHint: .isDirectory)
    }

    /// The commit HEAD points to; throws `GitError` before the first commit.
    func headCommit(in repository: URL) async throws -> String {
        Self.trimmed(try await git(["rev-parse", "--verify", "HEAD"], in: repository))
    }

    /// The branch checked out, `nil` when HEAD is detached.
    func currentBranch(in repository: URL) async throws -> String? {
        let result = try await git(["symbolic-ref", "--quiet", "--short", "HEAD"], in: repository, accepting: [0, 1])
        let branch = Self.trimmed(result)
        return branch.isEmpty ? nil : branch
    }

    /// The commits without parents in HEAD's history; throws `GitError` before the first commit.
    func rootCommits(in repository: URL) async throws -> [String] {
        Self.lines(try await git(["rev-list", "--max-parents=0", "HEAD"], in: repository).stdoutText)
    }

    func localBranchNames(in repository: URL) async throws -> [String] {
        let arguments = ["for-each-ref", "--format=%(refname:short)", "refs/heads/"]
        return Self.lines(try await git(arguments, in: repository).stdoutText)
    }

    /// How many commits of the local `branch` no remote-tracking branch has.
    func commitsOnNoRemote(branch: String, in repository: URL) async throws -> Int {
        let arguments = ["rev-list", "--count", "refs/heads/\(branch)", "--not", "--remotes"]
        return Int(Self.trimmed(try await git(arguments, in: repository))) ?? 0
    }

    /// The bytes of the repository's loose and packed objects.
    func objectBytes(in repository: URL) async throws -> Int64 {
        PlaceGitOutput.objectBytes(ofCounts: try await git(["count-objects", "-v"], in: repository).stdoutText)
    }

    /// The object of each ref, as many times as refs point to it.
    func refObjects(in repository: URL) async throws -> [String] {
        Self.lines(try await git(["for-each-ref", "--format=%(objectname)"], in: repository).stdoutText)
    }

    /// Whether the repository has `commit`, and it is a commit.
    func hasCommit(_ commit: String, in repository: URL) async throws -> Bool {
        try await git(["cat-file", "-e", "\(commit)^{commit}"], in: repository, accepting: [0, 1, 128]).succeeded
    }

    /// The commits and tags among `objects` the repository has.
    func commitsAndTags(among objects: [String], in repository: URL) async throws -> [String] {
        guard !objects.isEmpty else { return [] }
        let output = try await git(
            ["cat-file", "--batch-check=%(objectname) %(objecttype)"],
            in: repository,
            input: Data(objects.map { $0 + "\n" }.joined().utf8)
        )
        return output.stdoutText.split(separator: "\n").compactMap { line in
            let fields = line.split(separator: " ")
            guard fields.count == 2, fields[1] == "commit" || fields[1] == "tag" else { return nil }
            return String(fields[0])
        }
    }

    /// The records of `status --porcelain=v2 -z` in git's bytes, with the index's object names and modes of every
    /// path, untracked ones included; a rename comes as a removal and an addition, as renames differ with the
    /// machine's settings.
    func statusRecords(in repository: URL) async throws -> [Data] {
        let arguments = ["status", "--porcelain=v2", "-z", "--untracked-files=all", "--no-renames"]
        return try await git(arguments, in: repository).stdout.split(separator: 0)
    }

    // MARK: - Index

    /// Writes the diff of the index against HEAD to `file`, the same whatever the machine's settings of `diff`.
    func writeIndexDiff(to file: URL, in repository: URL) async throws {
        let arguments = [
            "diff", "--cached", "--binary", "--full-index", "--no-renames", "--no-ext-diff", "--no-textconv",
            "--no-color", "--src-prefix=a/", "--dst-prefix=b/", "--output=\(file.path(percentEncoded: false))",
        ]
        try await git(arguments, in: repository)
    }

    /// Applies the patch in `file` to the index and the work tree.
    func applyToIndex(_ file: URL, in repository: URL) async throws {
        let arguments = ["apply", "--index", "--binary", "--whitespace=nowarn", file.path(percentEncoded: false)]
        try await git(arguments, in: repository)
    }

    // MARK: - Bundles

    /// Packs every ref of the repository into the bundle `file`.
    func bundleAllRefs(into file: URL, in repository: URL) async throws {
        try await git(["bundle", "create", file.path(percentEncoded: false), "--all"], in: repository)
    }

    /// Packs the commits of the local `branch` but those under `excluded` into the bundle `file`.
    ///
    /// - Returns: False, with no bundle written, when every commit of the branch is under `excluded`.
    func bundle(branch: String, excluding excluded: [String], into file: URL, in repository: URL) async throws
        -> Bool
    {
        let exclusions = Data(excluded.map { "^\($0)\n" }.joined().utf8)
        let counting = ["rev-list", "--count", "--stdin", "refs/heads/\(branch)"]
        let count = Self.trimmed(try await git(counting, in: repository, input: exclusions))
        guard count != "0" else { return false }
        try await git(
            ["bundle", "create", "--quiet", file.path(percentEncoded: false), "--stdin"],
            in: repository,
            input: Data("refs/heads/\(branch)\n".utf8) + exclusions,
            timeout: .seconds(600)
        )
        return true
    }

    /// Takes the objects of the bundle `file` into the repository, its refs left alone.
    func unbundle(_ file: URL, in repository: URL) async throws {
        try await git(["bundle", "unbundle", file.path(percentEncoded: false)], in: repository)
    }

    // MARK: - Worktrees and remotes

    /// Adds a worktree at `path` on the existing `branch`, locked.
    func addLockedWorktree(at path: URL, branch: String, in repository: URL) async throws {
        try await git(["worktree", "add", "--lock", path.path(percentEncoded: false), branch], in: repository)
    }

    func moveWorktree(at path: URL, to destination: URL, in repository: URL) async throws {
        let paths = [path.path(percentEncoded: false), destination.path(percentEncoded: false)]
        try await git(["worktree", "move"] + paths, in: repository)
    }

    /// Unlocks the worktree at `path`; one that is not locked stays as it is.
    func unlockWorktreeIfLocked(at path: URL, in repository: URL) async throws {
        try await git(["worktree", "unlock", path.path(percentEncoded: false)], in: repository, accepting: [0, 128])
    }

    /// Points the remote `origin` at `url`, or removes it when `url` is `nil`.
    func setOrigin(_ url: String?, in repository: URL) async throws {
        if let url {
            try await git(["remote", "set-url", "origin", url], in: repository)
        } else {
            try await git(["remote", "remove", "origin"], in: repository)
        }
    }

    private static func lines(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).map(String.init)
    }
}
