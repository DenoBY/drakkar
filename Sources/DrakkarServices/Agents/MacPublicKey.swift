import Foundation

/// This Mac's public key, which Add this Mac's key puts on a server.
///
/// Read only: Drakkar never writes `~/.ssh`.
package struct MacPublicKey: Sendable {
    private let home: URL

    /// - Parameter home: The home folder whose `.ssh` holds the key.
    package init(home: URL) {
        self.home = home
    }

    /// The key's file as the setup names it.
    package static let path = "~/.ssh/id_ed25519.pub"

    /// Reads the key.
    ///
    /// - Throws: The read's error when there is none.
    package func read() throws -> String {
        try String(contentsOf: home.appending(path: ".ssh/id_ed25519.pub"), encoding: .utf8)
    }
}
