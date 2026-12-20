import DrakkarModel
import Foundation

/// What a server's setup reads of this Mac outside its projects: the public key Add this Mac's key puts on a server,
/// and the version of the claude this Mac's agents start, which the server gets too.
///
/// Read only: Drakkar never writes `~/.ssh` or the user's Claude Code.
package struct MacSetupFacts: Sendable {
    private let home: URL
    private let claudeOfAgents: @Sendable () async -> ClaudeInstallation

    /// Creates the reader.
    ///
    /// - Parameters:
    ///   - home: The home folder whose `.ssh` holds the key.
    ///   - claude: The claude this Mac's agents start as Settings name it now: a server's should be the same.
    package init(home: URL, claude: @escaping @Sendable () async -> ClaudeInstallation) {
        self.home = home
        claudeOfAgents = claude
    }

    /// The public key's file as the setup names it.
    package static let publicKeyPath = "~/.ssh/id_ed25519.pub"

    /// Reads this Mac's public key, `~/.ssh/id_ed25519.pub`.
    ///
    /// - Throws: The read's error when there is no key.
    package func publicKey() throws -> String {
        try String(contentsOf: home.appending(path: ".ssh/id_ed25519.pub"), encoding: .utf8)
    }

    /// The version of the claude this Mac's agents start; `nil` without one.
    package func claudeVersion() async -> ClaudeVersion? {
        await claudeOfAgents().version()
    }

    /// The claude this Mac's agents start: its version and the folder it is in; `nil` without one or a version.
    package func claude() async -> (version: ClaudeVersion, folder: URL)? {
        let installation = await claudeOfAgents()
        guard let program = await installation.program(), let version = await installation.version() else {
            return nil
        }
        return (version, program.deletingLastPathComponent())
    }
}
