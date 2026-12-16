import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

/// What a project's store reads and changes on its machine: its git, workspaces, files and sessions, all through
/// the machine's host.
package nonisolated struct MachineParts: Sendable {
    package var git: any GitClient
    /// Runs every `git fetch` of the machine over ``git``.
    package var fetcher: RepositoryFetcher
    package var worktrees: any WorktreeManager
    package var sessions: any SessionStore
    package var folderWatcher: any FolderWatcher
    package var files: any FileProbe
    package var workspaceSettings: any WorkspaceSettingsStore
    package var agentFiles: any AgentFilesSyncing
    package var inventory: any WorktreeInventory
    package var occupancy: any WorktreeOccupancy
    package var leftBehind: any LeftBehindProcesses
    package var backlog: (any BacklogStorage)?
    package var preferences: (any ProjectPreferencesStorage)?
    package var workspaceRuns: any WorkspaceRunRecording
    /// Tells what new workspaces miss and which agent files git ignores, over ``git`` and ``workspaceSettings``.
    package var workspaceFiles: any WorkspaceFileTools
    /// What the place's Review, Files and Git windows call there.
    package var screens: PlaceScreens

    package init(
        git: any GitClient,
        fetcher: RepositoryFetcher,
        worktrees: any WorktreeManager,
        sessions: any SessionStore,
        folderWatcher: any FolderWatcher,
        files: any FileProbe,
        workspaceSettings: any WorkspaceSettingsStore,
        agentFiles: any AgentFilesSyncing,
        inventory: any WorktreeInventory,
        occupancy: any WorktreeOccupancy,
        leftBehind: any LeftBehindProcesses,
        backlog: (any BacklogStorage)?,
        preferences: (any ProjectPreferencesStorage)?,
        workspaceRuns: any WorkspaceRunRecording,
        workspaceFiles: any WorkspaceFileTools,
        screens: PlaceScreens
    ) {
        self.git = git
        self.fetcher = fetcher
        self.worktrees = worktrees
        self.sessions = sessions
        self.folderWatcher = folderWatcher
        self.files = files
        self.workspaceSettings = workspaceSettings
        self.agentFiles = agentFiles
        self.inventory = inventory
        self.occupancy = occupancy
        self.leftBehind = leftBehind
        self.backlog = backlog
        self.preferences = preferences
        self.workspaceRuns = workspaceRuns
        self.workspaceFiles = workspaceFiles
        self.screens = screens
    }
}

/// What the screens of a server's place call there beyond its store's own services: the Git windows, Review and
/// Files with the editor's language servers.
package nonisolated struct PlaceScreens: Sendable {
    package var git: GitScreenServices
    package var review: ReviewServices
    package var files: FilesServices

    package init(git: GitScreenServices, review: ReviewServices, files: FilesServices) {
        self.git = git
        self.review = review
        self.files = files
    }
}

/// Shows a server's terminal sessions in panes of this Mac: the pane's surface runs a helper that attaches to the
/// session over the server's one connection.
package nonisolated protocol ServerTerminals: Sendable {
    /// Returns what the surface of `pane` runs to show `session` of the server `client` reaches; `nil` when nothing
    /// on this Mac can attach.
    func attach(pane: UUID, to session: TerminalSessionID, on client: HostClient, size: TerminalSize) async
        -> PaneCommand?

    /// Lets go of the attach of `pane`: its surface is gone or shows another session.
    func release(pane: UUID) async

    /// Returns once the surface of `pane` is attached to its session, so what it types reaches the server.
    ///
    /// - Returns: False when it was not within `limit`.
    func waitAttached(pane: UUID, within limit: Duration) async -> Bool

    /// Returns when the connection to the machine of `pane` dropped, for a pane whose session was gone once the
    /// machine answered again with a host started anew, as after the machine restarted; `nil` for any other pane.
    func endedWithMachine(pane: UUID) async -> Date?
}

extension ServerTerminals {
    /// Surfaces that attach as they start, as in tests: attached at once.
    package func waitAttached(pane: UUID, within limit: Duration) async -> Bool { true }

    /// Sessions that end only with their agent, as in tests.
    package func endedWithMachine(pane: UUID) async -> Date? { nil }
}

extension StoreServices {
    /// The same services over a server's host: what a store reads and changes of its project goes to that machine;
    /// the app's own parts (settings, hooks, notifications) stay this Mac's.
    ///
    /// - Parameters:
    ///   - id: The server's host id.
    ///   - client: The client of the server's host.
    ///   - home: The server's home folder, which a Location starting with `~/` names there.
    ///   - name: The server's name in the machine list.
    /// - Returns: The services; `nil` without ``serverParts``.
    @MainActor
    package func onServer(_ id: HostID, client: HostClient, home: URL, name: String) -> StoreServices? {
        guard let make = serverParts else { return nil }
        let parts = make(ServerPlace(client: client, home: home, name: name))
        var services = self
        services.server = (id, client)
        services.serverHome = home
        services.screens = parts.screens
        services.git = parts.git
        services.fetcher = parts.fetcher
        services.worktrees = parts.worktrees
        services.sessions = parts.sessions
        services.folderWatcher = parts.folderWatcher
        services.files = parts.files
        services.workspaceSettings = parts.workspaceSettings
        services.agentFiles = parts.agentFiles
        services.inventory = parts.inventory
        services.occupancy = parts.occupancy
        services.leftBehind = parts.leftBehind
        services.backlog = parts.backlog
        services.preferences = parts.preferences
        services.workspaceRuns = parts.workspaceRuns
        services.workspaceFiles = parts.workspaceFiles
        // This Mac's process table and shell files mean nothing there.
        services.commandLines = NoCommandLines()
        services.shellIntegration = nil
        services.asksFirstWorkspaceSetup = true
        services.serverParts = nil
        return services
    }
}

/// The command lines of a machine whose processes this Mac cannot read: every process is gone to it.
struct NoCommandLines: ProcessCommandLines {
    func arguments(of pid: Int32) -> [String]? { nil }
    func environmentValue(_ name: String, of pid: Int32) -> EnvironmentLookup { .unreadable }
    func isSessionShell(_ pid: Int32) -> Bool { true }
}

/// The server a store of a place reaches, as its parts are built for it.
package nonisolated struct ServerPlace: Sendable {
    /// The client of the server's host.
    package var client: HostClient
    /// The server's home folder, which a Location starting with `~/` names there.
    package var home: URL
    /// The server's name in the machine list, which its language servers' lines show.
    package var name: String
}
