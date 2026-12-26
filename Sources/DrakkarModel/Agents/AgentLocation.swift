#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Where an agent's program is.
package enum AgentLocation: Sendable, Hashable {
    case found(URL)
    /// No program; `configuredPath` is the path from Settings when that one is wrong.
    case notFound(configuredPath: String?)
}

/// Finds an agent's program.
package protocol AgentLocator: Sendable {
    /// How the program is looked up, as a pane that found none tells it, such as
    /// `zsh -l -c 'command -v claude'`.
    var lookupDescription: String { get }

    /// Finds the program: the path from Settings when set, otherwise a lookup; a lookup that found it is
    /// cached until `forget()`.
    ///
    /// - Parameter configuredPath: The path from Settings; `~` is expanded.
    /// - Returns: The executable, or why there is none.
    func locate(configuredPath: String?) async -> AgentLocation

    /// Drops the cached lookup, after the user installed the program or changed their shell setup.
    func forget() async

    /// Asks the program for its version, such as `2.1.303`.
    ///
    /// - Parameter program: The executable ``locate(configuredPath:)`` found.
    /// - Returns: The version, `nil` when the program did not tell one.
    func version(of program: URL) async -> String?

    /// Asks the program whether its user is signed in.
    ///
    /// - Parameter program: The executable ``locate(configuredPath:)`` found.
    /// - Returns: `nil` when the program did not tell.
    func isSignedIn(_ program: URL) async -> Bool?
}
