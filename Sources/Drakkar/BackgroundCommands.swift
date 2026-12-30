import DrakkarCore
import DrakkarHost
import DrakkarHostDarwin
import DrakkarModel
import DrakkarRemote
import DrakkarServices
import DrakkarUI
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
        if case .commandCheck(let check) = command { return answer(check) }
        let environment = ProcessInfo.processInfo.environment
        let folder = AppSupportFolder.current(environment: environment)
        let keychain = SystemKeychain.connections(interaction: .refused)
        let connections = ConnectionsConfig(folder: folder, keychain: keychain) {
            let settings = await FileSettingsStore(folder: folder).load()
            return await MacAgentProxy.proxy(
                settings: settings,
                keychain: SystemKeychain.proxies(interaction: .refused)
            )
        }
        let processes = SystemProcessRunner()
        // A closed agent must end a write with an error, not end this process.
        signal(SIGPIPE) { _ in }
        switch command {
        case .scheduleRun:
            return await scheduleRun(folder, connections, processes, environment)
        case .mcpRun(let runID):
            let settings: @Sendable () async -> Settings = { await FileSettingsStore(folder: folder).load() }
            let parts = MacAutomationParts.make(
                folder: folder,
                connections: connections,
                trash: FileFlowStore.systemTrash,
                banners: { _ in },
                settings: settings,
                agents: AgentAssembly.background(environment: environment)
            )
            let machine = AutomationRunServer.Machine(
                projects: {
                    let state = try? await FileAppStateStore(folder: folder).load()
                    return (state ?? nil)?.projects.map(\.name) ?? []
                },
                canCreateWorkspaces: { await settings().agentsCanCreateWorkspaces },
                wakeApp: { await wakeApp(processes, environment) },
                serverVersion: version
            )
            let server = AutomationRunServer(runID: runID, parts: parts, machine: machine)
            await DarwinStandardIO.serve(server.responder)
            await server.stopConnections()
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
            await DarwinStandardIO.serve(
                ssh.responder(connection: connection, serverVersion: version, agentIdleLimit: MCPConfig.toolIdleLimit)
            )
            return 0
        case .commandCheck(let check):
            return answer(check)
        }
    }

    /// The agent's hook blocks the call on any status but 0, and tells what is in standard error on 2.
    private static func answer(_ check: AgentCommandCheck) -> Int32 {
        let input = (try? FileHandle.standardInput.readToEnd()) ?? Data()
        guard let refusal = check.refusal(ofCall: input) else { return 0 }
        FileHandle.standardError.write(Data("\(refusal)\n".utf8))
        return 2
    }

    private static func scheduleRun(
        _ folder: AppSupportFolder,
        _ connections: ConnectionsConfig,
        _ processes: SystemProcessRunner,
        _ environment: [String: String]
    ) async -> Int32 {
        // The app of a newer Drakkar's data stops at launch, and so does its background program.
        if LastDrakkar(folder: folder).stopsLaunch(of: version) {
            DrakkarLog(.automations).notice("A newer Drakkar's data: the background program stops")
            return 0
        }
        let settings: @Sendable () async -> Settings = { await FileSettingsStore(folder: folder).load() }
        let keepAwake = await settings().keepAwake
        let platform = DarwinPlatform(
            processes: processes,
            sleepHold: PowerAssertionHold(),
            power: MacPowerSource()
        )
        let engine = HostEngine.scheduler(
            identity: HostEngine.Identity(hostId: HostID(rawValue: UUID().uuidString), build: HostBuildName.app()),
            platform: platform,
            adapters: HostAgentAdapters(
                AgentAssembly.background(environment: environment).map { kind, parts in
                    parts.hostAdapter(path: { await settings().agentPaths[kind] }, proxy: { nil })
                }
            ),
            keepAwake: keepAwake
        )
        engine.background.follow { await engine.followPower() }
        let sounds = BannerSounds()
        let parts = MacAutomationParts.make(
            folder: folder,
            connections: connections,
            trash: FileFlowStore.systemTrash,
            banners: AutomationBackgroundProgram.banners(
                banners(folder, processes, environment, sounds: sounds),
                settings: settings
            ),
            settings: settings,
            agents: AgentAssembly.background(environment: environment)
        )
        let runner = AutomationRunner(parts: parts, news: engine.automationNews)
        let following = followKeepAwake(of: engine, from: keepAwake, in: folder, settings: settings)
        let status = await AutomationBackgroundProgram.run(
            folder: folder,
            serve: { await runner.serve() },
            terminate: { await runner.receivedTermination() }
        )
        following.cancel()
        // The program exits right after its last post, which would cut that banner's sound off.
        await sounds.played()
        return withExtendedLifetime(engine) { status }
    }

    /// Tells the copy's engine the setting Keep this Mac awake again each time the user changes it, as `settings.json`
    /// in the data folder changes: a run may last hours, and the app has no way to this copy's engine.
    private static func followKeepAwake(
        of engine: HostEngine,
        from start: KeepAwake,
        in folder: AppSupportFolder,
        settings: @escaping @Sendable () async -> Settings
    ) -> Task<Void, Never> {
        // By name: FSEvents tells the real path, which may differ from the folder's, as /private/tmp from /tmp.
        let file = "/" + FileSettingsStore.fileName
        let changes = FSEventsWatcher().changes(under: folder.url, latency: .milliseconds(500), depth: .levels(1))
        return Task {
            var told = start
            for await batch in changes {
                let touched = batch.contains { $0.path.hasSuffix(file) || $0.flags.contains(.mustRescan) }
                guard touched else { continue }
                let setting = await settings().keepAwake
                guard setting != told else { continue }
                told = setting
                await engine.keepAwake(setting)
            }
        }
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
        FileHandle.standardError.write(Data((ErrorText.of(error) + "\n").utf8))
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
            FileHandle.standardError.write(Data((ErrorText.of(error) + "\n").utf8))
            return 255
        }
    }

    /// Banners only from a `.app`: the notification center traps in a process without one.
    private static func banners(
        _ folder: AppSupportFolder,
        _ processes: SystemProcessRunner,
        _ environment: [String: String],
        sounds: BannerSounds
    ) -> any AutomationBanners {
        guard UserNotifier.canPost, environment["DRAKKAR_HARNESS"] == nil else { return SilentAutomationBanners() }
        // The notifier calls from its own executor; NSSound is the main thread's. The main actor runs its jobs in the
        // order they came: a sound queued before the program's last post returns starts before `played()` looks.
        let notifier = UserNotifier(playSound: { sound in Task { @MainActor in sounds.play(sound) } })
        Task {
            for await activation in notifier.activations {
                guard let notice = activation.notice else { continue }
                _ = try? AutomationRequestFolder(folder: folder.url).submit(.showItem(notice), now: Date())
                await wakeApp(processes, environment, inBackground: false)
            }
        }
        return NotifierAutomationBanners(notifier: notifier)
    }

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

    nonisolated static var program: String {
        Bundle.main.executableURL?.path(percentEncoded: false) ?? CommandLine.arguments[0]
    }

    private static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    }
}
