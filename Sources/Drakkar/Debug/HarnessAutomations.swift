#if DEBUG
import DrakkarCore
import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarState
import Foundation
import Synchronization

/// The automations of a harness: a host of their own over the harness's data folder, as the app's host serves the
/// app's, with nothing that runs.
enum HarnessAutomations {
    /// The hosts made, kept as long as the harness runs: the services keep only their clients.
    private static let hosts = Mutex<[LocalHost]>([])

    /// The client of that host, connected; the harness's stores call it.
    ///
    /// - Parameters:
    ///   - folder: The harness's data folder.
    ///   - connections: The harness's connections, the window's too.
    ///   - trash: Where a deleted folder or Inbox item goes.
    /// - Returns: The client, whose calls wait for its first connection.
    static func client(
        folder: AppSupportFolder,
        connections: ConnectionServices,
        trash: @escaping AutomationTrash
    ) -> HostClient {
        let parts = MacAutomationParts.make(
            folder: folder,
            connections: connections.config,
            trash: trash,
            banners: { _ in },
            settings: { Settings() },
            headlessClaude: HeadlessClaude(locator: { _ in MissingClaude() }, searchesPath: false)
        )
        let host = AppDelegate.makeThisMacEngine(
            trash: { _ = try trash($0) },
            storage: .inMemory,
            claude: ClaudeFolders(root: folder.url.appending(path: "claude", directoryHint: .isDirectory)),
            home: folder.url,
            connections: MacConnectionsBook(services: connections, folder: folder, removesLeftValues: false),
            automations: parts
        ).host
        hosts.withLock { $0.append(host) }
        // Its calls wait for this first connection.
        Task { try? await host.client.connect(over: await host.connect()) }
        return host.client
    }
}
#endif
