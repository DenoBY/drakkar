import DrakkarHost
import DrakkarMachineLink
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarState
import Foundation

struct ClaudeParts: AgentParts {
    let program: ThisMacClaude
    let folders: ClaudeFolders
    private let headless: HeadlessClaude
    private let support: AppSupportFolder
    private let home: URL
    /// A scenario's claude typed in a shell is its stand-in, whatever claude is on PATH.
    private let shellClaude: URL?

    init(environment: LaunchEnvironment) {
        program = ThisMacClaude(environment: environment)
        folders = environment.claudeFolders
        headless = environment.headlessClaude
        support = environment.folder
        home = environment.home
        shellClaude = environment.standIns[.claude]
    }

    func hostAdapter(path: @escaping AgentPathReading, proxy: @escaping AgentProxyReading) -> any HostAgentAdapter {
        let processes = SystemProcessRunner()
        let runner = headless.runner(processes, proxy: proxy)
        let environment = AutomationBackgroundProgram.shellEnvironment(
            runner: processes,
            environment: ProcessInfo.processInfo.environment
        )
        return ClaudeHostAdapter(
            folders: folders,
            models: {
                guard let environment = await environment() else { return nil }
                return try await runner.models(configuredProgram: path(), environment: environment)
            },
            log: DrakkarLog(.agents)
        )
    }

    func headlessRunner(_ processes: any ProcessRunner, proxy: @escaping AgentProxyReading)
        -> (any AgentHeadlessRunning)?
    {
        headless.runner(processes, proxy: proxy)
    }

    func askRunner(_ processes: any ProcessRunner, proxy: @escaping AgentProxyReading) -> (any AgentAskRunning)? {
        headless.runner(processes, proxy: proxy, sessionFolders: folders)
    }

    func adapter(shim: ShellIntegration) -> any AgentAdapter {
        let (support, home, shellClaude) = (support, home, shellClaude)
        return ClaudeAdapter(
            locator: program.locator,
            writeHookFiles: { endpoint, env in
                try Self.writeAgentFiles(
                    for: endpoint,
                    in: support,
                    shim: shim,
                    home: home,
                    claude: shellClaude,
                    env: env
                )
            },
            userSettings: { ClaudeSettingsEnvironment.variables(environment: $0) },
            firstFiles: PastedFiles.ofMac(home: home).first
        )
    }

    var proxySettings: AgentProxySettings? { .claude(folders) }

    var oldFlows: (any OldFlows)? { ClaudeOldFlows() }

    var onServers: ServerAgentParts? {
        ServerAgentParts(
            program: { [program] path, proxy in
                await program.installation(configuredPath: path, proxy: proxy).installed()
            },
            instructions: { [folders] in try await folders.instructionFiles() },
            settings: { [folders] in
                guard let settings = try await folders.settings() else { return nil }
                let carried = ClaudeSettingsTransfer.carried(from: settings.objectValue ?? [:])
                return MacAgent.Settings(carried: .object(carried.settings), left: carried.skipped)
            }
        )
    }

    var moveAgent: (@Sendable (_ configuredPath: String?, _ proxy: AgentProxy?) -> any MoveAgent)? {
        { [program] path, proxy in LocalClaude(program.installation(configuredPath: path, proxy: proxy)) }
    }

    /// Writes the files this Mac's agents start with, as the host writes a server's: its profile has every file and
    /// the `claude` shim of the shells of `shim`.
    ///
    /// What could not be written besides the settings is logged and left out: agents then start without the tools,
    /// shells without status.
    ///
    /// - Parameters:
    ///   - endpoint: The hook server's address and token.
    ///   - folder: The app's data folder.
    ///   - shim: The shell integration to write the `claude` shim into; `nil` writes none.
    ///   - home: The home folder whose install folders the shim tries when `claude` is not on `PATH`.
    ///   - claude: The program the shim runs in place of the user's `claude`; `nil` looks for theirs.
    ///   - env: The variables the settings files put over the user's and the project's: the proxy Drakkar sets, else
    ///     the exceptions that keep the hooks out of the user's own.
    /// - Returns: The files written.
    /// - Throws: ``AgentFileFailure`` when the hook settings could not be written.
    nonisolated static func writeAgentFiles(
        for endpoint: HookEndpoint,
        in folder: AppSupportFolder,
        shim: ShellIntegration?,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        claude: URL? = nil,
        env: [String: String] = [:]
    ) throws -> ClaudeLaunchFiles {
        let profile = ClaudeAgentSupport.Profile.mac(.thisMac(shim: shim, home: home, claude: claude), env: env)
        let written = try ClaudeAgentSupport.write(for: endpoint.address, profile: profile, in: folder.url)
        for failure in written.leftOut {
            agentLog.error(
                "Not written: \(failure.reason)",
                detail: failure.path
            )
        }
        return ClaudeLaunchFiles(
            settings: written.settings,
            mcpConfig: written.mcpConfig,
            cleanSettings: written.cleanSettings
        )
    }

    private nonisolated static let agentLog = DrakkarLog(.agents)
}

struct ClaudeBackgroundParts: BackgroundAgentParts {
    private let adapter: any HostAgentAdapter
    private let headless: HeadlessClaude

    init(environment: [String: String]) {
        adapter = ClaudeHostAdapter(folders: ClaudeFolders(environment: environment, home: NSHomeDirectory()))
        headless = .background(environment: environment)
    }

    func hostAdapter(path: @escaping AgentPathReading, proxy: @escaping AgentProxyReading) -> any HostAgentAdapter {
        adapter
    }

    func headlessRunner(_ processes: any ProcessRunner, proxy: @escaping AgentProxyReading)
        -> (any AgentHeadlessRunning)?
    {
        headless.runner(processes, proxy: proxy)
    }
}
