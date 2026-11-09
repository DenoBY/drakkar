import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension GitClient {
    /// Returns no remote: clients that know nothing about remotes, such as test fakes, have none.
    package func remoteURL(name: String, in repository: URL) async throws -> String? { nil }

    /// Returns no default branch, as there is no remote to have one.
    package func defaultBranch(remote: String, in repository: URL) async throws -> String? { nil }
}

extension CLIGitClient {
    package func remoteURL(name: String, in repository: URL) async throws -> String? {
        // Exit status 2 is git's "no such remote".
        let result = try await git(["remote", "get-url", name], in: repository, accepting: [0, 2])
        guard result.succeeded else { return nil }
        let url = Self.trimmed(result)
        return url.isEmpty ? nil : url
    }

    package func defaultBranch(remote: String, in repository: URL) async throws -> String? {
        // A remote added by hand, not cloned, has no HEAD until `git remote set-head`: exit 1 or 128.
        let result = try await git(
            ["symbolic-ref", "--quiet", "--short", "refs/remotes/\(remote)/HEAD"],
            in: repository,
            accepting: [0, 1, 128]
        )
        guard result.succeeded else { return try await conventionalDefaultBranch(remote: remote, in: repository) }
        let prefix = remote + "/"
        let head = Self.trimmed(result)
        guard head.hasPrefix(prefix), head.count > prefix.count else { return nil }
        return String(head.dropFirst(prefix.count))
    }

    /// Returns `main`, else `master`, on `remote`; when the remote has neither, the local `main`, else `master`.
    ///
    /// Read from the refs, so a remote without HEAD costs no network call.
    private func conventionalDefaultBranch(remote: String, in repository: URL) async throws -> String? {
        let result = try await git(GitParser.conventionalDefaultBranchArguments(remote: remote), in: repository)
        return GitParser.conventionalDefaultBranch(result.stdoutText, remote: remote)
    }
}
