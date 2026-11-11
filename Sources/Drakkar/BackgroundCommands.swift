import AppKit
import DrakkarCore
import DrakkarHost
import DrakkarHostDarwin
import DrakkarModel
import DrakkarRemote
import DrakkarServices
import Foundation

/// The subcommands of the binary: the composition root of what runs without the app.
///
/// Nothing here touches AppKit, so they start in 0.01 s and never show in the Dock.
enum BackgroundCommands {
    /// Answers a subcommand on the command line and exits; returns at once for anything else.
    static func answerIfAsked() {
        switch AutomationCommand.parse(CommandLine.arguments) {
        case .app:
            return
        case .invalid(let usage):
            FileHandle.standardError.write(Data("\(usage)\n".utf8))
            exit(64)
        case .command(let command):
            Task { exit(await run(command)) }
            dispatchMain()
        }
    }

    private static func run(_ command: AutomationCommand) async -> Int32 {
        let environment = ProcessInfo.processInfo.environment
        let folder = AppSupportFolder.current(environment: environment)
        let keychain = SystemKeychain.connections(interaction: .refused)
        let connections = ConnectionsConfig(folder: folder, keychain: keychain)
        let processes = SystemProcessRunner()
        // A closed agent must end a write with an error, not end this process.
        signal(SIGPIPE) { _ in }
        switch command {
        case .scheduleRun:
            return await scheduleRun(folder, connections, processes, environment)
        case .mcpRun(let runID):
            let server = AutomationMCPServer(
                runID: runID,
                folder: folder,
                catalog: FileAutomationCatalog(folder: folder, watcher: SystemFileWatcher(folders: FSEventsWatcher())),
                connections: connections,
                appIsRunning: { InstanceLock.isHeld(folder) },
                wakeApp: { await wakeApp(processes, environment) },
                settings: { await FileSettingsStore(folder: folder).load() },
                projects: {
                    let state = try? await FileAppStateStore(folder: folder).load()
                    return (state ?? nil)?.projects.map(\.name) ?? []
                },
                serverVersion: version
            )
            await server.responder.serve(input: .standardInput, output: .standardOutput)
            return 0
        case .mcpLaunch(let connection):
            return await launch(connection, connections, environment)
        case .mcpSSH(let connection, let exec):
            let ssh = SSHConnectionRunner(
                folder: folder,
                connections: connections,
                processes: processes,
                runLabel: environment[DrakkarEnvironment.automationRun]
            )
            if let exec { return await runForScript(ssh, connection: connection, command: exec) }
            // Automations run Claude Code only.
            await ssh.responder(connection: connection, serverVersion: version, agentIdleLimit: MCPConfig.toolIdleLimit)
                .serve(input: .standardInput, output: .standardOutput)
            return 0
        }
    }

    private static func scheduleRun(
        _ folder: AppSupportFolder,
        _ connections: ConnectionsConfig,
        _ processes: SystemProcessRunner,
        _ environment: [String: String]
    ) async -> Int32 {
        let settings: @Sendable () async -> Settings = { await FileSettingsStore(folder: folder).load() }
        let locator = LoginShellClaudeLocator(runner: processes)
        // The runs keep this Mac awake through the engine, as the user's setting says when the copy starts.
        let platform = DarwinPlatform(processes: processes, sleepHold: PowerAssertionHold())
        let engine = HostEngine(
            identity: HostEngine.Identity(hostId: HostID(rawValue: UUID().uuidString), build: HostBuildName.app()),
            platform: platform,
            storage: .inMemory,
            claude: ClaudeFolders(environment: environment, home: NSHomeDirectory()),
            agents: AgentAdapters.registry,
            // The app shows what the runs left as it reads the Inbox: a journal on disk would be read by no one.
            keepsNotices: false,
            keepsFlows: false,
            keepAwake: await settings().keepAwakeWhileWorking
        )
        let parts = AutomationRunnerParts(
            folder: folder.url,
            agents: [
                .claude: ClaudeHeadlessRunner(runner: processes) { await locator.locate(configuredPath: $0) }
            ],
            sessions: AgentAdapters.sessionVariables,
            connections: MacAutomationConnections(folder: folder, connections: connections, program: program),
            processes: processes,
            loading: AgentAdapters.flowLoadCommands,
            hashing: platform.sha256,
            watcher: SystemFileWatcher(folders: FSEventsWatcher()),
            trash: FileFlowStore.systemTrash,
            fold: { FlowSlug.folded($0) },
            banners: AutomationBackgroundProgram.banners(banners(folder, processes, environment), settings: settings),
            leftBehind: MachineProcesses(table: DarwinProcessTable()),
            allPIDs: { Set(DarwinProcessTable().allPIDs()) },
            resolveEnvironment: AutomationBackgroundProgram.shellEnvironment(
                runner: processes,
                environment: environment
            ),
            appIsRunning: { InstanceLock.isHeld(folder) },
            agentPrograms: { await settings().agentPaths },
            program: program,
            log: platform.log
        )
        let runner = AutomationRunner(parts: parts, news: engine.automationNews)
        let status = await AutomationBackgroundProgram.run(
            folder: folder,
            serve: { await runner.serve() },
            terminate: { await runner.receivedTermination() }
        )
        return withExtendedLifetime(engine) { status }
    }

    private static func launch(
        _ connection: String,
        _ connections: ConnectionsConfig,
        _ environment: [String: String]
    ) async -> Int32 {
        let error: ConnectionLaunchError
        do throws(ConnectionLaunchError) {
            let prepared = try await ConnectionLaunchCommand(connections: connections)
                .prepare(connection, environment: environment)
            signal(SIGPIPE, SIG_DFL)
            error = ConnectionLaunchCommand.become(prepared, connection: connection)
        } catch let refusal {
            error = refusal
        }
        FileHandle.standardError.write(Data("\(error)\n".utf8))
        return 1
    }

    private static func runForScript(
        _ ssh: SSHConnectionRunner,
        connection: String,
        command: String
    ) async -> Int32 {
        do throws(SSHExecError) {
            let result = try await ssh.exec(connection: connection, command: command)
            FileHandle.standardOutput.write(result.stdout)
            FileHandle.standardError.write(result.stderr)
            return result.status
        } catch {
            FileHandle.standardError.write(Data("\(error)\n".utf8))
            return 255
        }
    }

    /// Banners only from a `.app`: the notification center traps in a process without one.
    private static func banners(
        _ folder: AppSupportFolder,
        _ processes: SystemProcessRunner,
        _ environment: [String: String]
    ) -> any AutomationBanners {
        guard isFromApp, environment["DRAKKAR_HARNESS"] == nil else { return SilentAutomationBanners() }
        let notifier = UserNotifier(playSound: playToTheEnd)
        Task {
            // A click that comes here while this copy lives: the app shows the item.
            for await activation in notifier.activations {
                guard let notice = activation.notice else { continue }
                _ = try? AutomationRequestFolder(folder: folder).submit(.showItem(notice), now: Date())
                await wakeApp(processes, environment, inBackground: false)
            }
        }
        return NotifierAutomationBanners(notifier: notifier)
    }

    /// Plays a banner's sound and returns when it ends: the program may exit right after a post, which would cut it off.
    private nonisolated static func playToTheEnd(_ sound: NotificationSound) {
        let player: NSSound? =
            switch sound {
            case .none: nil
            case .system(let name): NSSound(named: name)
            case .file(let path): NSSound(contentsOf: URL(filePath: path), byReference: true)
            }
        guard let player, player.play() else { return }
        let deadline = Date(timeIntervalSinceNow: soundLimit)
        while player.isPlaying, Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        player.stop()
    }

    /// The longest a banner's sound holds the program: a user's file can be a whole song.
    private nonisolated static let soundLimit: TimeInterval = 5

    /// Starts the app without taking the screen, or with it for a click.
    ///
    /// A harness never starts the real app.
    private static func wakeApp(
        _ processes: SystemProcessRunner,
        _ environment: [String: String],
        inBackground: Bool = true
    ) async {
        guard isFromApp, environment["DRAKKAR_HARNESS"] == nil else { return }
        let path = Bundle.main.bundleURL.path(percentEncoded: false)
        let arguments = (inBackground ? ["-g"] : []) + [path]
        _ = try? await processes.run(ProcessRequest(executable: "/usr/bin/open", arguments: arguments))
    }

    static var isFromApp: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
    }

    static var program: String {
        Bundle.main.executableURL?.path(percentEncoded: false) ?? CommandLine.arguments[0]
    }

    private static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    }
}
