extension GitAccessCall: NamedCall {}

/// A server's own access to its projects' remotes, through `gitAccess.*`: its key, the commits' name and email, and
/// whether a remote answers it.
package struct HostGitAccess: Sendable {
    private let client: HostClient

    package init(client: HostClient) {
        self.client = client
    }

    /// The host's key and identity; with `remote`, whether the host's `git ls-remote` reaches it.
    package func status(checking remote: String? = nil) async throws(HostError) -> GitAccessStatus {
        try await call(.status(remote: remote), as: GitAccessStatus.self)
    }

    /// Whether `host`, one of ``GitAccessCall/greetingHostings``, takes the host's key: its ssh greeting, with no
    /// repository of the user's to ask.
    package func checkHosting(_ host: String) async throws(HostError) -> GitRemoteAccess {
        try await call(.hostingCheck(host: host), as: GitRemoteAccess.self)
    }

    /// Makes the host's key when it has none, and gives its public part for the user to add to a hosting.
    package func createKey() async throws(HostError) -> GitAccessKey {
        try await call(.createKey, as: GitAccessKey.self)
    }

    /// Gives the host's git `name` and `email` where it has none, or in place of what it has when `replacing`; returns
    /// what it has after.
    package func setIdentity(name: String, email: String, replacing: Bool = false) async throws(HostError)
        -> GitIdentity
    {
        try await call(.identitySet(name: name, email: email, replacing: replacing ? true : nil), as: GitIdentity.self)
    }

    private func call<Result: Codable & Sendable>(_ call: GitAccessCall, as type: Result.Type) async throws(HostError)
        -> Result
    {
        try await client.call(RPCMethod<GitAccessCall, Result>(call.method, changesState: call.changesState), call)
    }
}
