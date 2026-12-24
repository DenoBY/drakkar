import DrakkarLocalFiles
import DrakkarModel
import Foundation

/// The connections of a data folder with what reaches them, built once: the gateway of the panes' agents signs in to
/// SSH hosts and keeps how each call went with the same runner and journal Settings reads.
package struct ConnectionServices: Sendable {
    package let config: ConnectionsConfig
    /// Tests connections' servers, signed in with the folder's sign-ins.
    package let client: MCPClient
    /// How the last call of each connection went.
    package let callJournal: ConnectionCallJournal
    /// The host keys SSH connections trust.
    package let knownHosts: SSHKnownHosts
    /// Signs in to SSH connections' hosts.
    package let sshRunner: SSHConnectionRunner
    /// Calls connections for the agents in panes.
    package let gateway: MachineConnectionGateway
    /// The renames of connections the servers' sign-ins still have to follow.
    package let renameQueue: SignInRenameQueue

    /// Creates the services of the connections kept in `folder`.
    ///
    /// - Parameters:
    ///   - folder: Drakkar's data folder.
    ///   - keychain: Where the connections' secrets are.
    ///   - client: Talks to the servers.
    ///   - processes: Runs `ssh`.
    ///   - proxy: The proxy of This Mac's agents.
    package init(
        folder: AppSupportFolder,
        keychain: any KeychainStore,
        client: MCPClient,
        processes: any ProcessRunner,
        proxy: @escaping ConnectionProxySource = { nil }
    ) {
        config = ConnectionsConfig(folder: folder, keychain: keychain, proxy: proxy)
        self.client = client.serving(config)
        callJournal = Self.callJournal(of: folder)
        knownHosts = SSHKnownHosts(folder: folder, processes: processes)
        sshRunner = SSHConnectionRunner(folder: folder, connections: config, processes: processes)
        gateway = .mac(config: config, client: client, ssh: sshRunner, journal: callJournal)
        renameQueue = SignInRenameQueue(folder: folder)
    }

    package static func callJournal(of folder: AppSupportFolder) -> ConnectionCallJournal {
        ConnectionCallJournal(
            file: folder.url.appending(path: "connection-calls.json", directoryHint: .notDirectory),
            lock: folder.url.appending(path: "connection-calls.lock", directoryHint: .notDirectory),
            dates: .iso8601,
            log: DrakkarLog(.automations)
        )
    }
}
