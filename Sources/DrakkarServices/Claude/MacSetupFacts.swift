import DrakkarModel
import Foundation

/// What a server's setup reads of this Mac outside its projects: the public key Add this Mac's key puts on a server,
/// and the version of the user's Claude Code, which the server gets too.
///
/// Read only: Drakkar never writes `~/.ssh` or the user's Claude Code.
package struct MacSetupFacts: Sendable {
    private let home: URL
    private let locator: LoginShellClaudeLocator

    /// Creates the reader.
    ///
    /// - Parameters:
    ///   - home: The home folder whose `.ssh` holds the key.
    ///   - runner: Runs the login shell that finds claude and `claude --version`.
    package init(home: URL, runner: any ProcessRunner) {
        self.home = home
        locator = LoginShellClaudeLocator(runner: runner, home: home)
    }

    /// The public key's file as the setup names it.
    package static let publicKeyPath = "~/.ssh/id_ed25519.pub"

    /// Reads this Mac's public key, `~/.ssh/id_ed25519.pub`.
    ///
    /// - Throws: The read's error when there is no key.
    package func publicKey() throws -> String {
        try String(contentsOf: home.appending(path: ".ssh/id_ed25519.pub"), encoding: .utf8)
    }

    /// The version of the claude the user's shell finds; `nil` without one.
    package func claudeVersion() async -> ClaudeVersion? {
        guard case .found(let program) = await locator.locate(configuredPath: nil) else { return nil }
        return await locator.version(of: program).flatMap(ClaudeVersion.init)
    }

    /// The claude the user's shell finds: its version and the folder it is in; `nil` without one or a version.
    package func claude() async -> (version: ClaudeVersion, folder: URL)? {
        guard case .found(let program) = await locator.locate(configuredPath: nil),
            let version = await locator.version(of: program).flatMap(ClaudeVersion.init)
        else { return nil }
        return (version, program.deletingLastPathComponent())
    }
}
