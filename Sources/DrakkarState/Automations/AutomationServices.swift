import DrakkarModel
import DrakkarServices
import Foundation

/// What the stores of automations, connections and the Inbox call; the composition root passes the real ones.
package struct AutomationServices: Sendable {
    /// Drakkar's Application Support folder, where the background program's files are.
    package var folder: AppSupportFolder
    package var store: any AutomationStore
    package var connections: ConnectionsConfig
    /// What the app asks of the background program.
    package var background: AutomationBackgroundControl
    /// The launchd job of the background program.
    package var launchAgent: AutomationLaunchAgent
    /// Whether this process runs from a `.app`: a job must not point at a build folder.
    package var isFromApp: Bool
    /// Whether the data folder is the user's own: a job would run that folder's automations forever.
    package var usesStandardFolder: Bool
    /// Tests connections' servers.
    package var client: MCPClient
    /// Runs `ssh-keyscan` and `ssh-keygen`.
    package var processes: any ProcessRunner
    /// The user's home folder, where the agent's own settings are.
    package var home: URL
    /// Where a deleted Inbox item's file goes: the Finder's Trash, or a test's own folder.
    package var trash: FlowTrash
    /// The current moment; tests set it.
    package var now: @Sendable () -> Date

    package init(
        folder: AppSupportFolder,
        store: any AutomationStore,
        connections: ConnectionsConfig,
        background: AutomationBackgroundControl,
        launchAgent: AutomationLaunchAgent,
        isFromApp: Bool,
        usesStandardFolder: Bool,
        client: MCPClient,
        processes: any ProcessRunner,
        home: URL,
        trash: @escaping FlowTrash,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.folder = folder
        self.store = store
        self.connections = connections
        self.background = background
        self.launchAgent = launchAgent
        self.isFromApp = isFromApp
        self.usesStandardFolder = usesStandardFolder
        self.client = client
        self.processes = processes
        self.home = home
        self.trash = trash
        self.now = now
    }
}

/// Runs a read of the program's files away from the main thread.
@concurrent
func readingFiles<Value: Sendable>(_ read: @Sendable () -> Value) async -> Value {
    read()
}
