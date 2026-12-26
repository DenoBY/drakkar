/// A part of an agent's settings on the Mac that does not go to a server.
package struct AgentSettingsSkip: Codable, Hashable, Sendable {
    /// Why it stays.
    package enum Reason: String, Codable, Hashable, Sendable {
        /// It runs a program of the Mac or names plugins installed there.
        case macProgram
        /// Its value names a path of the Mac.
        case macPath
        /// It signs in, chooses the provider or names the agent's folders, which each machine has its own.
        case signIn
        /// A variable of `env` whose name marks it as holding a secret.
        case secret
        /// It shapes the Mac's own agent, such as its interface, notifications or updates, not how the agent
        /// works.
        case macOnly
    }

    /// The key, `env.<name>` or `permissions.<name>` for a part of those.
    package var key: String
    package var reason: Reason

    package init(key: String, reason: Reason) {
        self.key = key
        self.reason = reason
    }
}
