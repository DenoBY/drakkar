import DrakkarHost
import DrakkarMachineLink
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
    private let locator: any AgentLocator
    private let scenarioHome: [String: String]

    init(environment: LaunchEnvironment) {
        folders =
            environment.homes.map {
                CodexFolders(root: $0.home.appending(path: ".codex", directoryHint: .isDirectory))
            } ?? CodexFolders(environment: ProcessInfo.processInfo.environment, home: NSHomeDirectory())
        support = environment.folder
        sockets = CodexSockets(temporary: FileManager.default.temporaryDirectory, support: support.url)
        home = environment.home
        standIn = environment.standIns[.codex]
        scenarioHome = environment.homes == nil ? [:] : ["CODEX_HOME": PathKey.plain(folders.root)]
        locator = Self.locator(standIn: standIn)
    }

    func hostAdapter(path: @escaping AgentPathReading, proxy: @escaping AgentProxyReading) -> any HostAgentAdapter {
        let (locator, scenarioHome) = (locator, scenarioHome)
        return CodexHostAdapter(
            folders: folders,
            sockets: sockets,
            dialer: UnixSocketDialer(),
            processes: SystemProcessRunner(),
            program: {
                // A Codex still being built stays out of the lists of those who are not offered it.
                guard AgentKind.offered.contains(.codex),
                    case .found(let program) = await locator.locate(configuredPath: path())
                else { return nil }
                let environment = SessionEnvironment.current.merging(await proxy()?.variables ?? [:]) { $1 }
                    .merging(scenarioHome) { $1 }
                return CodexProgram(executable: program, environment: environment)
            },
            log: DrakkarLog(.agents)
        )
    }

    func headlessRunner(_ processes: any ProcessRunner, proxy: @escaping AgentProxyReading)
        -> (any AgentHeadlessRunning)?
    {
        runner(processes, proxy: proxy)
    }

    func askRunner(_ processes: any ProcessRunner, proxy: @escaping AgentProxyReading) -> (any AgentAskRunning)? {
        runner(processes, proxy: proxy)
    }

    private func runner(_ processes: any ProcessRunner, proxy: @escaping AgentProxyReading) -> CodexHeadlessRunner {
        let locator = locator
        return CodexHeadlessRunner(
            runner: processes,
            proxy: proxy,
            locate: { await locator.locate(configuredPath: $0) },
            searchesPath: standIn == nil
        )
    }

    func adapter(shim: ShellIntegration) -> any AgentAdapter {
        let (folders, sockets, support, home, standIn) = (folders, sockets, support, home, standIn)
        let scenarioHome = scenarioHome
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
                proxy: proxy.merging(scenarioHome) { $1 },
                shim: typed
            )
        }
    }

    var onServers: ServerAgentParts? {
        ServerAgentParts(
            program: { [locator] path, _ in
                guard AgentKind.offered.contains(.codex) else { return nil }
                return await CodexAdapter.installed(configuredPath: path, by: locator, SystemProcessRunner())
            },
            instructions: { [folders] in
                try await AgentInstructionFiles.read(
                    in: folders.root,
                    roots: CodexInstructions.roots,
                    holds: CodexInstructions.holds
                )
            }
        )
    }

    var proxySettings: AgentProxySettings? { nil }
    var oldFlows: (any OldFlows)? { nil }
    var moveAgent: (@Sendable (_ configuredPath: String?, _ proxy: AgentProxy?) -> any MoveAgent)? { nil }

    private static func locator(standIn: URL?) -> any AgentLocator {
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
