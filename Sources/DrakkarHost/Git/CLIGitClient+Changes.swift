import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension CLIGitClient {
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
}
