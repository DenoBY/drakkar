import DrakkarHost
import DrakkarHostLinux
import DrakkarModel
import DrakkarProtocol
import Synchronization

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif
#if canImport(Musl)
    import Musl
#elseif canImport(Glibc)
    import Glibc
#endif

/// `drakkar-host`, the host a server runs.
///
/// - `proxy --stdio`: relays one client on stdin and stdout, the channel `ssh` opens from the Mac, to the
///   daemon, which it starts when none of this build runs; it ends when the client does.
/// - `daemon [--replace] [--detach]`: the host itself, long-lived; `--replace` takes over from a daemon of this
///   same build too, `--detach` starts it in the background and returns.
/// - `session <id> [--detach] [--cwd <folder>] [--size <cols>x<rows>] -- <program> [arguments…]`: one session,
///   a program on a pseudo-terminal, which the daemon meets on its socket; `--detach` starts it in the background,
///   in a systemd scope of its own where the user's systemd answers.
/// - `automation-run --run <id>`: one automation's run in a process of its own, which the daemon starts and the next
///   daemon follows.
/// - `mcp-run --run <id>`: the MCP server of one automation's run, on stdio, which the run's agent starts.
/// - `command-check --agent <agent> [<command>…]`: whether the call of the agent on stdin runs only these commands, which
///   its hook asks before each call of an automation's run.
/// - `devices --owner <key>`, `devices --forget <key>`: trusts the devices of the Mac with this key, printing the
///   server's own keys as JSON, or trusts them no more; a Mac runs it over ssh.
/// - `mcp-launch <connection>`: becomes a connection's stdio MCP server, with its secrets' values filled in.
/// - `version`: the build and protocol version, for the Mac to check after installing the binary.
/// - `check`: what the machine has and lacks for Drakkar.
/// - `machine-key`: the key of this machine among those that share the home, its folder's name in `machines/`: Remove
///   machine on a shared home deletes only that folder and the machine's marks.
/// - `log --follow [--time-zone <zone>] [--utc-offset <seconds>]`: the host's log as it grows, its last lines first,
///   each as time, level and message on the viewer's clock: Logs of Settings › Machines.
@main
enum DrakkarHostCommand {
    static func main() async {
        let arguments = Array(CommandLine.arguments.dropFirst())
        let status: Int32
        switch arguments {
        case ["proxy", "--stdio"]:
            status = await Proxy.run(build: hostBuild)
        case let arguments where arguments.first == "daemon" && daemonOptions(arguments.dropFirst()) != nil:
            let options = daemonOptions(arguments.dropFirst()) ?? []
            let replace = options.contains("--replace")
            status =
                options.contains("--detach")
                ? detach(replace: replace)
                : await HostDaemon.run(build: hostBuild, replace: replace, makeEngine: engine)
        case let arguments where arguments.first == "session":
            guard let command = SessionCommand(arguments: Array(arguments.dropFirst())) else {
                Output.write(usage, to: STDERR_FILENO)
                status = 64
                break
            }
            status =
                command.detach
                ? await SessionLauncher.detach(command)
                : await SessionProcess.run(command, build: hostBuild)
        case ["version"]:
            status = printJSON(Version.current, pretty: false)
        case ["check"]:
            status = await check()
        case ["machine-key"]:
            status = printMachineKey()
        case ["help"], ["--help"], ["-h"]:
            Output.write(usage, to: STDOUT_FILENO)
            status = 0
        default:
            guard let answered = await otherCommand(arguments) else {
                Output.write(usage, to: STDERR_FILENO)
                exit(64)
            }
            status = answered
        }
        exit(status)
    }

    private static func otherCommand(_ arguments: [String]) async -> Int32? {
        switch arguments.first {
        case let command? where [AutomationRunCommand.name, ServerAutomationConnections.runCommand].contains(command):
            guard arguments.count == 3, arguments[1] == "--run", let run = UUID(uuidString: arguments[2]) else {
                return nil
            }
            return command == AutomationRunCommand.name ? await runAutomation(run) : await serveRun(run)
        case commandCheck:
            return await answer(AgentCommandCheck(arguments: Array(arguments.dropFirst())))
        case ServerDevicesCommand.name:
            return await trust(Array(arguments.dropFirst()))
        case ServerAutomationConnections.launchCommand:
            guard arguments.count == 2 else { return nil }
            return await launch(arguments[1])
        case ServerAutomationConnections.sshCommand:
            if arguments.count == 2 { return await ssh(arguments[1], exec: nil) }
            guard arguments.count == 4, arguments[2] == "--exec" else { return nil }
            return await ssh(arguments[1], exec: arguments[3])
        default:
            return await followLog(arguments)
        }
    }

    static let usage = """
        Usage: drakkar-host <command>
          proxy --stdio   relay one Drakkar client on stdin and stdout to the daemon
          daemon [--replace] [--detach]
                          run the host; --replace takes over from a daemon of this build too,
                          --detach runs it in the background
          session <id> [--detach] [--cwd <folder>] [--size <cols>x<rows>] -- <program> [arguments...]
                          run a program on a terminal as a session the daemon finds; --detach
                          starts it in the background, in a systemd scope of its own where
                          systemd answers (an id is 1 to 36 of a-z, 0-9 and -)
          automation-run --run <id>
                          run an automation's run the daemon started, in a process of its own
          mcp-ssh <connection> [--exec <command>]
                          serve an SSH connection's MCP server on stdin and stdout, or run one
                          command of a script on its host, with this server's key for it
          mcp-run --run <id>
                          serve the MCP server of an automation's run on stdin and stdout
          command-check --agent <agent> [<command>...]
                          tell whether the call of the agent on stdin runs only these commands:
                          status 2 and the reason on stderr when it does not
          mcp-launch <connection>
                          become a connection's MCP server, its secrets filled in
          devices --owner <key> | --forget <key>
                          trust the devices of the Mac with this key, 64 hex digits, and print
                          this server's keys as JSON, or trust them no more
          version         print the build and protocol version as JSON
          check           print what this machine has and lacks for Drakkar as JSON
          machine-key     print the key of this machine among those that share the home
          log --follow [--time-zone <zone>] [--utc-offset <seconds>]
                          print the host's log as it grows, its last 200 lines first, each
                          line's time in the zone given (else at the offset given)

        """

    private static func trust(_ arguments: [String]) async -> Int32? {
        guard let command = ServerDevicesCommand(arguments: arguments) else { return nil }
        do {
            let folder = try HostFolder.ofCurrentUser().machineDevicesFolder()
            let keys = try await command.run(in: ServerDeviceFiles(folder: URL(filePath: folder)))
            return keys.map { printJSON($0, pretty: false) } ?? 0
        } catch {
            Output.write("drakkar-host: \(ErrorText.of(error))\n", to: STDERR_FILENO)
            return 1
        }
    }

    /// Prints the key of this machine in the host's folder, `machines/<key>/`.
    private static func printMachineKey() -> Int32 {
        do {
            Output.write(try HostFolder.ofCurrentUser().machineKey + "\n", to: STDOUT_FILENO)
            return 0
        } catch {
            Output.write("drakkar-host: \(ErrorText.of(error))\n", to: STDERR_FILENO)
            return 1
        }
    }

    /// Answers `log --follow`: follows the host's log until the terminal showing it goes away; `nil` for anything else.
    private static func followLog(_ arguments: [String]) async -> Int32? {
        guard arguments.first == "log", let command = LogCommand(arguments: Array(arguments.dropFirst())) else {
            return nil
        }
        let file: String
        do {
            file = try HostFolder.ofCurrentUser().logFile()
        } catch {
            Output.write("drakkar-host: \(ErrorText.of(error))\n", to: STDERR_FILENO)
            return 1
        }
        let offset = LogFollower.utcOffset(zone: command.zone, fallback: command.utcOffset)
        let watcher = InotifyWatcher(log: LinuxPlatform(logFile: file, process: "log").log)
        let status = await LogFollower.run(path: file, watcher: watcher, utcOffset: offset)
        if status != 0 { Output.write("drakkar-host: the log's folder cannot be watched\n", to: STDERR_FILENO) }
        return status
    }

    /// The engine of the daemon, with what stops before it: this process's composition root builds it.
    private static func engine(
        hostId: HostID,
        platform: LinuxPlatform,
        storage: HostStorage,
        daemon: any HostDaemonControl
    ) -> DaemonEngine {
        let agents = serverAgents(platform: platform)
        let agentProxy = serverProxy()
        let home = (try? HostFolder.ofCurrentUser())?.home ?? ProcessInfo.processInfo.environment["HOME"] ?? "/"
        let connections = ConnectionStore(
            folder: storage.folder?.appending(path: ConnectionStore.folderName, directoryHint: .isDirectory),
            log: platform.log,
            proxy: { agentProxy.kept() }
        )
        let automations = automationFolder(log: platform.log).map { folder in
            var parts = automationParts(folder: folder, platform: platform, connections: connections, agents: agents)
            parts.runProcesses = AutomationRunLauncher(program: parts.program, dataFolder: folder, log: platform.log)
            return parts
        }
        let scheduler = Scheduler()
        let engine = HostEngine.server(
            identity: HostEngine.Identity(hostId: hostId, build: hostBuild),
            platform: platform,
            storage: storage,
            adapters: HostAgentAdapters(agents.map(\.adapter)),
            home: URL(filePath: home, directoryHint: .isDirectory),
            parts: ServerEngineParts(
                gitAccess: gitAccess(home: home, platform: platform, proxy: { agentProxy.ofPrograms() }),
                languageServers: languageServers(),
                connections: connections,
                automations: automations.map { .kept($0) } ?? .folderRefused,
                ask: askParts(platform: platform, agents: agents),
                daemon: SchedulingDaemon(daemon: daemon, scheduler: scheduler),
                flowPlugins: flowPlugins(log: platform.log),
                devices: devices(log: platform.log) { AgentProxy.inEnvironment(agentProxy.ofPrograms()) },
                configuration: connectionConfiguration(),
                retireWait: retireWait()
            )
        )
        // The agents' own updaters are off: the host keeps their versions current itself.
        // `DRAKKAR_HOST_NO_AGENT_UPDATES` keeps the tests' fake agents, with no download.
        if ProcessInfo.processInfo.environment["DRAKKAR_HOST_NO_AGENT_UPDATES"] == nil {
            for agent in agents {
                engine.background.follow { await agent.setup.keepCurrent(every: agentUpdateInterval) }
            }
        }
        // The host's folder and, as a rule, the projects and their workspaces live in the home: its disk is watched.
        let lowDisk = lowDiskMark()
        let homeFolder = URL(filePath: home, directoryHint: .isDirectory)
        engine.background.follow { await engine.watchDiskSpace(of: homeFolder, lowBelow: lowDisk) }
        if let automations {
            // The daemon is the server's scheduler: its automations run with no Mac connected.
            let runner = AutomationRunner(parts: automations, news: engine.automationNews)
            scheduler.runner = runner
            let interval = automationTick()
            // It ends once the scheduler retires, before the engine stops.
            engine.background.run { _ = await runner.serve(interval: interval, untilIdle: false) }
        }
        let stop = ServiceGroup.Wait.processes
        return DaemonEngine(
            engine,
            stops: [
                // Only the next daemon starts runs; those under way go on in their own processes.
                ServiceGroup.Entry("the scheduler of automations", waits: stop) { await scheduler.runner?.retire() }
            ]
                + agents.map { agent in
                    ServiceGroup.Entry("the downloads of \(agent.adapter.agent.productName)", waits: stop) {
                        await agent.setup.stopInstalls()
                    }
                }
        )
    }

    private static func devices(
        log: DrakkarLog,
        proxy: @escaping ConnectionProxySource
    ) -> ServerFolderPart<DeviceParts> {
        do {
            let folder = try HostFolder.ofCurrentUser().machineDevicesFolder()
            return .kept(DeviceParts(trusted: ServerDeviceFiles(folder: URL(filePath: folder)), proxy: proxy))
        } catch {
            log.error("Paired devices are off: no folder for them", error: error)
            return .folderRefused
        }
    }

    /// The folder of this machine's automations, Inbox and runs, `machines/<key>/state/`: two machines of one home
    /// would otherwise both run each automation.
    ///
    /// - Returns: `nil` when it cannot be made, which is logged: the machine then has no automations.
    private static func automationFolder(log: DrakkarLog) -> URL? {
        do {
            return URL(filePath: try HostFolder.ofCurrentUser().machineStateFolder(), directoryHint: .isDirectory)
        } catch {
            log.error("Automations are off: no state folder of this machine", error: error)
            return nil
        }
    }

    /// How often the daemon's scheduler reads the schedule.
    ///
    /// `DRAKKAR_HOST_AUTOMATION_TICK_MS` sets it for the tests, whose scheduled run would wait a minute for a tick.
    private static func automationTick() -> Duration {
        guard let raw = ProcessInfo.processInfo.environment["DRAKKAR_HOST_AUTOMATION_TICK_MS"],
            let milliseconds = Int(raw), milliseconds > 0
        else { return AutomationRunner.tickInterval }
        return .milliseconds(milliseconds)
    }

    /// What the server's automations work with, in this machine's folder of them `folder`: the daemon's scheduler,
    /// a run's own process and a run's MCP server alike; the agents are those of `agents` that run automations here.
    private static func automationParts(
        folder: URL,
        platform: LinuxPlatform,
        connections: ConnectionStore,
        agents: [ServerAgent]
    ) -> AutomationRunnerParts {
        let program = ownProgram
        let processes = platform.processes
        let table = platform.processTable
        let agents = agents.filter { $0.adapter.kind.isAble(to: .automations, onServer: true) }
        var parts = AutomationRunnerParts(
            folder: folder,
            agents: runners(of: agents, processes: processes),
            sessions: AgentDefinitions.known.sessionVariables,
            connections: ServerAutomationConnections(
                store: connections,
                program: program,
                log: platform.log,
                processes: processes,
                machineFolder: folder
            ),
            processes: processes,
            loading: AgentDefinitions.known.flowLoadCommands,
            hashing: platform.sha256,
            watcher: platform.watcher,
            trash: { try platform.moveToTrash($0) },
            fold: { $0.lowercased() },
            // A server has no banners: what its runs leave reaches the user through the notices' journal.
            banners: { _ in },
            leftBehind: MachineProcesses(table: table),
            allPIDs: { Set(table.allPIDs()) },
            resolveEnvironment: {
                environment(of: agents)
            },
            // No window is ever there on a server: the clients read the journal when they connect.
            appIsRunning: { false },
            program: program,
            log: platform.log
        )
        parts.readsMacClock = true
        return parts
    }

    /// What the server answers questions about its copies' code with: those of `agents` that answer them here, started
    /// as an automation's agent is.
    private static func askParts(platform: LinuxPlatform, agents: [ServerAgent]) -> AskParts {
        let agents = agents.filter { $0.adapter.kind.isAble(to: .ask, onServer: true) }
        return AskParts(
            agents: runners(of: agents, processes: platform.processes),
            environment: { environment(of: agents) }
        )
    }

    private static func runners(of agents: [ServerAgent], processes: any ProcessRunner)
        -> [AgentKind: any AgentHeadlessRunning & AgentAskRunning]
    {
        Dictionary(
            uniqueKeysWithValues: agents.map { ($0.adapter.kind, $0.setup.headlessRunner(processes: processes)) }
        )
    }

    private static func environment(of agents: [ServerAgent]) -> [String: String] {
        agents.reduce(into: ProcessInfo.processInfo.environment) { environment, agent in
            environment.merge(agent.setup.agentEnvironment()) { _, own in own }
        }
    }

    /// What `drakkar-host automation-run`, `mcp-run`, `mcp-launch` and `mcp-ssh` work on: the daemon's files, without a
    /// daemon; an agent that closed their stdio ends a write with an error, not the process.
    private struct CommandSetup {
        /// This machine's folder of automations.
        let data: URL
        let platform: LinuxPlatform
        let agents: [ServerAgent]
        let connections: ConnectionStore

        init?() {
            Signals.outliveClosedPipes()
            guard let folder = try? HostFolder.ofCurrentUser(), let state = try? folder.subfolder("state"),
                let machine = try? folder.machineStateFolder()
            else { return nil }
            platform = LinuxPlatform(logFile: try? folder.logFile(), process: "automation")
            data = URL(filePath: machine, directoryHint: .isDirectory)
            agents = serverAgents(platform: platform)
            let agentProxy = serverProxy()
            connections = ConnectionStore(
                folder: URL(filePath: state, directoryHint: .isDirectory)
                    .appending(path: ConnectionStore.folderName, directoryHint: .isDirectory),
                log: platform.log,
                proxy: { agentProxy.kept() }
            )
        }
    }

    private static let commandCheck = "command-check"
    private static var ownProgram: String { Spawn.ownProgram ?? CommandLine.arguments[0] }

    /// The agent's hook blocks the call on any status but 0, and tells what is in standard error on 2.
    private static func answer(_ check: AgentCommandCheck) async -> Int32 {
        var input = Data()
        for await chunk in StandardInput.chunks() { input.append(contentsOf: chunk) }
        guard let refusal = check.refusal(ofCall: input) else { return 0 }
        Output.write("\(refusal)\n", to: STDERR_FILENO)
        return 2
    }

    /// `drakkar-host automation-run --run <id>`: the run, to its end, in this process.
    private static func runAutomation(_ run: UUID) async -> Int32 {
        guard let setup = CommandSetup() else {
            Output.write("drakkar-host: no data folder\n", to: STDERR_FILENO)
            return 1
        }
        let parts = automationParts(
            folder: setup.data,
            platform: setup.platform,
            connections: setup.connections,
            agents: setup.agents
        )
        return await AutomationRunCommand.run(run, parts: parts)
    }

    /// `drakkar-host mcp-run --run <id>`: serves the run's MCP server on stdio until its agent closes it.
    private static func serveRun(_ run: UUID) async -> Int32 {
        guard let setup = CommandSetup() else {
            Output.write("drakkar-host: no data folder\n", to: STDERR_FILENO)
            return 1
        }
        let parts = automationParts(
            folder: setup.data,
            platform: setup.platform,
            connections: setup.connections,
            agents: setup.agents
        )
        let machine = AutomationRunServer.Machine(
            // A server lists no projects by name: an automation there has its project.
            projects: { [] },
            // The Mac's window starts a task only by its user's setting, which it checks as it takes the request.
            canCreateWorkspaces: { true },
            wakeApp: {},
            serverVersion: hostBuild
        )
        let server = AutomationRunServer(runID: run, parts: parts, machine: machine)
        await MCPStdio.serve(server.responder, input: StandardInput.chunks()) { POSIX.writeAll(STDOUT_FILENO, $0) }
        await server.stopConnections()
        return 0
    }

    /// `drakkar-host mcp-launch <connection>`: becomes the connection's stdio server, as `Drakkar mcp:launch` on a Mac.
    private static func launch(_ connection: String) async -> Int32 {
        guard let setup = CommandSetup() else {
            Output.write("drakkar-host: no data folder\n", to: STDERR_FILENO)
            return 1
        }
        let connections = ServerAutomationConnections(
            store: setup.connections,
            program: ownProgram,
            log: setup.platform.log
        )
        let server: MCPStdioServer
        do throws(AutomationConnectionRefusal) {
            server = try await connections.launch(connection, environment: ProcessInfo.processInfo.environment)
        } catch {
            Output.write("drakkar-host: \(ErrorText.of(error))\n", to: STDERR_FILENO)
            return 1
        }
        let variables = server.env.map { "\($0.key)=\($0.value)" }
        do {
            try Spawn.become([server.command] + server.args, environment: variables)
        } catch {
            Output.write("drakkar-host: \(connection): \(ErrorText.of(error))\n", to: STDERR_FILENO)
        }
        return 1
    }

    /// `drakkar-host mcp-ssh <connection> [--exec <command>]`: the MCP server of an SSH connection on stdio, or one
    /// command of a script, with the key at this server's path for it.
    private static func ssh(_ connection: String, exec command: String?) async -> Int32 {
        guard let setup = CommandSetup() else {
            Output.write("drakkar-host: no data folder\n", to: STDERR_FILENO)
            return 1
        }
        let connections = ServerAutomationConnections(
            store: setup.connections,
            program: Spawn.ownProgram ?? CommandLine.arguments[0],
            log: setup.platform.log
        )
        let processes = setup.platform.processes
        let home = SSHKeyPath.home
        guard let command else {
            let responder = SSHExecTool.responder(
                connection: connection,
                serverVersion: hostBuild,
                agentIdleLimit: MCPConfig.toolIdleLimit
            ) { command, timeout in
                await connections.exec(connection, command: command, timeout: timeout, processes: processes, home: home)
            }
            await MCPStdio.serve(responder, input: StandardInput.chunks()) { POSIX.writeAll(STDOUT_FILENO, $0) }
            return 0
        }
        let ran = await connections.exec(
            connection,
            command: command,
            timeout: SSHExecTool.commandLimit,
            processes: processes,
            home: home
        )
        switch ran {
        case .success(let result):
            _ = POSIX.writeAll(STDOUT_FILENO, [UInt8](result.stdout))
            _ = POSIX.writeAll(STDERR_FILENO, [UInt8](result.stderr))
            return result.status
        case .failure(let failure):
            Output.write("drakkar-host: \(ErrorText.of(failure))\n", to: STDERR_FILENO)
            return 255
        }
    }

    /// Where the agents' flow plugins are built: this machine's `support/`, as their hooks name its port.
    ///
    /// - Returns: `folderRefused` when the folder cannot be made, which is logged: the agents then start without plugins.
    private static func flowPlugins(log: DrakkarLog)
        -> ServerFolderPart<FlowPluginSetup>
    {
        do {
            let support = try HostFolder.ofCurrentUser().machineSupportFolder()
            return .kept(FlowPluginSetup(folder: URL(filePath: support, directoryHint: .isDirectory)))
        } catch {
            log.error("The flows' plugins are off: no support folder", error: error)
            return .folderRefused
        }
    }

    /// How long a Delete waits for the clients to retire the tabs of its folders.
    ///
    /// `DRAKKAR_HOST_RETIRE_WAIT_MS` sets it for the tests, whose client reads the disk of a machine under load between
    /// the ask and its answer.
    private static func retireWait() -> Duration {
        guard let raw = ProcessInfo.processInfo.environment["DRAKKAR_HOST_RETIRE_WAIT_MS"], let milliseconds = Int(raw),
            milliseconds > 0
        else { return HostEngine.retireWait }
        return .milliseconds(milliseconds)
    }

    /// The free space the disk of the home is low below.
    ///
    /// `DRAKKAR_HOST_LOW_DISK_MIB` sets it for the tests: their machines' homes are on the disk of Docker's machine,
    /// which other containers fill, and its notice would come among the ones a test expects. At 0 the disk is never
    /// low.
    private static func lowDiskMark() -> Int64 {
        guard let raw = ProcessInfo.processInfo.environment["DRAKKAR_HOST_LOW_DISK_MIB"], let mebibytes = Int64(raw),
            (0...(1 << 32)).contains(mebibytes)
        else { return DiskSpace.lowBelow }
        return mebibytes << 20
    }

    /// The timings of the daemon's connections to its clients.
    ///
    /// `DRAKKAR_HOST_LAG_AGE_MS` sets the age at which a terminal stream's unsent output counts as lagging, for the
    /// tests: at 0 every queued chunk drops, so a test sees what a client whose queue drops gets without waiting
    /// for a slow one to fall behind.
    private static func connectionConfiguration() -> FrameConnection.Configuration {
        var configuration = FrameConnection.Configuration()
        if let raw = ProcessInfo.processInfo.environment["DRAKKAR_HOST_LAG_AGE_MS"], let milliseconds = Int(raw),
            milliseconds >= 0
        {
            configuration.lagAge = .milliseconds(milliseconds)
        }
        return configuration
    }

    /// Where the editors' language servers are found on the server: the daemon's `PATH` and the folders a user's
    /// servers live in; their indexes in `~/.drakkar-host/machines/<key>/cache/lsp`, as two machines of one home must
    /// not write one index.
    private static func languageServers() -> LanguageServerSetup {
        let environment = ProcessInfo.processInfo.environment
        let folder = try? HostFolder.ofCurrentUser()
        let home = folder?.home ?? environment["HOME"] ?? "/"
        return LanguageServerSetup(
            home: home,
            cacheFolder: ((try? folder?.machineFolder()) ?? home + "/.drakkar-host") + "/cache/lsp",
            environment: { environment },
            runtimePaths: LanguageServerSetup.linuxRuntimePaths,
            processId: getpid()
        )
    }

    /// The server's own git access in `home`: git and ssh-keygen go out by the agents' proxy.
    private static func gitAccess(
        home: String,
        platform: LinuxPlatform,
        proxy: @escaping @Sendable () -> [String: String]
    ) -> GitAccess {
        GitAccess(
            home: home,
            keyComment: "drakkar-host@" + ProcessInfo.processInfo.hostName,
            runner: platform.processes,
            variables: proxy,
            hostEnvironment: ProcessInfo.processInfo.environment,
            log: platform.log
        )
    }

    /// How often the host looks for a newer version of its agent.
    private static let agentUpdateInterval: Duration = .seconds(6 * 60 * 60)

    /// The proxy of the server, which every agent, download and connection goes through.
    private static func serverProxy() -> HostAgentProxy {
        HostAgentProxy(secrets: serverFolders().secrets, hostEnvironment: ProcessInfo.processInfo.environment)
    }

    private static func serverFolders() -> ServerHostFolders {
        let folder = try? HostFolder.ofCurrentUser()
        let home = folder?.home ?? ProcessInfo.processInfo.environment["HOME"] ?? "/"
        let root = folder?.path ?? home + "/.drakkar-host"
        return ServerHostFolders(
            root: URL(filePath: root, directoryHint: .isDirectory),
            secrets: URL(filePath: root + "/secrets", directoryHint: .isDirectory),
            home: home,
            machine: folder?.machineKey ?? "unknown"
        )
    }

    /// The agents the host installs and signs in for its agents in `~/.drakkar-host`, apart from the user's own.
    private static func serverAgents(platform: LinuxPlatform) -> [ServerAgent] {
        let environment = ProcessInfo.processInfo.environment
        let host = serverFolders()
        var agents = [ClaudeHostAdapter.onServer(in: host, platform: platform, hostEnvironment: environment)]
        do {
            let folder = try HostFolder.ofCurrentUser()
            agents.append(
                CodexHostAdapter.onServer(
                    in: host,
                    platform: platform,
                    hostEnvironment: environment,
                    parts: CodexServerParts(
                        sockets: CodexSockets(
                            temporary: URL(filePath: try folder.runFolder(), directoryHint: .isDirectory),
                            support: URL(filePath: try folder.machineSupportFolder(), directoryHint: .isDirectory)
                        ),
                        dialer: CodexSocketDialer(),
                        commandCheck: { [ownProgram, commandCheck] + $0.arguments }
                    )
                )
            )
        } catch {
            platform.log.error("\(AgentKind.codex.productName) is off: no folder for its tabs", error: error)
        }
        return agents
    }

    /// The options of `daemon`, `nil` for an unknown one.
    private static func daemonOptions(_ arguments: ArraySlice<String>) -> Set<String>? {
        let options = Set(arguments)
        return options.isSubset(of: ["--replace", "--detach"]) && options.count == arguments.count ? options : nil
    }

    /// Starts the daemon in a session of its own, with no terminal, and returns at once; the daemon is then
    /// nobody's child.
    private static func detach(replace: Bool) -> Int32 {
        setsid()
        guard let program = Spawn.ownProgram else {
            Output.write("drakkar-host: /proc/self/exe does not read\n", to: STDERR_FILENO)
            return 1
        }
        do {
            _ = try Spawn.start([program, "daemon"] + (replace ? ["--replace"] : []))
            return 0
        } catch {
            Output.write("drakkar-host: \(ErrorText.of(error))\n", to: STDERR_FILENO)
            return 1
        }
    }

    /// Prints the machine's report: 0 when it lacks nothing, 1 otherwise.
    private static func check() async -> Int32 {
        let folder: HostFolder
        do {
            folder = try HostFolder.ofCurrentUser()
        } catch {
            Output.write("drakkar-host: \(ErrorText.of(error))\n", to: STDERR_FILENO)
            return 1
        }
        let report = await SystemReport.current(folder: folder, processes: SpawnRunner())
        guard printJSON(report, pretty: true) == 0 else { return 1 }
        return report.problems.isEmpty ? 0 : 1
    }

    private static func printJSON(_ value: some Encodable, pretty: Bool) -> Int32 {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        if pretty { encoder.outputFormatting.insert(.prettyPrinted) }
        guard let json = try? encoder.encode(value) else {
            Output.write("drakkar-host: cannot encode the output\n", to: STDERR_FILENO)
            return 1
        }
        POSIX.writeAll(STDOUT_FILENO, Array(json) + Array("\n".utf8))
        return 0
    }
}

/// What `drakkar-host version` prints.
struct Version: Encodable {
    var build: String
    var protocolVersion: Int
    var os: String
    var arch: String

    static var current: Version {
        let system = LinuxPlatform.currentSystem
        return Version(build: hostBuild, protocolVersion: ProtocolVersion.current, os: system.os, arch: system.arch)
    }
}

/// Text on stdout and stderr, written straight to the descriptors: stdout carries nothing else.
enum Output {
    static func write(_ text: String, to descriptor: Int32) {
        POSIX.writeAll(descriptor, Array(text.utf8))
    }
}

/// The daemon's scheduler of automations, once it is made: the engine is made before it.
private final class Scheduler: Sendable {
    private let held = Mutex<AutomationRunner?>(nil)

    var runner: AutomationRunner? {
        get { held.withLock { $0 } }
        set { held.withLock { $0 = newValue } }
    }
}

/// The daemon as the engine reaches it: when it gives way or stops, its scheduler of automations stops too, so only
/// the next daemon starts runs; the runs under way go on in their own processes, and the next daemon follows them.
private struct SchedulingDaemon: HostDaemonControl {
    let daemon: any HostDaemonControl
    let scheduler: Scheduler

    func isTakingOver(_ pid: Int32) async -> Bool { await daemon.isTakingOver(pid) }

    func handOver(to build: String) async throws(HostError) {
        try await daemon.handOver(to: build)
        // Before the answer: the next daemon looks for the runs once it has it.
        await scheduler.runner?.retire()
    }

    func shutDown(endingSessions: Bool) async throws(HostError) {
        try await daemon.shutDown(endingSessions: endingSessions)
        // The runs stop with the sessions, once the daemon took the stop: the user asked for nothing of it to go on.
        if endingSessions, let runner = scheduler.runner { await runner.stopRuns() }
        await scheduler.runner?.retire()
    }

    func exit() async {
        await daemon.exit()
    }
}
