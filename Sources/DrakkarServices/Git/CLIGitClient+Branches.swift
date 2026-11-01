import DrakkarCore
import Foundation

extension GitClient {
    /// None merged: clients without branch history, such as test fakes, keep every branch's commits apart.
    package func mergedBranches(in repository: URL) async throws -> MergedBranches { MergedBranches() }

    /// Nothing lost: clients without branch history, such as test fakes, count no commits.
    package func lostCommits(deleting refs: [String], in repository: URL) async throws -> [String: Int] {
        Dictionary(refs.map { ($0, 0) }) { first, _ in first }
    }

    /// No upstream: clients without a config, such as test fakes, track nothing.
    package func tracking(of name: String, in repository: URL) async throws -> BranchTracking? { nil }

    /// Deletes without a lease: clients without a remote, such as test fakes, have no tip to compare.
    package func deleteRemoteBranch(_ name: String, remote: String, at tip: String, in repository: URL) async throws {
        try await deleteRemoteBranch(name, remote: remote, in: repository)
    }

    /// Reads the remote-tracking branch as it is: clients without a network, such as test fakes, fetch nothing.
    package func fetchRemoteBranch(_ name: String, remote: String, in repository: URL) async throws -> String? {
        try await revision("refs/remotes/\(remote)/\(name)", in: repository)
    }

    /// Compares with the merge base: clients without a cheaper way, such as test fakes.
    package func isAncestor(_ commit: String, of revision: String, in repository: URL) async throws -> Bool {
        try await mergeBase(commit, revision, in: repository) == commit
    }
}

extension CLIGitClient {
    package func mergedBranches(in repository: URL) async throws -> MergedBranches {
        let intoHead = try await git(GitParser.mergedIntoHeadArguments, in: repository).stdoutText
        let tracks = try await git(GitParser.upstreamTrackArguments, in: repository).stdoutText
        return MergedBranches(
            intoHead: GitParser.mergedIntoHead(intoHead),
            intoUpstream: GitParser.mergedIntoUpstream(tracks)
        )
    }

    package func lostCommits(deleting refs: [String], in repository: URL) async throws -> [String: Int] {
        let deleted = Set(refs)
        // `--exclude` takes a name without `refs/heads/` or `refs/remotes/` and applies only to the next
        // `--branches` or `--remotes`, so each gets its own. Ref names hold no glob characters.
        let local = deleted.compactMap { Self.shortName($0, under: "refs/heads/") }.sorted()
        let remote = deleted.compactMap { Self.shortName($0, under: "refs/remotes/") }.sorted()
        let others =
            local.map { "--exclude=\($0)" } + ["--branches"] + remote.map { "--exclude=\($0)" } + ["--remotes"]
        var lost: [String: Int] = [:]
        for ref in deleted.sorted() {
            try Task.checkCancellation()
            let arguments = ["rev-list", "--count", ref, "--not"] + others + ["--"]
            lost[ref] = Int(Self.trimmed(try await git(arguments, in: repository))) ?? 0
        }
        return lost
    }

    /// `ref` without `prefix`, `nil` when it is not under it.
    private static func shortName(_ ref: String, under prefix: String) -> String? {
        ref.hasPrefix(prefix) && ref.count > prefix.count ? String(ref.dropFirst(prefix.count)) : nil
    }

    package func tracking(of name: String, in repository: URL) async throws -> BranchTracking? {
        guard let remote = try await configValue("branch.\(name).remote", in: repository),
            let merge = try await configValue("branch.\(name).merge", in: repository)
        else { return nil }
        return BranchTracking(remote: remote, merge: merge)
    }

    package func setTracking(_ tracking: BranchTracking, of name: String, in repository: URL) async throws {
        try await git(["config", "branch.\(name).remote", tracking.remote], in: repository)
        try await git(["config", "branch.\(name).merge", tracking.merge], in: repository)
    }

    /// The value of `key` in git's config, `nil` when it is not set.
    private func configValue(_ key: String, in repository: URL) async throws -> String? {
        // `config --get` exits with 1 when the key is not set.
        let value = Self.trimmed(try await git(["config", "--get", key], in: repository, accepting: [0, 1]))
        return value.isEmpty ? nil : value
    }

    package func deleteRemoteBranch(_ name: String, remote: String, in repository: URL) async throws {
        // A full ref name: a tag of the same name must not be the one deleted.
        try await pushDeletion(["push", "--porcelain", remote, "--delete", "refs/heads/\(name)"], in: repository)
    }

    package func deleteRemoteBranch(_ name: String, remote: String, at tip: String, in repository: URL) async throws {
        let ref = "refs/heads/\(name)"
        try await pushDeletion(
            ["push", "--porcelain", "--force-with-lease=\(ref):\(tip)", remote, "--delete", ref],
            in: repository
        )
    }

    package func fetchRemoteBranch(_ name: String, remote: String, in repository: URL) async throws -> String? {
        let ref = "refs/heads/\(name)"
        let tracking = "refs/remotes/\(remote)/\(name)"
        // `--exit-code` exits with 2 when nothing matches; a pattern also matches longer names ending in it.
        let listed = try await git(
            ["ls-remote", "--exit-code", remote, ref],
            in: repository,
            timeout: Self.networkTimeout,
            accepting: [0, 2]
        )
        let has = listed.stdoutText.split(whereSeparator: \.isNewline).contains { $0.hasSuffix("\t\(ref)") }
        guard listed.succeeded, has else {
            // As `fetch --prune` does: the remote-tracking branch of a branch the remote no longer has goes.
            try await git(["update-ref", "-d", tracking], in: repository)
            return nil
        }
        try await git(
            ["fetch", "--quiet", "--no-write-fetch-head", "--no-tags", remote, "+\(ref):\(tracking)"],
            in: repository,
            timeout: Self.networkTimeout
        )
        return try await revision(tracking, in: repository)
    }

    package func isAncestor(_ commit: String, of revision: String, in repository: URL) async throws -> Bool {
        // Exit status 1: not an ancestor.
        try await git(["merge-base", "--is-ancestor", commit, revision], in: repository, accepting: [0, 1]).succeeded
    }

    /// Runs a `git push --porcelain` that deletes a remote branch and throws on the remote's refusal.
    private func pushDeletion(_ arguments: [String], in repository: URL) async throws {
        let result = try await git(arguments, in: repository, timeout: Self.networkTimeout, accepting: [0, 1])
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
}
