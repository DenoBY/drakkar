import DrakkarCore
import DrakkarHost
import DrakkarHostDarwin
import DrakkarModel
import DrakkarServices
import Foundation

/// The parts of this Mac's automations, the same for the background program, which runs them, and for the app's
/// host, which answers the window's calls on their files.
enum MacAutomationParts {
    /// The parts over a data folder; a run starts from this process's environment and writes to the host's log.
    ///
    /// - Parameters:
    ///   - folder: The data folder.
    ///   - connections: The connections the runs reach.
    ///   - trash: Where a deleted folder or Inbox item goes: the Finder's Trash, or a scenario's own.
    ///   - banners: Posts the runs' banners; the app's host runs nothing and posts none.
    ///   - settings: The user's settings, read afresh.
    ///   - proxyKeychain: The passwords of the proxies, for This Mac's that a run's agent starts with; nobody may be
    ///     at the Mac, so it never asks.
    ///   - claudeLocator: Finds the claude a run starts, over the runner it is given.
    /// - Returns: The parts, for the engine's `automations`.
    static func make(  // swiftlint:disable:this function_parameter_count - each caller picks the claude its runs start
        folder: AppSupportFolder,
        connections: ConnectionsConfig,
        trash: @escaping AutomationTrash,
        banners: @escaping @Sendable (AutomationBanner) async -> Void,
        settings: @escaping @Sendable () async -> Settings,
        proxyKeychain: any KeychainStore = SystemKeychain.proxies(interaction: .refused),
        claudeLocator: (any ProcessRunner) -> any AgentLocator
    ) -> AutomationRunnerParts {
        let processes = SystemProcessRunner()
        let environment = ProcessInfo.processInfo.environment
        let locator = claudeLocator(processes)
        let program = BackgroundCommands.program
        return AutomationRunnerParts(
            folder: folder.url,
            agents: [
                .claude: ClaudeHeadlessRunner(
                    runner: processes,
                    proxy: { await MacAgentProxy.proxy(settings: settings(), keychain: proxyKeychain) },
                    locate: { await locator.locate(configuredPath: $0) }
                )
            ],
            sessions: AgentAdapters.sessionVariables,
            connections: MacAutomationConnections(folder: folder, connections: connections, program: program),
            processes: processes,
            loading: AgentAdapters.flowLoadCommands,
            hashing: DarwinPlatform.sha256,
            watcher: SystemFileWatcher(folders: FSEventsWatcher()),
            trash: trash,
            fold: { FlowSlug.folded($0) },
            banners: banners,
            leftBehind: MachineProcesses(table: DarwinProcessTable()),
            allPIDs: { Set(DarwinProcessTable().allPIDs()) },
            resolveEnvironment: AutomationBackgroundProgram.shellEnvironment(
                runner: processes,
                environment: environment
            ),
            appIsRunning: { InstanceLock.isHeld(folder) },
            // The background program holds its lock while it lives: a run it left behind after a crash holds nothing.
            schedulerIsAlive: { AutomationBackgroundLock.isHeld(folder) },
            agentPrograms: { await settings().agentPaths },
            program: program,
            wake: MacWakeState(),
            log: DarwinPlatform.log
        )
    }
}
