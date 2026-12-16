import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

/// The services the stores call; the composition root passes the real ones, tests pass fakes.
package struct StoreServices: Sendable {
    /// The id of this Mac's host, which names this Mac's places; ``AppStore`` sets it from the ``LocalHost``
    /// it connects to.
    package internal(set) var thisMacId = HostID(rawValue: "this-mac")
    /// The server whose place these services reach, and the client of its host; `nil` for this Mac's
    /// (``onServer(_:client:home:)``).
    package internal(set) var server: (id: HostID, client: HostClient)?
    /// The home folder of the user of ``server``.
    package internal(set) var serverHome: URL?
    package var git: any GitClient
    /// Runs every `git fetch`: coalesces overlapping ones and remembers when each repository was fetched.
    package internal(set) var fetcher: RepositoryFetcher
    package var worktrees: any WorktreeManager
    /// Runs each agent: finds its program, starts its sessions and reads its own status line.
    package var adapters: AgentAdapterSet
    package var hookServer: any HookServer
    package var sessions: any SessionStore
    package var settings: any SettingsStore
    package var appState: any AppStateStore
    package var notifier: any Notifier
    /// Follows the app's own data, such as automations and the Inbox.
    package var fileWatcher: any FileWatcher
    /// Follows the folders of projects on their machine: `files.watch` of its host.
    package var folderWatcher: any FolderWatcher
    /// Tells whether files and folders exist.
    package var files: any FileProbe
    /// Reads and writes the files of the projects' workspace settings on their machine.
    package var workspaceSettings: any WorkspaceSettingsStore
    /// Environment the panes inherit, for the proxy exceptions of the launchers.
    package var environment: [String: String]
    /// Plays the sound of a notice shown inside the app: a macOS sound by name or a file of the user's.
    package var playSound: @Sendable (NotificationSound) -> Void
    /// Lets an agent typed in a shell pane report to it; `nil` leaves shells as they are.
    package var shellIntegration: ShellIntegration?
    /// Lists and classifies the repository's worktrees, and forgets one whose folder is gone, on its machine.
    package var inventory: any WorktreeInventory
    /// Finds what keeps worktrees busy on their machine; it walks every process of the user, so it is asked on
    /// demand.
    package var occupancy: any WorktreeOccupancy
    /// The flows on disk; `nil` runs the agents without flows.
    package var flowStore: (any FlowStore)?
    /// Where this Mac's host builds the flows' plugins and the projects' plugin folders; `nil` passes no `--plugin-dir`.
    package var flowPlugins: (any FlowPlugins)?
    /// Imports plugins, agents and skills into flows and exports flows; `nil` offers neither.
    package var flowImports: (any FlowPluginImports)?
    /// Keeps the projects' backlogs between launches; `nil` keeps them only while Drakkar runs.
    package var backlog: (any BacklogStorage)?
    /// Keeps what Drakkar knows about each project between launches; `nil` keeps it only while Drakkar runs.
    package var preferences: (any ProjectPreferencesStorage)?
    /// Reads the command line of the program running in a pane of this Mac, for "Close the pane?": this Mac's
    /// process table, as its host reads it.
    package var commandLines: any ProcessCommandLines
    /// Finds and stops what agents left running in a worktree Delete removes, on its machine.
    package var leftBehind: any LeftBehindProcesses
    /// Carries the edits of the copies' own agent files to and from their bases.
    package var agentFiles: any AgentFilesSyncing
    /// Tells what new workspaces miss and which agent files git ignores, and fills agents' copies.
    package var workspaceFiles: any WorkspaceFileTools
    /// True when the first New workspace of a project never set up asks "Set up workspaces for …?";
    /// off in tests, so their New workspace makes the workspace at once.
    package var asksFirstWorkspaceSetup: Bool
    /// The last setup and teardown run of each workspace, for `workspace_settings`.
    package var workspaceRuns: any WorkspaceRunRecording
    /// This Drakkar's support folder, which agents' copies name in their marker; `nil` takes every copy
    /// for this Drakkar's.
    package var supportFolder: URL?
    /// What the agents' adapters tell about their files, copies and locks.
    package var agents: AgentRegistry
    /// Makes a folder of Drakkar's own, with what leads to it.
    package var createFolder: @Sendable (URL) throws -> Void
    /// Automations, connections and the Inbox; `nil` leaves those stores empty.
    package var automations: AutomationServices?
    /// Builds what a store of a server's place reads and changes there, over the server's host; `nil` keeps
    /// servers' places out of the windows.
    package var serverParts: (@MainActor @Sendable (ServerPlace) -> MachineParts)?
    /// What the screens of a server's place call there; `nil` for this Mac's, whose screens have their own.
    package internal(set) var screens: PlaceScreens?
    /// Keeps what this Mac last knew of each server, for while it does not answer; `nil` keeps nothing.
    package var machineCache: (any MachineCacheStoring)?
    /// Shows the terminals of servers' sessions in panes; `nil` leaves a server's pane without one.
    package var serverTerminals: (any ServerTerminals)?
    /// Reads what the servers that sync connections get; `nil` syncs nothing.
    package var connectionsSource: (any ConnectionsSourceReading)?
    /// What the proxy of the agents takes; `nil` leaves the machines' agents without one from Drakkar.
    package var agentProxy: AgentProxyServices?
    /// This Mac's agent of a kind as a move of a workspace reaches it, given its program of Settings and the proxy
    /// Drakkar sets for this Mac's agents, which its update downloads through; `nil` leaves this Mac's agents out of
    /// moves, which then check only a server's.
    package var thisMacMoveAgent:
        (@Sendable (_ kind: AgentKind, _ configuredPath: String?, _ proxy: AgentProxy?) -> (any MoveAgent)?)?

    package init(
        git: any GitClient,
        worktrees: any WorktreeManager,
        adapters: AgentAdapterSet,
        hookServer: any HookServer,
        sessions: any SessionStore,
        settings: any SettingsStore,
        appState: any AppStateStore,
        notifier: any Notifier,
        fileWatcher: any FileWatcher,
        folderWatcher: any FolderWatcher,
        files: any FileProbe,
        workspaceSettings: any WorkspaceSettingsStore,
        agentFiles: any AgentFilesSyncing,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        playSound: @escaping @Sendable (NotificationSound) -> Void = { _ in },
        shellIntegration: ShellIntegration? = nil,
        inventory: any WorktreeInventory,
        occupancy: any WorktreeOccupancy,
        flowStore: (any FlowStore)? = nil,
        flowPlugins: (any FlowPlugins)? = nil,
        flowImports: (any FlowPluginImports)? = nil,
        backlog: (any BacklogStorage)? = nil,
        preferences: (any ProjectPreferencesStorage)? = nil,
        commandLines: any ProcessCommandLines,
        leftBehind: any LeftBehindProcesses,
        workspaceFiles: (any WorkspaceFileTools)? = nil,
        asksFirstWorkspaceSetup: Bool = false,
        workspaceRuns: any WorkspaceRunRecording = WorkspaceRunCache(send: nil),
        supportFolder: URL? = nil,
        agents: AgentRegistry = AgentDefinitions.known.registry,
        createFolder: @escaping @Sendable (URL) throws -> Void = StoreServices.createFolder(at:),
        automations: AutomationServices? = nil
    ) {
        self.automations = automations
        self.agents = agents
        self.createFolder = createFolder
        self.git = git
        fetcher = RepositoryFetcher(git: git)
        self.worktrees = worktrees
        self.adapters = adapters
        self.hookServer = hookServer
        self.sessions = sessions
        self.settings = settings
        self.appState = appState
        self.notifier = notifier
        self.fileWatcher = fileWatcher
        self.folderWatcher = folderWatcher
        self.files = files
        self.workspaceSettings = workspaceSettings
        self.environment = environment
        self.playSound = playSound
        self.shellIntegration = shellIntegration
        self.inventory = inventory
        self.occupancy = occupancy
        self.flowStore = flowStore
        self.flowPlugins = flowPlugins
        self.flowImports = flowImports
        self.backlog = backlog
        self.preferences = preferences
        self.commandLines = commandLines
        self.leftBehind = leftBehind
        self.agentFiles = agentFiles
        self.workspaceFiles =
            workspaceFiles
            ?? LocalWorkspaceFileTools(
                git: git,
                settings: workspaceSettings
            )
        self.asksFirstWorkspaceSetup = asksFirstWorkspaceSetup
        self.workspaceRuns = workspaceRuns
        self.supportFolder = supportFolder
    }

    /// Makes the folder `url` with what leads to it.
    nonisolated static func createFolder(at url: URL) throws {
        try FolderMaker().make(at: url)
    }
}
