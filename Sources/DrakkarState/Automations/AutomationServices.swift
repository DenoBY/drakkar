import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

/// What the stores of automations, connections and the Inbox call; the composition root passes the real ones.
package struct AutomationServices: Sendable {
    /// Drakkar's Application Support folder, where the background program's files are.
    package var folder: AppSupportFolder
    /// The automations' folders, on this Mac's host.
    package var store: any AutomationStore
    /// The runs and the scheduler's requests, on this Mac's host.
    package var host: HostAutomations
    /// The Inbox, on this Mac's host.
    package var inbox: HostInbox
    package var connections: ConnectionsConfig
    /// Starts and wakes the background program, and keeps its launchd job.
    package var background: AutomationBackgroundControl
    /// The launchd job of the background program.
    package var launchAgent: AutomationLaunchAgent
    /// Whether this process runs from a `.app`: a job must not point at a build folder.
    package var isFromApp: Bool
    /// Whether the data folder is the user's own: a job would run that folder's automations forever.
    package var usesStandardFolder: Bool
    /// Tests connections' servers.
    package var client: MCPClient
    /// Calls connections for the agents in panes.
    package var gateway: MacConnectionGateway
    /// Signs this Mac and the servers in to connections' MCP servers.
    package var signIns: any MCPSignInService
    /// The renames of connections the servers' sign-ins still have to follow.
    package var renameQueue: SignInRenameQueue
    /// Opens a sign-in's page in the browser, `false` when it could not; the composition root passes the system's.
    package var openInBrowser: @Sendable (URL) async -> Bool
    /// Who saved connections and automations through Drakkar's tools.
    package var agentChanges: AgentChangeLog
    /// Which version of each automation the user was already told changed.
    package var toldChanges: AutomationChangeLog
    /// How the last call of each connection went.
    package var callJournal: ConnectionCallJournal
    /// The host keys SSH connections trust.
    package var knownHosts: SSHKnownHosts
    /// Signs in to SSH connections' hosts, for their tests.
    package var sshRunner: SSHConnectionRunner
    /// The files of the Inbox's terminal sessions.
    package var sessionFolder: AutomationSessionFolder
    /// The user's home folder, where the agent's own settings are.
    package var home: URL
    /// The current moment; tests set it.
    package var now: @Sendable () -> Date

    package init(
        folder: AppSupportFolder,
        host: HostAutomations,
        inbox: HostInbox,
        store: (any AutomationStore)? = nil,
        connections: ConnectionsConfig,
        background: AutomationBackgroundControl,
        launchAgent: AutomationLaunchAgent,
        isFromApp: Bool,
        usesStandardFolder: Bool,
        client: MCPClient,
        agentChanges: AgentChangeLog,
        toldChanges: AutomationChangeLog,
        callJournal: ConnectionCallJournal,
        knownHosts: SSHKnownHosts,
        sshRunner: SSHConnectionRunner,
        sessionFolder: AutomationSessionFolder,
        home: URL,
        gateway: MacConnectionGateway,
        signIns: any MCPSignInService,
        renameQueue: SignInRenameQueue,
        openInBrowser: @escaping @Sendable (URL) async -> Bool = { _ in false },
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.folder = folder
        self.host = host
        self.inbox = inbox
        self.store = store ?? host
        self.connections = connections
        self.background = background
        self.launchAgent = launchAgent
        self.isFromApp = isFromApp
        self.usesStandardFolder = usesStandardFolder
        self.client = client
        self.gateway = gateway
        self.signIns = signIns
        self.renameQueue = renameQueue
        self.openInBrowser = openInBrowser
        self.agentChanges = agentChanges
        self.toldChanges = toldChanges
        self.callJournal = callJournal
        self.knownHosts = knownHosts
        self.sshRunner = sshRunner
        self.sessionFolder = sessionFolder
        self.home = home
        self.now = now
    }
}

/// Runs a read of the program's files away from the main thread.
@concurrent
func readingFiles<Value: Sendable>(_ read: @Sendable () -> Value) async -> Value {
    read()
}
