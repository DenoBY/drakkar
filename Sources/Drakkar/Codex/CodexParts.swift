import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarState
import Foundation

struct CodexParts: AgentParts {
    private let folders: CodexFolders
    private let sockets: CodexSockets
    private let support: AppSupportFolder
    private let home: URL
    private let standIn: URL?

    init(environment: LaunchEnvironment) {
        folders =
            environment.homes.map {
                CodexFolders(root: $0.home.appending(path: ".codex", directoryHint: .isDirectory))
            } ?? CodexFolders(environment: ProcessInfo.processInfo.environment, home: NSHomeDirectory())
        support = environment.folder
        sockets = CodexSockets(temporary: FileManager.default.temporaryDirectory, support: support.url)
        home = environment.home
        standIn = environment.standIns[.codex]
    }

    var hostAdapter: any HostAgentAdapter {
        CodexHostAdapter(
            folders: folders,
            sockets: sockets,
            dialer: UnixSocketDialer(),
            processes: SystemProcessRunner(),
            log: DrakkarLog(.agents)
        )
    }

    func headlessRunner(_ processes: any ProcessRunner, proxy: @escaping AgentProxyReading)
        -> (any AgentHeadlessRunning)?
    { nil }

    func askRunner(_ processes: any ProcessRunner, proxy: @escaping AgentProxyReading) -> (any AgentAskRunning)? { nil }

    func adapter(shim: ShellIntegration) -> any AgentAdapter {
        let (folders, sockets, support, home, standIn) = (folders, sockets, support, home, standIn)
        // A Codex still being built stays out of the shells of those who are not offered it.
        let typed =
            AgentKind.offered.contains(.codex)
            ? CodexAgentSupport.Shim(
                file: shim.shim(of: CodexAgent.shellCommand),
                fallbacks: LoginShellAgentLocator.codexPaths(home: home),
                program: standIn
            ) : nil
        return CodexAdapter(locator: locator) { endpoint, proxy in
            try CodexAgentSupport.write(
                for: endpoint.address,
                in: support.url,
                sockets: sockets,
                user: CodexUserConfig(toml: (try? String(contentsOf: folders.config, encoding: .utf8)) ?? ""),
                proxy: proxy,
                shim: typed
            )
        }
    }

    var proxySettings: AgentProxySettings? { nil }
    var oldFlows: (any OldFlows)? { nil }
    var moveAgent: (@Sendable (_ configuredPath: String?, _ proxy: AgentProxy?) -> any MoveAgent)? { nil }

    private var locator: any AgentLocator {
        let real = LoginShellAgentLocator.codex(runner: SystemProcessRunner())
        #if DEBUG
            if let standIn {
                return LoginShellAgentLocator.isExecutableFile(standIn.path(percentEncoded: false))
                    ? HarnessLocator(program: standIn, command: "codex", asked: real) : MissingAgent(command: "codex")
            }
        #endif
        return real
    }
}
