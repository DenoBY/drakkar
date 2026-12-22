import DrakkarHost
import DrakkarHostDarwin
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarState
import Foundation

enum ThisMacEngine {
    static func launch(
        environment: LaunchEnvironment,
        settingsStore: FileSettingsStore,
        keepAwake: Bool,
        connections: ConnectionServices
    ) -> (host: LocalHost, hooks: EngineHooks) {
        let folder = environment.folder
        return make(
            hostId: HostID(rawValue: FileMachineList.thisMacId(in: folder)),
            build: AppBuild.build,
            trash: environment.gitTrash,
            storage: ThisMacHost.storage(in: folder),
            claude: environment.claudeFolders,
            home: environment.home,
            languageServers: languageServerSetup(environment.languageServerLocator),
            // From the start: this Mac's agents keep it awake before the windows send the setting.
            keepAwake: keepAwake,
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
                headlessClaude: environment.headlessClaude
            ),
            ask: MacAskParts.make(
                settings: { [settingsStore] in await settingsStore.load() },
                proxyKeychain: environment.proxyKeychain.refusingDialogs(),
                claude: environment.claudeFolders,
                headlessClaude: environment.headlessClaude
            )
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
    ///   - claude: The folder of Claude Code whose sessions and running processes the host reads.
    ///   - home: The home folder the agents' rules of where their copies live start from.
    ///   - languageServers: Where the host finds the editors' language servers.
    ///   - ask: What answers questions about the code of this Mac's copies; `nil` for none.
    /// - Returns: The host, for ``AppStore``.
    static func makeHost(
        hostId: HostID = HostID(rawValue: UUID().uuidString),
        build: String = AppBuild.build,
        trash: @escaping DarwinPlatform.Trash,
        storage: HostStorage,
        claude: ClaudeFolders,
        home: URL,
        languageServers: LanguageServerSetup = languageServerSetup(.standard()),
        ask: AskParts? = nil
    ) -> LocalHost {
        make(
            hostId: hostId,
            build: build,
            trash: trash,
            storage: storage,
            claude: claude,
            home: home,
            languageServers: languageServers,
            ask: ask
        ).host
    }

    /// This Mac's host: its engine runs in the app on the macOS platform and is reached in memory.
    ///
    /// - Parameters:
    ///   - hostId: This Mac's id, the same on every launch of the app (`machines.json`); a harness's own otherwise.
    ///   - build: The app's build, which the host runs too.
    ///   - trash: Where the host's git moves what a conflict's choice removes: the Finder's Trash, or a
    ///     scenario's own.
    ///   - storage: Where the host keeps the projects' backlogs, Review's notes and preferences.
    ///   - claude: The folder of Claude Code whose sessions and running processes the host reads.
    ///   - home: The home folder the agents' rules of where their copies live start from.
    ///   - languageServers: Where the host finds the editors' language servers.
    ///   - keepAwake: The user's setting: keep this Mac awake while its agents and automation runs work.
    ///   - connections: The connections its agents reach; `nil` for none.
    ///   - automations: The automations whose files the host serves; `nil` for none.
    ///   - ask: What answers questions about the code of this Mac's copies; `nil` for none.
    /// - Returns: The host, for ``AppStore``, and the receiver of its agents' hooks, for the hook server.
    static func make(
        hostId: HostID = HostID(rawValue: UUID().uuidString),
        build: String = AppBuild.build,
        trash: @escaping DarwinPlatform.Trash,
        storage: HostStorage,
        claude: ClaudeFolders,
        home: URL,
        languageServers: LanguageServerSetup = languageServerSetup(.standard()),
        keepAwake: Bool = false,
        connections: (any ConnectionsBook)? = nil,
        automations: AutomationRunnerParts? = nil,
        ask: AskParts? = nil
    ) -> (host: LocalHost, hooks: EngineHooks) {
        let identity = HostEngine.Identity(hostId: hostId, build: build, version: AppBuild.version)
        let platform = DarwinPlatform(processes: SystemProcessRunner(), trash: trash, lid: MacLidState())
        let agent = ClaudeHostAdapter(folders: claude)
        let engine = HostEngine.userMac(
            identity: identity,
            platform: platform,
            storage: storage,
            adapters: HostAgentAdapters([agent]),
            home: home,
            languageServers: languageServers,
            connections: connections,
            automations: automations,
            ask: ask,
            // In the app's data folder, the projects' folders named by the app's FlowSlug, as its windows name them.
            flowPlugins: storage.folder.map {
                FlowPluginSetup(root: agent.flowPluginRoot(in: $0), name: ClaudeFlowPlugins.folderName)
            },
            // The ids of the lines and sets its windows' agents add, as the windows name them.
            flowFold: FlowSlug.folded,
            keepAwake: keepAwake
        )
        engine.background.follow { await engine.followLid() }
        let host = LocalHost(
            hostId: identity.hostId,
            build: build,
            connect: { await engine.connectInMemory() }
        )
        return (host, EngineHooks(engine: engine))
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
