import DrakkarHost
import DrakkarMachineLink
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarState
import Foundation

/// What every process of Drakkar runs Codex without a terminal with, the app and its background program alike.
struct CodexRuns {
    /// `nil` looks for the user's own Codex.
    let standIn: URL?

    var locator: any AgentLocator {
        let real = LoginShellAgentLocator.codex(runner: SystemProcessRunner())
        #if DEBUG
            if let standIn {
                return LoginShellAgentLocator.isExecutableFile(standIn.path(percentEncoded: false))
                    ? HarnessLocator(program: standIn, command: "codex", asked: real) : MissingAgent(command: "codex")
            }
        #endif
        return real
    }

    func runner(_ processes: any ProcessRunner, proxy: @escaping AgentProxyReading) -> CodexHeadlessRunner {
        let locator = locator
        return CodexHeadlessRunner(
            runner: processes,
            proxy: proxy,
            commandCheck: { [BackgroundCommands.program] + AutomationCommand.commandCheck(allowed: $0).arguments },
            locate: { await locator.locate(configuredPath: $0) },
            searchesPath: standIn == nil
        )
    }
}

struct CodexBackgroundParts: BackgroundAgentParts {
    /// A background program a scenario's app started takes the scenario's stand-in, which `DRAKKAR_FAKE_CODEX` names in
    /// the environment it inherited.
    private let runs: CodexRuns
    private let support: AppSupportFolder
    private let folders: CodexFolders

    init(environment: [String: String]) {
        var standIn: URL?
        #if DEBUG
            if environment["DRAKKAR_HARNESS"] == ScenarioRun.harness {
                // Never the user's own: without a stand-in there is none.
                standIn = URL(filePath: environment["DRAKKAR_FAKE_CODEX"] ?? "/nowhere/codex")
            }
        #endif
        runs = CodexRuns(standIn: standIn)
        support = AppSupportFolder.current(environment: environment)
        folders = CodexFolders(environment: environment, home: NSHomeDirectory())
    }

    func hostAdapter(path: @escaping AgentPathReading, proxy: @escaping AgentProxyReading) -> any HostAgentAdapter {
        CodexHostAdapter(
            folders: folders,
            sockets: CodexSockets(temporary: FileManager.default.temporaryDirectory, support: support.url),
            dialer: UnixSocketDialer(),
            processes: SystemProcessRunner(),
            program: { nil },
            log: DrakkarLog(.agents)
        )
    }

    func headlessRunner(_ processes: any ProcessRunner, proxy: @escaping AgentProxyReading)
        -> (any AgentHeadlessRunning)?
    {
        runs.runner(processes, proxy: proxy)
    }
}

struct CodexParts: AgentParts {
    private let folders: CodexFolders
    private let sockets: CodexSockets
    private let support: AppSupportFolder
    private let home: URL
    private let standIn: URL?
    private let locator: any AgentLocator
    private let scenarioHome: [String: String]
    private let runs: CodexRuns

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
        runs = CodexRuns(standIn: standIn)
        locator = runs.locator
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
        runs.runner(processes, proxy: proxy)
    }

    func askRunner(_ processes: any ProcessRunner, proxy: @escaping AgentProxyReading) -> (any AgentAskRunning)? {
        runs.runner(processes, proxy: proxy)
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
        let sessions = CodexSessionFiles(
            codex: { [locator] path in
                guard case .found(let program) = await locator.locate(configuredPath: path) else { return nil }
                return CodexProgram(
                    executable: program,
                    environment: SessionEnvironment.current.merging(scenarioHome) { $1 }
                )
            },
            processes: SystemProcessRunner()
        )
        let writeFiles: @Sendable (HookEndpoint, [String: String]) throws -> CodexLaunchFiles = { endpoint, proxy in
            try CodexAgentSupport.write(
                for: endpoint.address,
                in: support.url,
                sockets: sockets,
                user: CodexUserConfig(toml: (try? String(contentsOf: folders.config, encoding: .utf8)) ?? ""),
                proxy: proxy.merging(scenarioHome) { $1 },
                shim: typed
            )
        }
        return CodexAdapter(locator: locator, writeFiles: writeFiles) { session throws(AgentHeadlessRefusal) in
            try await sessions.write(session)
        } question: { session, copy, folders, program in
            await sessions.question(session, about: copy, besides: folders, program: program)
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
    var moveAgent: (@Sendable (_ configuredPath: String?, _ proxy: AgentProxy?) -> any MoveAgent)? {
        { [locator] path, _ in
            LocalCodex(locator: locator, configuredPath: path, processes: SystemProcessRunner())
        }
    }
}
