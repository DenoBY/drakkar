import DrakkarHost
import DrakkarHostLinux
import DrakkarModel
import DrakkarProtocol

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
/// - `version`: the build and protocol version, for the Mac to check after installing the binary.
/// - `check`: what the machine has and lacks for Drakkar.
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
            status = check()
        case ["help"], ["--help"], ["-h"]:
            Output.write(usage, to: STDOUT_FILENO)
            status = 0
        default:
            Output.write(usage, to: STDERR_FILENO)
            status = 64
        }
        exit(status)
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
          version         print the build and protocol version as JSON
          check           print what this machine has and lacks for Drakkar as JSON

        """

    /// The engine of the daemon: this process's composition root builds it.
    private static func engine(
        hostId: HostID,
        platform: LinuxPlatform,
        storage: HostStorage,
        daemon: any HostDaemonControl
    ) -> HostEngine {
        let setup = claudeSetup(platform: platform)
        let home = (try? HostFolder.ofCurrentUser())?.home ?? ProcessInfo.processInfo.environment["HOME"] ?? "/"
        // Claude Code's own updater is off for the agents: the host keeps its versions current itself.
        Task { await setup.installer.keepCurrent(every: claudeUpdateInterval) }
        return HostEngine(
            identity: HostEngine.Identity(hostId: hostId, build: hostBuild),
            platform: platform,
            storage: storage,
            claude: setup.folders.claudeFolders,
            agents: AgentRegistry([ClaudeAgent.profile]),
            home: URL(filePath: home, directoryHint: .isDirectory),
            claudeSetup: setup,
            gitAccess: gitAccess(home: home, platform: platform, proxy: { setup.proxy() }),
            languageServers: languageServers(),
            connections: ConnectionStore(
                folder: storage.folder?.appending(path: ConnectionStore.folderName, directoryHint: .isDirectory),
                log: platform.log
            ),
            daemon: daemon,
            flowPlugins: flowPlugins(log: platform.log),
            configuration: connectionConfiguration(),
            retireWait: retireWait()
        )
    }

    /// Where the agents' flow plugins are built: this machine's `support/`, as their hooks name its port.
    ///
    /// - Returns: `nil` when the folder cannot be made, which is logged: the agents then start without plugins.
    private static func flowPlugins(log: any HostLog) -> FlowPluginSetup? {
        do {
            let support = try HostFolder.ofCurrentUser().machineSupportFolder()
            return FlowPluginSetup(root: ClaudeFlowPlugin.root(in: URL(filePath: support, directoryHint: .isDirectory)))
        } catch {
            log.error("The flows' plugins are off: no support folder", detail: String(describing: error))
            return nil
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

    /// How often the host looks for a newer Claude Code.
    private static let claudeUpdateInterval: Duration = .seconds(6 * 60 * 60)

    /// The Claude Code the host installs and signs in for its agents, in `~/.drakkar-host/claude`: the agents'
    /// `CLAUDE_CONFIG_DIR` is its `config/`, apart from the user's own `~/.claude`.
    private static func claudeSetup(platform: LinuxPlatform) -> ClaudeSetup {
        let environment = ProcessInfo.processInfo.environment
        let folder = try? HostFolder.ofCurrentUser()
        let home = folder?.home ?? environment["HOME"] ?? "/"
        let root = folder?.path ?? home + "/.drakkar-host"
        let folders = ClaudeSetupFolders(
            root: URL(filePath: root + "/claude", directoryHint: .isDirectory),
            secrets: URL(filePath: root + "/secrets", directoryHint: .isDirectory),
            home: home,
            machine: folder?.machineKey ?? "unknown"
        )
        return ClaudeSetup(folders: folders, platform: platform, hostEnvironment: environment)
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
            Output.write("drakkar-host: \(error)\n", to: STDERR_FILENO)
            return 1
        }
    }

    /// Prints the machine's report: 0 when it lacks nothing, 1 otherwise.
    private static func check() -> Int32 {
        let folder: HostFolder
        do {
            folder = try HostFolder.ofCurrentUser()
        } catch {
            Output.write("drakkar-host: \(error)\n", to: STDERR_FILENO)
            return 1
        }
        let report = SystemReport.current(folder: folder)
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
