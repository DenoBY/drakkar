import Foundation

extension GitClient {
    /// Returns no remote: clients that know nothing about remotes, such as test fakes, have none.
    package func remoteURL(name: String, in repository: URL) async throws -> String? { nil }
}

extension CLIGitClient {
    package func remoteURL(name: String, in repository: URL) async throws -> String? {
        // Exit status 2 is git's "no such remote".
        let result = try await git(["remote", "get-url", name], in: repository, accepting: [0, 2])
        guard result.succeeded else { return nil }
        let url = Self.trimmed(result)
        return url.isEmpty ? nil : url
    }
}
