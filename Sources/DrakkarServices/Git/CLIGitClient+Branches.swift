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

    /// Writes nothing: clients without a config, such as test fakes, track nothing.
    package func setTracking(_ tracking: BranchTracking, of name: String, in repository: URL) async throws {}

    /// Nothing unpushed: clients without remotes, such as test fakes, have nowhere to push.
    package func unpushedHeadCommits(in repository: URL) async -> Set<String> { [] }

    /// Deletes nothing: clients without remotes, such as test fakes, have no branch there.
    package func deleteRemoteBranch(_ name: String, remote: String, in repository: URL) async throws {}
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

    package func unpushedHeadCommits(in repository: URL) async -> Set<String> {
        do {
            // With nothing fetched or pushed every commit would count, the whole history.
            let remoteBranches = try await git(["for-each-ref", "--count=1", "refs/remotes"], in: repository)
            guard !Self.trimmed(remoteBranches).isEmpty else { return [] }
            // A gone upstream and a detached HEAD have none: git exits with 128. A local upstream (`.`) is no
            // remote's.
            let upstream = try await git(
                ["rev-parse", "--verify", "--quiet", "--symbolic-full-name", "@{upstream}"],
                in: repository,
                accepting: [0, 1, 128]
            )
            let pushed = Self.trimmed(upstream)
            let not = upstream.succeeded && pushed.hasPrefix("refs/remotes/") ? [pushed] : ["--remotes"]
            // An unborn HEAD has no commits: git exits with 128.
            let listed = try await git(
                ["rev-list", "HEAD", "--not"] + not + ["--"],
                in: repository,
                accepting: [0, 128]
            )
            guard listed.succeeded else { return [] }
            return Set(listed.stdoutText.split(whereSeparator: \.isNewline).map(String.init))
        } catch is CancellationError {
            return []
        } catch {
            Self.log.error("Unpushed commits unreadable: \(String(describing: error), privacy: .private)")
            return []
        }
    }

    package func deleteRemoteBranch(_ name: String, remote: String, in repository: URL) async throws {
        // A full ref name: a tag of the same name must not be the one deleted.
        let result = try await git(
            ["push", "--porcelain", remote, "--delete", "refs/heads/\(name)"],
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
}
