import DrakkarHost
import DrakkarHostDarwin
import DrakkarModel
import DrakkarProtocol
import DrakkarRemote
import DrakkarServices
import DrakkarState
import Foundation

enum ThisMacEngine {
    static func launch(  // swiftlint:disable:this function_parameter_count - parts made once in launch
        environment: LaunchEnvironment,
        settingsStore: FileSettingsStore,
        keepAwake: KeepAwake,
        connections: ConnectionServices,
        agents: [AgentKind: any AgentParts],
        terminals: any HostTerminals
    ) -> (host: LocalHost, hooks: EngineHooks) {
        let folder = environment.folder
        return make(
            hostId: HostID(rawValue: FileMachineList.thisMacId(in: folder)),
            build: AppBuild.build,
            trash: environment.gitTrash,
            storage: ThisMacHost.storage(in: folder),
            adapters: HostAgentAdapters(
                agents.map { kind, parts in
                    parts.hostAdapter(
                        path: { await settingsStore.load().agentPaths[kind] },
                        proxy: {
                            await MacAgentProxy.proxy(
                                settings: settingsStore.load(),
                                keychain: environment.proxyKeychain.refusingDialogs()
                            )
                        }
                    )
                }
            ),
            home: environment.home,
            parts: MacEngineParts(
                languageServers: languageServerSetup(environment.languageServerLocator),
                connections: MacConnectionsBook(
                    services: connections,
                    folder: folder,
                    removesLeftValues: folder.isStandard
                ),
                automations: MacAutomationParts.make(
                    folder: folder,
                    connections: connections.config,
                    trash: environment.flowTrash,
                    banners: { _ in },
                    settings: { [settingsStore] in await settingsStore.load() },
                    proxyKeychain: environment.proxyKeychain.refusingDialogs(),
                    agents: agents
                ),
                ask: MacAskParts.make(
                    settings: { [settingsStore] in await settingsStore.load() },
                    proxyKeychain: environment.proxyKeychain.refusingDialogs(),
                    agents: agents
                ),
                flowPlugins: flowPluginSetup(in: folder.url),
                // The ids of the lines and sets its windows' agents add, as the windows name them.
                flowFold: FlowSlug.folded,
                devices: DeviceParts(
                    own: OwnDevices(
                        keys: MacDeviceKeys(keychain: environment.devicesKeychain),
                        machine: MacFingerprint.current,
                        machineName: { MacName.current }
                    ),
                    proxy: {
                        await MacAgentProxy.proxy(
                            settings: settingsStore.load(),
                            keychain: environment.proxyKeychain.refusingDialogs()
                        )
                    }
                )
            ),
            // From the start: this Mac's agents keep it awake before the windows send the setting.
            keepAwake: keepAwake,
            turnTimings: environment.turnTimings,
            relay: environment.relay,
            terminals: terminals
        )
    }

    /// This Mac's host: its engine runs in the app on the macOS platform and is reached in memory.
    ///
    /// - Parameters:
    ///   - hostId: This Mac's id, the same on every launch of the app (`machines.json`); a harness's own otherwise.
    ///   - build: The app's build, which the host runs too.
    ///   - trash: Where the host's git moves what a conflict's choice removes: the Finder's Trash, or a
    ///     scenario's own.
    ///   - storage: Where the host keeps the projects' backlogs, Review's notes and preferences.
    ///   - adapters: The agents, whose sessions and running processes the host reads.
    ///   - home: The home folder the agents' rules of where their copies live start from.
    ///   - parts: What this Mac has beyond every host.
    ///   - keepAwake: The user's setting: keep this Mac awake while its agents and automation runs work.
    ///   - turnTimings: How long the host waits, and how often it checks, for the turns of its agents.
    ///   - relay: Where its paired devices reach it; `nil` for the real one.
    ///   - terminals: The terminals of the app's windows.
    /// - Returns: The host, for ``AppStore``, and the receiver of its agents' hooks, for the hook server.
    static func make(
        hostId: HostID = HostID(rawValue: UUID().uuidString),
        build: String = AppBuild.build,
        trash: @escaping DarwinPlatform.Trash,
        storage: HostStorage,
        adapters: HostAgentAdapters,
        home: URL,
        parts: MacEngineParts,
        keepAwake: KeepAwake = KeepAwake(enabled: false),
        turnTimings: AgentTurnTimings = AgentTurnTimings(),
        relay: (any RelayNetwork)? = nil,
        terminals: any HostTerminals = DirectTerminals()
    ) -> (host: LocalHost, hooks: EngineHooks) {
        let identity = HostEngine.Identity(hostId: hostId, build: build, version: AppBuild.version)
        let engine = HostEngine.userMac(
            identity: identity,
            platform: DarwinPlatform(
                processes: SystemProcessRunner(),
                trash: trash,
                lid: MacLidState(),
                power: MacPowerSource(),
                networkChanges: networkChanges,
                relay: relay,
                terminals: terminals
            ),
            storage: storage,
            adapters: adapters,
            home: home,
            parts: parts,
            keepAwake: keepAwake,
            turnTimings: turnTimings
        )
        engine.background.follow { await engine.followLid() }
        engine.background.follow { await engine.followPower() }
        let host = LocalHost(
            hostId: identity.hostId,
            build: build,
            connect: { await engine.connectInMemory() }
        )
        return (host, EngineHooks(engine: engine))
    }

    private static let networkChanges: @Sendable () -> AsyncStream<Void> = {
        let (changes, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let events = MacSystemEvents().events()
        let following = Task { @concurrent in
            for await _ in events { continuation.yield() }
        }
        continuation.onTermination = { _ in following.cancel() }
        return changes
    }

    /// Where this Mac's agents' flow plugins are built: in the data folder `folder`, the projects' folders named by the
    /// app's FlowSlug, as its windows name them.
    static func flowPluginSetup(in folder: URL) -> FlowPluginSetup {
        FlowPluginSetup(folder: folder, name: MacFlowPlugins.folderName)
    }

    /// Where this Mac's host finds the editors' language servers: the user's shell `PATH` and the folders a Dock
    /// launch lacks, the home and caches of `locator`.
    static func languageServerSetup(_ locator: LanguageServerLocator) -> LanguageServerSetup {
        LanguageServerSetup(
            home: locator.homeDirectory,
            cacheFolder: locator.cacheDirectory,
            environment: { SessionEnvironment.current },
            runtimePaths: LanguageServerSetup.macRuntimePaths,
            kegOnlyRoots: LanguageServerSetup.macKegOnlyRoots,
            processId: ProcessInfo.processInfo.processIdentifier
        )
    }
}
