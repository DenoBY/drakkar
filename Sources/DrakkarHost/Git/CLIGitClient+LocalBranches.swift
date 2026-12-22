import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension CLIGitClient {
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
    func tracking(_ name: String, from startPoint: String?, in repository: URL) async throws -> String {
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
}
