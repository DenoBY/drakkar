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

        /// A server's agents run in its terminals and outlive every client, the Mac's run in the window's.
        var endsIdleAgents: Bool { self == .server }

        /// Whether the index of the sessions names them by workspace, as a server's agents start in its workspaces.
        var indexesSessionsByWorkspace: Bool { self == .server }

        /// Whether the agent of Scratch reaches backlogs and flows here: only the user's Mac keeps those.
        var servesScratchBacklogAndFlows: Bool { self != .server }

        /// Whether its own agent of Scratch has the automation tools: the user's Mac's is the window's, which asks
        /// every machine for theirs; a server's calls its engine only for connections.
        var scratchHasAutomationTools: Bool { self != .server }

        /// Whether a window's word that the caller is the agent of its Scratch holds for the connection tools: only on
        /// the user's Mac, whose window's Scratch it is.
        var servesWindowScratchConnections: Bool { self == .userMac }

        /// Whether the machine's connections are there for its agents: the scheduler starts none.
        var servesConnections: Bool { self != .scheduler }

        /// Whether they change here: only on the user's Mac, as a server keeps a copy that only the Mac's sync changes.
        var editsConnections: Bool { self == .userMac }

        /// Whether the copy of the Mac's flows and the agents' proposals go to the data folder: only a server's, as
        /// the app sends its flows each launch and takes its agents' proposals at once.
        var keepsFlows: Bool { self == .server }
    }

    /// What an engine is made of.
    ///
    /// Only the factories of this file make one, so an engine has a part only when a machine of its role has it.
    struct Given {
        fileprivate enum Machine {
            case userMac(MacEngineParts)
            case server(ServerEngineParts)
            case scheduler
        }

        fileprivate let machine: Machine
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
        let keepAwake: KeepAwake
        let seams: TestSeams
        let background = TaskBag()
        let connections: MachineConnections

        fileprivate init(
            _ machine: Machine,
            identity: Identity,
            platform: any HostPlatform,
            storage: HostStorage,
            adapters: HostAgentAdapters,
            home: URL,
            keepAwake: KeepAwake = KeepAwake(enabled: false),
            seams: TestSeams = TestSeams()
        ) {
            self.machine = machine
            self.identity = identity
            self.platform = platform
            self.storage = storage
            self.adapters = adapters
            self.home = home
            self.keepAwake = keepAwake
            self.seams = seams
            connections =
                switch machine {
                case .userMac(let parts): .own(parts.connections)
                case .server(let parts):
                    .copy(
                        seams.connectionsCopy
                            ?? ServerConnectionsBook(
                                store: parts.connections,
                                machineFolder: parts.automations.part?.folder,
                                processes: platform.processes,
                                log: platform.log
                            )
                    )
                case .scheduler: .none
                }
        }

        var role: Role {
            switch machine {
            case .userMac: .userMac
            case .server: .server
            case .scheduler: .scheduler
            }
        }

        var gitAccess: GitAccess? {
            if case .server(let parts) = machine { parts.gitAccess } else { nil }
        }

        var languageServers: LanguageServerSetup? {
            switch machine {
            case .userMac(let parts): parts.languageServers
            case .server(let parts): parts.languageServers
            case .scheduler: nil
            }
        }

        var replica: ConnectionStore? {
            if case .server(let parts) = machine { parts.connections } else { nil }
        }

        var automations: MachineAutomations {
            switch machine {
            case .userMac(let parts): .served(parts.automations)
            case .server(let parts):
                switch parts.automations {
                case .kept(let automations): .served(automations)
                case .folderRefused: .folderRefused
                }
            case .scheduler: .none
            }
        }

        var ask: AskParts? {
            switch machine {
            case .userMac(let parts): parts.ask
            case .server(let parts): parts.ask
            case .scheduler: nil
            }
        }

        var daemon: (any HostDaemonControl)? {
            if case .server(let parts) = machine { parts.daemon } else { nil }
        }

        var flowPlugins: FlowPluginSetup? {
            switch machine {
            case .userMac(let parts): parts.flowPlugins
            case .server(let parts): parts.flowPlugins.part
            case .scheduler: nil
            }
        }

        /// Folds a title for the id of a line or group a flow tool adds, as the Mac's flows name them.
        ///
        /// The app's on this Mac. A server only lowercases it, as its build lacks the transliteration of full
        /// Foundation, so the id of a title in another script may differ from the Mac's.
        var flowFold: @Sendable (String) -> String {
            if case .userMac(let parts) = machine { parts.flowFold } else { { $0.lowercased() } }
        }

        var devices: DeviceParts? {
            switch machine {
            case .userMac(let parts): parts.devices
            case .server(let parts): parts.devices.part
            case .scheduler: nil
            }
        }

        var refusesDevices: Bool {
            if case .server(let parts) = machine, case .folderRefused = parts.devices { true } else { false }
        }

        var configuration: FrameConnection.Configuration {
            if case .server(let parts) = machine { parts.configuration } else { FrameConnection.Configuration() }
        }

        var retireWait: Duration {
            if case .server(let parts) = machine { parts.retireWait } else { HostEngine.retireWait }
        }
    }

    /// What only a test puts in place of an engine's own parts, the timings of the turns a scenario's app too: each is
    /// the engine's own unless given.
    package struct TestSeams {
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
        /// What a server's agents' connection tools reach in place of the book over its copy of the Mac's connections,
        /// such as a test's connections in memory; `nil` for that book.
        package var connectionsCopy: (any ConnectionsBook)?
        package var devices: DeviceLinkSeams

        package init(
            awakeReleaseDelay: Duration = HostEngine.awakeReleaseDelay,
            turnTimings: AgentTurnTimings = AgentTurnTimings(),
            connectionUndoWindow: Duration = RemovedConnection.undoWindow,
            liveSessions: (@Sendable () -> AsyncStream<[AgentPresence]>)? = nil,
            listInventory: (any WorktreeInventory)? = nil,
            deleteParts: DeleteParts = DeleteParts(),
            settingsFiles: (any WorkspaceSettingsReading)? = nil,
            connectionsCopy: (any ConnectionsBook)? = nil,
            devices: DeviceLinkSeams = DeviceLinkSeams()
        ) {
            self.awakeReleaseDelay = awakeReleaseDelay
            self.turnTimings = turnTimings
            self.connectionUndoWindow = connectionUndoWindow
            self.liveSessions = liveSessions
            self.listInventory = listInventory
            self.deleteParts = deleteParts
            self.settingsFiles = settingsFiles
            self.connectionsCopy = connectionsCopy
            self.devices = devices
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
    ///   - parts: What the user's Mac has beyond every host.
    ///   - keepAwake: The user's setting: keep the Mac awake while its agents and automations work.
    ///   - turnTimings: How long it waits, and how often it checks, for the turns of its agents.
    /// - Returns: The engine, its role ``Role/userMac``.
    package static func userMac(  // swiftlint:disable:this function_parameter_count - the app gives each
        identity: Identity,
        platform: any HostPlatform,
        storage: HostStorage,
        adapters: HostAgentAdapters,
        home: URL,
        parts: MacEngineParts,
        keepAwake: KeepAwake,
        turnTimings: AgentTurnTimings
    ) -> HostEngine {
        HostEngine(
            Given(
                .userMac(parts),
                identity: identity,
                platform: platform,
                storage: storage,
                adapters: adapters,
                home: home,
                keepAwake: keepAwake,
                seams: TestSeams(turnTimings: turnTimings)
            )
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
    ///   - parts: What a server has beyond every host.
    /// - Returns: The engine, its role ``Role/server``.
    package static func server(  // swiftlint:disable:this function_parameter_count - the daemon gives each
        identity: Identity,
        platform: any HostPlatform,
        storage: HostStorage,
        adapters: HostAgentAdapters,
        home: URL,
        parts: ServerEngineParts
    ) -> HostEngine {
        HostEngine(
            Given(
                .server(parts),
                identity: identity,
                platform: platform,
                storage: storage,
                adapters: adapters,
                home: home
            )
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
        keepAwake: KeepAwake
    ) -> HostEngine {
        schedulerEngine(identity, platform, adapters, keepAwake: keepAwake, seams: TestSeams())
    }

    private static func schedulerEngine(
        _ identity: Identity,
        _ platform: any HostPlatform,
        _ adapters: HostAgentAdapters,
        keepAwake: KeepAwake,
        seams: TestSeams
    ) -> HostEngine {
        HostEngine(
            Given(
                .scheduler,
                identity: identity,
                platform: platform,
                storage: .inMemory,
                adapters: adapters,
                home: FileManager.default.homeDirectoryForCurrentUser,
                keepAwake: keepAwake,
                seams: seams
            )
        )
    }
}

extension HostEngine {
    package static func userMacForTests(  // swiftlint:disable:this function_parameter_count - as the app gives them
        identity: Identity,
        platform: any HostPlatform,
        storage: HostStorage,
        adapters: HostAgentAdapters,
        home: URL,
        parts: MacEngineParts,
        keepAwake: KeepAwake,
        seams: TestSeams
    ) -> HostEngine {
        HostEngine(
            Given(
                .userMac(parts),
                identity: identity,
                platform: platform,
                storage: storage,
                adapters: adapters,
                home: home,
                keepAwake: keepAwake,
                seams: seams
            )
        )
    }

    package static func serverForTests(  // swiftlint:disable:this function_parameter_count - as the daemon gives them
        identity: Identity,
        platform: any HostPlatform,
        storage: HostStorage,
        adapters: HostAgentAdapters,
        home: URL,
        parts: ServerEngineParts,
        seams: TestSeams
    ) -> HostEngine {
        HostEngine(
            Given(
                .server(parts),
                identity: identity,
                platform: platform,
                storage: storage,
                adapters: adapters,
                home: home,
                seams: seams
            )
        )
    }

    package static func schedulerForTests(
        identity: Identity,
        platform: any HostPlatform,
        adapters: HostAgentAdapters,
        keepAwake: KeepAwake = KeepAwake(enabled: false),
        seams: TestSeams = TestSeams()
    ) -> HostEngine {
        schedulerEngine(identity, platform, adapters, keepAwake: keepAwake, seams: seams)
    }
}
