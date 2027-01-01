#if DEBUG
import DrakkarCore
import DrakkarHost
import DrakkarHostDarwin
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarState
import Foundation

enum HarnessMac {
    static func make(
        folder: AppSupportFolder,
        trash: @escaping AutomationTrash,
        storage: HostStorage,
        claude: ClaudeFolders,
        home: URL,
        languageServers: LanguageServerSetup = ThisMacEngine.languageServerSetup(.standard()),
        connections: MacConnectionsBook? = nil,
        automations: AutomationRunnerParts? = nil,
        ask: AskParts = AskParts(agents: [:], environment: { [:] })
    ) -> (host: LocalHost, hooks: EngineHooks) {
        let own = ConnectionServices(
            folder: folder,
            keychain: ThrowawayKeychain(),
            client: MCPClient(),
            processes: SystemProcessRunner()
        )
        return ThisMacEngine.make(
            trash: { _ = try trash($0) },
            storage: storage,
            adapters: HostAgentAdapters([ClaudeHostAdapter(folders: claude)]),
            home: home,
            parts: MacEngineParts(
                languageServers: languageServers,
                connections: connections
                    ?? MacConnectionsBook(services: own, folder: folder, removesLeftValues: false),
                automations: automations ?? self.automations(in: folder, connections: own, trash: trash),
                ask: ask,
                flowPlugins: ThisMacEngine.flowPluginSetup(in: folder.url),
                flowFold: FlowSlug.folded,
                devices: DeviceParts(pairs: NoDevicePairs(), proxy: { nil })
            )
        )
    }

    static func automations(
        in folder: AppSupportFolder,
        connections: ConnectionServices,
        trash: @escaping AutomationTrash
    ) -> AutomationRunnerParts {
        MacAutomationParts.make(
            folder: folder,
            connections: connections.config,
            trash: trash,
            banners: { _ in },
            settings: { Settings() },
            agents: [:]
        )
    }
}
#endif
