import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension HostEngine {
    /// The machine an engine serves, which decides what it does beyond what every host does.
    package enum Role: Sendable, Hashable {
        /// The engine of the app on the user's Mac: the app's window answers what its agents ask of the Mac's own
        /// data.
        case userMac
        /// The daemon of a server: it launches agents of its own (`agent.run`) and answers them through `/mcp`.
        case server
        /// The Mac's background program that runs automations while the app is closed: it keeps nothing.
        case scheduler

        /// The machine in the words of the agents' tools.
        var machine: AutomationToolMachine { self == .server ? .server : .mac }

        /// Whether the workspaces its agents create and the agents it starts in them go to the data folder: a
        /// server's outlive every client.
        var keepsChildStarts: Bool { self == .server }

        var hookRoutes: Set<HookRoute> { self == .userMac ? HookRoute.withShim : HookRoute.withoutShim }

        var windowAnswersTools: Bool { self == .userMac }

        /// Whether the index of the sessions names them by workspace, as a server's agents start in its workspaces.
        var indexesSessionsByWorkspace: Bool { self == .server }

        /// Whether the agent of Scratch reaches backlogs and flows here: only the user's Mac keeps those.
        var servesScratchBacklogAndFlows: Bool { self != .server }

        /// Whether its own agent of Scratch has the automation tools: the user's Mac's is the window's, which asks
        /// every machine for theirs; a server's calls its engine only for connections.
        var scratchHasAutomationTools: Bool { self != .server }

        /// Whether Settings › Connections and the agents change the machine's connections: only the user's Mac's
        /// own; a server keeps a copy that only the Mac's sync changes.
        var editsConnections: Bool { self == .userMac }

        /// Whether a window's word that the caller is the agent of its Scratch holds for the connection tools: only on
        /// the user's Mac, whose window's Scratch it is.
        var servesWindowScratchConnections: Bool { self == .userMac }

        /// Whether the journal of notices goes to the data folder: not the scheduler's, whose notices no client reads.
        var keepsNotices: Bool { self != .scheduler }

        /// Whether the copy of the Mac's flows and the agents' proposals go to the data folder: only a server's, as
        /// the app sends its flows each launch and takes its agents' proposals at once.
        var keepsFlows: Bool { self == .server }
    }

    /// What an engine is made of.
    ///
    /// Only the factories of this file make one, so an engine has a part only when a machine of its role has it.
    struct Given {
        let role: Role
        let identity: Identity
        let platform: any HostPlatform
        /// Where it keeps the backlogs, Review's notes and the projects' preferences, the index of the sessions and
        /// the workspace run log.
        let storage: HostStorage
        /// The agents it runs: whose hooks it reads, whose sessions it reads, whose files its workspaces sync and
        /// whose copy folders git leaves out; their setups, where the host installs and signs them in for its agents,
        /// are what `agentSetup.*` serves and `agent.run` launches.
        let adapters: HostAgentAdapters
        /// The user's home folder, for the agents' rules of where their copies live.
        let home: URL
        let background = TaskBag()
        /// The server's own way to its projects' remotes, which `gitAccess.*` serves; `nil` where git is the user's
        /// own, as on a Mac.
        fileprivate(set) var gitAccess: GitAccess?
        /// Where the editors' language servers, which `lsp.*` runs, find their programs; `nil` for a host that runs
        /// none.
        fileprivate(set) var languageServers: LanguageServerSetup?
        /// The machine's connections, which its agents' connection tools reach: the user's Mac's own, which
        /// `connectionBook.*` changes, or the copy of them a server keeps (``ServerConnectionsBook``); `nil` for a
        /// host without them.
        fileprivate(set) var connections: (any ConnectionsBook)?
        fileprivate(set) var connectionEdits: (any ConnectionsBookEdits)?
        /// The copy of the Mac's connections a server keeps, which `connection.*` serves to the Mac's sync and whose
        /// sign-ins the `connectionSignIns` topic tells; only a server's.
        fileprivate(set) var replica: ConnectionStore?
        /// The machine's automations, which `automation.*` and `inbox.*` serve and the topics `automations`, `runs`,
        /// `inbox` and `automationRequests` follow; `nil` for a host without them.
        fileprivate(set) var automations: AutomationRunnerParts?
        /// What answers questions about the code of the machine's copies, which `ask.*` serves; `nil` for a host
        /// without them.
        fileprivate(set) var ask: AskParts?
        fileprivate(set) var daemon: (any HostDaemonControl)?
        fileprivate(set) var flowPlugins: FlowPluginSetup?
        /// Folds a title for the id of a line or set a flow tool adds, as the Mac's flows name them.
        ///
        /// The app's on this Mac. A server only lowercases it, as its build lacks the transliteration of full
        /// Foundation, so the id of a title in another script may differ from the Mac's.
        fileprivate(set) var flowFold: @Sendable (String) -> String = { $0.lowercased() }
        fileprivate(set) var keepAwake = false
        fileprivate(set) var configuration = FrameConnection.Configuration()
        fileprivate(set) var retireWait = HostEngine.retireWait
        fileprivate(set) var seams = TestSeams()

        fileprivate init(
            role: Role,
            identity: Identity,
            platform: any HostPlatform,
            storage: HostStorage,
            adapters: HostAgentAdapters,
            home: URL
        ) {
            self.role = role
            self.identity = identity
            self.platform = platform
            self.storage = storage
            self.adapters = adapters
            self.home = home
        }

        fileprivate mutating func keepMacBook(_ book: (any ConnectionsBook)?) {
            assert(book == nil || book?.edits != nil, "The Mac's book changes")
            connections = book
            connectionEdits = book?.edits
        }

        /// Keeps the copy of the Mac's connections and the book over it, or `book` in its place.
        fileprivate mutating func keepReplica(_ store: ConnectionStore?, book: (any ConnectionsBook)? = nil) {
            replica = store
            connections =
                book
                ?? store.map {
                    ServerConnectionsBook(
                        store: $0,
                        machineFolder: automations?.folder,
                        processes: platform.processes,
                        log: platform.log
                    )
                }
        }
    }

    /// What only a test puts in place of an engine's own parts: each is the engine's own unless given.
    package struct TestSeams {
        /// Runs the commands of the flows' checks in place of the platform's programs, such as a test's script; `nil`
        /// runs them as the platform runs any program.
        package var flowCommands: (any ProcessRunner)?
        /// How long nothing has to work before the machine may sleep again.
        package var awakeReleaseDelay: Duration
        /// How long it waits, and how often it checks, for the turns of its agents.
        package var turnTimings: AgentTurnTimings
        /// How long the Undo of a deleted connection works.
        package var connectionUndoWindow: Duration
        /// What the agents' session registry tells of their processes, each time it changes; `nil` for the registry
        /// the default agent's adapter reads.
        package var liveSessions: (@Sendable () -> AsyncStream<[AgentPresence]>)?
        /// Reads the projects' lists of workspaces in place of the disk, such as a client's fake repository, whose
        /// projects ``layOut(_:as:)`` gives; `nil` reads the disk.
        package var listInventory: (any WorktreeInventory)?
        /// What the engine's own Deletes remove with, check processes with and time their wait for the clients with,
        /// in place of its own, such as a test's spies over the same disk.
        package var deleteParts: DeleteParts
        /// Reads the projects' workspace settings for the engine's maker in place of the disk, such as a test's gate
        /// over it; `nil` reads the disk.
        package var settingsFiles: (any WorkspaceSettingsReading)?

        package init(
            flowCommands: (any ProcessRunner)? = nil,
            awakeReleaseDelay: Duration = HostEngine.awakeReleaseDelay,
            turnTimings: AgentTurnTimings = AgentTurnTimings(),
            connectionUndoWindow: Duration = RemovedConnection.undoWindow,
            liveSessions: (@Sendable () -> AsyncStream<[AgentPresence]>)? = nil,
            listInventory: (any WorktreeInventory)? = nil,
            deleteParts: DeleteParts = DeleteParts(),
            settingsFiles: (any WorkspaceSettingsReading)? = nil
        ) {
            self.flowCommands = flowCommands
            self.awakeReleaseDelay = awakeReleaseDelay
            self.turnTimings = turnTimings
            self.connectionUndoWindow = connectionUndoWindow
            self.liveSessions = liveSessions
            self.listInventory = listInventory
            self.deleteParts = deleteParts
            self.settingsFiles = settingsFiles
        }
    }

    /// The engine of the app on the user's Mac.
    ///
    /// - Parameters:
    ///   - identity: Who the host is in the handshake.
    ///   - platform: The Mac.
    ///   - storage: Where it keeps the backlogs, Review's notes and the projects' preferences.
    ///   - adapters: The agents it runs.
    ///   - home: The user's home folder.
    ///   - languageServers: Where the editors' language servers find their programs.
    ///   - connections: The Mac's connections; `nil` for none.
    ///   - automations: The Mac's automations; `nil` for none.
    ///   - ask: What answers questions about the code of the Mac's copies; `nil` for none.
    ///   - flowPlugins: Where it builds its agents' flow plugins; `nil` builds none.
    ///   - flowFold: Folds a title for the id of a line or set a flow tool adds, as the app's windows name them.
    ///   - keepAwake: The user's setting: keep the Mac awake while its agents and automations work.
    /// - Returns: The engine, its role ``Role/userMac``.
    package static func userMac(  // swiftlint:disable:this function_parameter_count - the app builds each part
        identity: Identity,
        platform: any HostPlatform,
        storage: HostStorage,
        adapters: HostAgentAdapters,
        home: URL,
        languageServers: LanguageServerSetup,
        connections: (any ConnectionsBook)?,
        automations: AutomationRunnerParts?,
        ask: AskParts?,
        flowPlugins: FlowPluginSetup?,
        flowFold: @escaping @Sendable (String) -> String,
        keepAwake: Bool
    ) -> HostEngine {
        var given = Given(
            role: .userMac,
            identity: identity,
            platform: platform,
            storage: storage,
            adapters: adapters,
            home: home
        )
        given.languageServers = languageServers
        given.keepMacBook(connections)
        given.automations = automations
        given.ask = ask
        given.flowPlugins = flowPlugins
        given.flowFold = flowFold
        given.keepAwake = keepAwake
        return HostEngine(given)
    }

    /// The engine of a server's daemon.
    ///
    /// - Parameters:
    ///   - identity: Who the host is in the handshake.
    ///   - platform: The server.
    ///   - storage: Where it keeps its data.
    ///   - adapters: The agents it runs and launches.
    ///   - home: The user's home folder.
    ///   - gitAccess: The server's own way to its projects' remotes.
    ///   - languageServers: Where the editors' language servers find their programs.
    ///   - connections: The copy of the Mac's connections it keeps.
    ///   - automations: The server's automations; `nil` when their folder cannot be made.
    ///   - ask: What answers questions about the code of the server's copies.
    ///   - daemon: The daemon the engine runs in.
    ///   - flowPlugins: Where it builds its agents' flow plugins; `nil` builds none.
    ///   - configuration: The timings of its connections.
    ///   - retireWait: How long a Delete waits for the clients to retire the tabs of its folders.
    /// - Returns: The engine, its role ``Role/server``.
    package static func server(  // swiftlint:disable:this function_parameter_count - the daemon builds each part
        identity: Identity,
        platform: any HostPlatform,
        storage: HostStorage,
        adapters: HostAgentAdapters,
        home: URL,
        gitAccess: GitAccess,
        languageServers: LanguageServerSetup,
        connections: ConnectionStore,
        automations: AutomationRunnerParts?,
        ask: AskParts,
        daemon: any HostDaemonControl,
        flowPlugins: FlowPluginSetup?,
        configuration: FrameConnection.Configuration,
        retireWait: Duration
    ) -> HostEngine {
        var given = Given(
            role: .server,
            identity: identity,
            platform: platform,
            storage: storage,
            adapters: adapters,
            home: home
        )
        given.gitAccess = gitAccess
        given.languageServers = languageServers
        given.automations = automations
        given.keepReplica(connections)
        given.ask = ask
        given.daemon = daemon
        given.flowPlugins = flowPlugins
        given.configuration = configuration
        given.retireWait = retireWait
        return HostEngine(given)
    }

    /// The engine of the Mac's background program that runs automations: its storage is in memory.
    ///
    /// - Parameters:
    ///   - identity: Who the host is in the handshake.
    ///   - platform: The Mac.
    ///   - adapters: The agents its runs start.
    ///   - keepAwake: The user's setting: keep the Mac awake while the runs work.
    /// - Returns: The engine, its role ``Role/scheduler``.
    package static func scheduler(
        identity: Identity,
        platform: any HostPlatform,
        adapters: HostAgentAdapters,
        keepAwake: Bool
    ) -> HostEngine {
        var given = Given(
            role: .scheduler,
            identity: identity,
            platform: platform,
            storage: .inMemory,
            adapters: adapters,
            home: FileManager.default.homeDirectoryForCurrentUser
        )
        given.keepAwake = keepAwake
        return HostEngine(given)
    }
}

extension HostEngine {
    /// The engine of the user's Mac for a test, which may leave out any part the app gives its own.
    ///
    /// - Parameters:
    ///   - identity: Who the host is in the handshake.
    ///   - platform: The Mac.
    ///   - storage: Where it keeps its data.
    ///   - adapters: The agents it runs.
    ///   - home: The user's home folder.
    ///   - languageServers: Where the editors' language servers find their programs; `nil` runs none.
    ///   - connections: The Mac's connections; `nil` for none.
    ///   - automations: The Mac's automations; `nil` for none.
    ///   - ask: What answers questions about the code of the Mac's copies; `nil` for none.
    ///   - flowPlugins: Where it builds its agents' flow plugins; `nil` builds none.
    ///   - flowFold: Folds a title for the id of a line or set a flow tool adds; `nil` only lowercases it.
    ///   - keepAwake: The user's setting: keep the Mac awake while its agents and automations work.
    ///   - seams: What the test puts in place of the engine's own parts.
    /// - Returns: The engine, its role ``Role/userMac``.
    package static func userMacForTests(
        identity: Identity,
        platform: any HostPlatform,
        storage: HostStorage,
        adapters: HostAgentAdapters,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        languageServers: LanguageServerSetup? = nil,
        connections: (any ConnectionsBook)? = nil,
        automations: AutomationRunnerParts? = nil,
        ask: AskParts? = nil,
        flowPlugins: FlowPluginSetup? = nil,
        flowFold: (@Sendable (String) -> String)? = nil,
        keepAwake: Bool = false,
        seams: TestSeams = TestSeams()
    ) -> HostEngine {
        var given = Given(
            role: .userMac,
            identity: identity,
            platform: platform,
            storage: storage,
            adapters: adapters,
            home: home
        )
        given.languageServers = languageServers
        given.keepMacBook(connections)
        given.automations = automations
        given.ask = ask
        given.flowPlugins = flowPlugins
        if let flowFold { given.flowFold = flowFold }
        given.keepAwake = keepAwake
        given.seams = seams
        return HostEngine(given)
    }

    /// The engine of a server for a test, in no daemon, which may leave out any other part a daemon gives its own.
    ///
    /// - Parameters:
    ///   - identity: Who the host is in the handshake.
    ///   - platform: The server.
    ///   - storage: Where it keeps its data.
    ///   - adapters: The agents it runs and launches.
    ///   - home: The user's home folder.
    ///   - gitAccess: The server's own way to its projects' remotes; `nil` for none.
    ///   - languageServers: Where the editors' language servers find their programs; `nil` runs none.
    ///   - connections: The copy of the Mac's connections it keeps; `nil` for none.
    ///   - book: What its agents' connection tools reach in place of the book over `connections`, such as a test's
    ///     connections in memory.
    ///   - automations: The server's automations; `nil` for none.
    ///   - ask: What answers questions about the code of the server's copies; `nil` for none.
    ///   - flowPlugins: Where it builds its agents' flow plugins; `nil` builds none.
    ///   - seams: What the test puts in place of the engine's own parts.
    /// - Returns: The engine, its role ``Role/server``.
    package static func serverForTests(
        identity: Identity,
        platform: any HostPlatform,
        storage: HostStorage,
        adapters: HostAgentAdapters,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        gitAccess: GitAccess? = nil,
        languageServers: LanguageServerSetup? = nil,
        connections: ConnectionStore? = nil,
        book: (any ConnectionsBook)? = nil,
        automations: AutomationRunnerParts? = nil,
        ask: AskParts? = nil,
        flowPlugins: FlowPluginSetup? = nil,
        seams: TestSeams = TestSeams()
    ) -> HostEngine {
        var given = Given(
            role: .server,
            identity: identity,
            platform: platform,
            storage: storage,
            adapters: adapters,
            home: home
        )
        given.gitAccess = gitAccess
        given.languageServers = languageServers
        given.automations = automations
        given.keepReplica(connections, book: book)
        given.ask = ask
        given.flowPlugins = flowPlugins
        given.seams = seams
        return HostEngine(given)
    }

    /// The engine of the Mac's background program for a test.
    ///
    /// - Parameters:
    ///   - identity: Who the host is in the handshake.
    ///   - platform: The Mac.
    ///   - adapters: The agents its runs start.
    ///   - storage: Where it keeps its data: in memory, as the program's, unless the test reads what it keeps.
    ///   - keepAwake: The user's setting: keep the Mac awake while the runs work.
    ///   - seams: What the test puts in place of the engine's own parts.
    /// - Returns: The engine, its role ``Role/scheduler``.
    package static func schedulerForTests(
        identity: Identity,
        platform: any HostPlatform,
        adapters: HostAgentAdapters,
        storage: HostStorage = .inMemory,
        keepAwake: Bool = false,
        seams: TestSeams = TestSeams()
    ) -> HostEngine {
        var given = Given(
            role: .scheduler,
            identity: identity,
            platform: platform,
            storage: storage,
            adapters: adapters,
            home: FileManager.default.homeDirectoryForCurrentUser
        )
        given.keepAwake = keepAwake
        given.seams = seams
        return HostEngine(given)
    }
}
