import DrakkarCore
import Foundation

/// Reads of a repository the Git screens need beyond ``GitClient``: messages, config, files,
/// counts over a range, upstreams and remotes.
///
/// A protocol of its own so that the many `GitClient` fakes stay as they are; `CLIGitClient`
/// implements both. Paths are relative to the working copy's root.
package protocol GitDetails: Sendable {
    /// Returns the full message of a commit: subject, blank line, body.
    func commitMessage(of commit: String, in repository: URL) async throws -> String

    /// Returns the names of the branches that hold `commit`: `HEAD` first when the checked-out commit holds it,
    /// then local branches (`main`) and remote branches (`origin/main`) in git's order, without a remote's `HEAD`.
    func branches(containing commit: String, in repository: URL) async throws -> [String]

    /// Returns `user.name` from git's config, `nil` when it is not set.
    func userName(in repository: URL) async throws -> String?

    /// Returns the paths git tracks.
    func trackedFiles(in repository: URL) async throws -> [String]

    /// Returns line counts per file from the fork point of `base` and `tip` to `tip` (`base...tip`).
    func numstat(from base: String, to tip: String, in repository: URL) async throws -> [DiffStat]

    /// Returns line counts per file of what the commits of `tip` that no remote-tracking branch has change
    /// together, as a push of a branch without an upstream sends them.
    ///
    /// One diff from where those commits start, so a line added and removed again counts as nothing; when
    /// they start from several commits, as after a merge of something pushed, each commit is added up.
    func unpushedNumstat(of tip: String, in repository: URL) async throws -> [DiffStat]

    /// Returns the remote and remote branch `branch` pushes to, `nil` when it has no upstream.
    func upstream(of branch: String, in repository: URL) async throws -> UpstreamRef?

    /// Returns the names of the configured remotes.
    func remotes(in repository: URL) async throws -> [String]

    /// Returns the remote `branch` pushes to when it is set apart from the upstream's:
    /// `branch.<name>.pushRemote`, else `remote.pushDefault`; `nil` when neither is set.
    func pushRemote(of branch: String, in repository: URL) async throws -> String?

    /// Returns `push.default` (`simple`, `current`, `upstream`…), `nil` when it is not set.
    func pushDefault(in repository: URL) async throws -> String?

    /// Returns what `branch` was created from, as its oldest reflog entry says (`origin/main`); `nil` when the
    /// reflog does not reach back that far.
    func createdFrom(_ branch: String, in repository: URL) async throws -> String?
}

extension CLIGitClient: GitDetails {
    package func commitMessage(of commit: String, in repository: URL) async throws -> String {
        let output = try await git(
            ["log", "-1", "--no-show-signature", "--no-color", "--format=%B", commit, "--"],
            in: repository
        ).stdoutText
        return output.trimmingCharacters(in: .newlines)
    }

    package func branches(containing commit: String, in repository: URL) async throws -> [String] {
        let listed = try await git(GitParser.containingBranchArguments(commit), in: repository).stdoutText
        // `merge-base --is-ancestor` exits with 1 when the commit is not in HEAD's history.
        let head = try await git(["merge-base", "--is-ancestor", commit, "HEAD"], in: repository, accepting: [0, 1])
        return (head.succeeded ? ["HEAD"] : []) + GitParser.branchRefs(listed).map(\.name)
    }

    package func userName(in repository: URL) async throws -> String? {
        // `config --get` exits with 1 when the key is not set.
        let result = try await git(["config", "--get", "user.name"], in: repository, accepting: [0, 1])
        let name = Self.trimmed(result)
        return name.isEmpty ? nil : name
    }

    package func trackedFiles(in repository: URL) async throws -> [String] {
        GitParser.paths(try await git(["ls-files", "-z"], in: repository).stdoutText)
    }

    package func numstat(from base: String, to tip: String, in repository: URL) async throws -> [DiffStat] {
        let arguments = ["diff"] + GitOutput.numstatArguments + ["\(base)...\(tip)", "--"]
        return GitParser.numstat(try await git(arguments, in: repository).stdoutText)
    }

    package func unpushedNumstat(of tip: String, in repository: URL) async throws -> [DiffStat] {
        let unpushed = [tip, "--not", "--remotes"]
        let listed = try await git(["rev-list", "--boundary"] + unpushed + ["--"], in: repository).stdoutText
        let lines = listed.split(whereSeparator: \.isNewline)
        // `--boundary` marks with `-` the pushed parents the unpushed commits start from.
        let starts = lines.filter { $0.hasPrefix("-") }.map { String($0.dropFirst()) }
        guard lines.count > starts.count else { return [] }
        // A branch that merged a pushed branch starts from both, and the merged tip holds the older start: one
        // diff from it is what the push adds, without what the merge brought.
        let tips =
            starts.count > 1
            ? try await git(["merge-base", "--independent"] + starts, in: repository).stdoutText
                .split(whereSeparator: \.isNewline).map(String.init)
            : starts
        if tips.count <= 1 {
            let start: String
            if let first = tips.first { start = first } else { start = try await emptyTree(in: repository) }
            let arguments = ["diff"] + GitOutput.numstatArguments + [start, tip, "--"]
            return GitParser.numstat(try await git(arguments, in: repository).stdoutText)
        }
        // Starts none of which holds the others leave no one commit to count from. `--format=` leaves only the
        // counts, one commit after another; merges are left out, they bring what is pushed already.
        let arguments = ["log", "--format=", "--no-merges"] + GitOutput.numstatArguments + unpushed + ["--"]
        return Self.summedByPath(GitParser.numstat(try await git(arguments, in: repository).stdoutText))
    }

    /// One entry per path with the counts of all of `stats` for it; a binary file in any of them stays binary.
    static func summedByPath(_ stats: [DiffStat]) -> [DiffStat] {
        var order: [String] = []
        var byPath: [String: DiffStat] = [:]
        for stat in stats {
            guard var sum = byPath[stat.path] else {
                order.append(stat.path)
                byPath[stat.path] = stat
                continue
            }
            sum.additions = stat.additions.flatMap { added in sum.additions.map { $0 + added } }
            sum.deletions = stat.deletions.flatMap { removed in sum.deletions.map { $0 + removed } }
            byPath[stat.path] = sum
        }
        return order.compactMap { byPath[$0] }
    }

    package func upstream(of branch: String, in repository: URL) async throws -> UpstreamRef? {
        let arguments = GitParser.upstreamArguments + ["refs/heads/\(branch)"]
        return GitParser.upstream(try await git(arguments, in: repository).stdoutText)
    }

    package func remotes(in repository: URL) async throws -> [String] {
        GitParser.remotes(try await git(["remote"], in: repository).stdoutText)
    }

    package func pushRemote(of branch: String, in repository: URL) async throws -> String? {
        for key in ["branch.\(branch).pushRemote", "remote.pushDefault"] {
            // `config --get` exits with 1 when the key is not set.
            let value = Self.trimmed(try await git(["config", "--get", key], in: repository, accepting: [0, 1]))
            if !value.isEmpty { return value }
        }
        return nil
    }

    package func pushDefault(in repository: URL) async throws -> String? {
        // `config --get` exits with 1 when the key is not set.
        let value = Self.trimmed(
            try await git(["config", "--get", "push.default"], in: repository, accepting: [0, 1])
        )
        return value.isEmpty ? nil : value
    }

    package func createdFrom(_ branch: String, in repository: URL) async throws -> String? {
        let arguments = ["log", "--walk-reflogs", "--format=%gs", "refs/heads/\(branch)", "--"]
        return GitParser.createdFrom(try await git(arguments, in: repository).stdoutText)
    }
}
