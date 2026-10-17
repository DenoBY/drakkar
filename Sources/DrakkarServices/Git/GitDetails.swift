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

    /// Returns `user.name` from git's config, `nil` when it is not set.
    func userName(in repository: URL) async throws -> String?

    /// Returns the paths git tracks.
    func trackedFiles(in repository: URL) async throws -> [String]

    /// Returns line counts per file from the fork point of `base` and `tip` to `tip` (`base...tip`).
    func numstat(from base: String, to tip: String, in repository: URL) async throws -> [DiffStat]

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
