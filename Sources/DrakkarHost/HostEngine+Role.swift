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

        var hookRoutes: Set<HookRoute> {
            switch self {
            case .userMac: HookRoute.withShim
            case .server: HookRoute.withoutShim
            case .scheduler: []
            }
        }

        var windowAnswersTools: Bool { self != .server }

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
        HostEngine(
            role: .userMac,
            identity: identity,
            platform: platform,
            storage: storage,
            adapters: adapters,
            home: home,
            languageServers: languageServers,
            connections: connections,
            automations: automations,
            ask: ask,
            flowPlugins: flowPlugins,
            flowFold: flowFold,
            keepAwake: keepAwake
        )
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
        HostEngine(
            role: .server,
            identity: identity,
            platform: platform,
            storage: storage,
            adapters: adapters,
            home: home,
            gitAccess: gitAccess,
            languageServers: languageServers,
            connections: ServerConnectionsBook(
                store: connections,
                machineFolder: automations?.folder,
                processes: platform.processes,
                log: platform.log
            ),
            connectionReplica: connections,
            automations: automations,
            ask: ask,
            daemon: daemon,
            flowPlugins: flowPlugins,
            configuration: configuration,
            retireWait: retireWait
        )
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
        HostEngine(
            role: .scheduler,
            identity: identity,
            platform: platform,
            storage: .inMemory,
            adapters: adapters,
            keepAwake: keepAwake
        )
    }
}
