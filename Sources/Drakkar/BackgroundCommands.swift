import AppKit
import DrakkarCore
import DrakkarHost
import DrakkarHostDarwin
import DrakkarModel
import DrakkarRemote
import DrakkarServices
import Foundation
import Synchronization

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
            let settings: @Sendable () async -> Settings = { await FileSettingsStore(folder: folder).load() }
            let parts = MacAutomationParts.make(
                folder: folder,
                connections: connections,
                trash: FileFlowStore.systemTrash,
                banners: { _ in },
                settings: settings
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
            // Automations run Claude Code only.
            await DarwinStandardIO.serve(
                ssh.responder(connection: connection, serverVersion: version, agentIdleLimit: MCPConfig.toolIdleLimit)
            )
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
        let sounds = BannerSounds()
        let parts = MacAutomationParts.make(
            folder: folder,
            connections: connections,
            trash: FileFlowStore.systemTrash,
            banners: AutomationBackgroundProgram.banners(
                banners(folder, processes, environment, sounds: sounds),
                settings: settings
            ),
            settings: settings
        )
        let runner = AutomationRunner(parts: parts, news: engine.automationNews)
        let following = followKeepAwake(of: engine, in: folder, settings: settings)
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
        in folder: AppSupportFolder,
        settings: @escaping @Sendable () async -> Settings
    ) -> Task<Void, Never> {
        // By name: FSEvents tells the real path, which may differ from the folder's, as /private/tmp from /tmp.
        let file = "/" + FileSettingsStore.fileName
        let changes = FSEventsWatcher().changes(under: folder.url, latency: .milliseconds(500), depth: .levels(1))
        return Task {
            var told = await engine.awakeStatus.enabled
            for await batch in changes {
                let touched = batch.contains { $0.path.hasSuffix(file) || $0.flags.contains(.mustRescan) }
                guard touched else { continue }
                let enabled = await settings().keepAwakeWhileWorking
                guard enabled != told else { continue }
                told = enabled
                await engine.keepAwake(enabled)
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
        _ environment: [String: String],
        sounds: BannerSounds
    ) -> any AutomationBanners {
        guard UserNotifier.canPost, environment["DRAKKAR_HARNESS"] == nil else { return SilentAutomationBanners() }
        let notifier = UserNotifier(playSound: sounds.play)
        Task {
            // A click that comes here while this copy lives: the app shows the item.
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

    static var program: String {
        Bundle.main.executableURL?.path(percentEncoded: false) ?? CommandLine.arguments[0]
    }

    private static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    }
}

/// The sounds of the background program's banners: each starts without holding the notifier, stops at ``limit``, and
/// the program waits for them before it exits.
private nonisolated final class BannerSounds: Sendable {
    private struct Playing {
        /// Kept until they end: a sound no one holds may stop.
        var players: [(player: NSSound, end: ContinuousClock.Instant)] = []
        var end = ContinuousClock.now
    }

    private let playing = Mutex(Playing())
    /// The longest a sound plays: a user's file can be a whole song.
    private static let limit: Duration = .seconds(5)

    /// Starts `sound`.
    func play(_ sound: NotificationSound) {
        let player: NSSound? =
            switch sound {
            case .none: nil
            case .system(let name): NSSound(named: name)
            case .file(let path): NSSound(contentsOf: URL(filePath: path), byReference: true)
            }
        guard let player, player.play() else { return }
        let end = ContinuousClock.now + min(.seconds(player.duration), Self.limit)
        playing.withLock {
            $0.players.removeAll { !$0.player.isPlaying }
            $0.players.append((player, end))
            $0.end = max($0.end, end)
        }
        Task {
            try? await Task.sleep(until: end, clock: .continuous)
            stopOverdue()
        }
    }

    /// Returns once every sound started ended, or played for ``limit``.
    func played() async {
        let end = playing.withLock { $0.end }
        try? await Task.sleep(until: end, clock: .continuous)
    }

    private func stopOverdue() {
        let now = ContinuousClock.now
        playing.withLock {
            $0.players.removeAll { playing in
                guard playing.end <= now else { return false }
                playing.player.stop()
                return true
            }
        }
    }
}
