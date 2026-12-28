import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Synchronization

#if canImport(DrakkarHostDarwin)
    import DrakkarHostDarwin
#elseif canImport(DrakkarHostLinux)
    import DrakkarHostLinux
#endif

/// A host the conformance suite runs against: each test opens its own connections to it.
protocol HostUnderTest: Sendable {
    /// The id and build the host must report.
    var identity: HostEngine.Identity { get }

    /// Opens a new connection to the host.
    func connect() async throws -> any HostTransport

    /// The disk of the host's machine, where a test makes what the host works on.
    var disk: any TestDisk { get }
}

/// The hosts ``HostSuites/HostConformanceTests`` runs against.
enum HostKind: Hashable, Sendable, CustomStringConvertible {
    /// The engine in this process over a transport in memory, as the app runs this Mac's host.
    case inProcess
    /// `drakkar-host proxy --stdio` of a Linux build on the machine of this name, over its stdin and stdout
    /// as over ssh: a Docker container on macOS, a child process on Linux.
    case linuxStdio(String)

    static var allCases: [HostKind] {
        [.inProcess] + LinuxMachines.names.map { .linuxStdio($0) }
    }

    var description: String {
        switch self {
        case .inProcess: "inProcess"
        case .linuxStdio(let name): "linuxStdio(\(name))"
        }
    }

    /// The host of this kind.
    ///
    /// - Throws: Cancels the test, which is then skipped, when there is no Docker here; fails it when the
    ///   Linux machines could not start.
    func start() throws -> any HostUnderTest {
        switch self {
        case .inProcess: InProcessHost()
        case .linuxStdio(let name): LinuxStdioHost(machine: try LinuxMachines.require(name))
        }
    }

    /// Starts the host with its programs run by `processes`, where the host runs in this process; a host of its own
    /// runs its own.
    func start(processes: any ProcessRunner) throws -> any HostUnderTest {
        switch self {
        case .inProcess: InProcessHost(platform: InProcessHost.platform(processes: processes))
        case .linuxStdio: try start()
        }
    }

    /// How long a Delete of a host of the tests waits for the clients to retire its tabs.
    static let retireWait = Duration.seconds(60)

    /// Runs `body` with a host of its own, which keeps nothing of another test's: an engine of its own here, a
    /// daemon in a home of its own on a Linux machine, its home removed after `body`.
    ///
    /// - Parameter body: Takes the host and its folder of Claude Code, which is there and empty.
    /// - Throws: What `body` throws, or why the host could not start.
    func withFreshHost(_ body: (any HostUnderTest, _ claude: URL) async throws -> Void) async throws {
        switch self {
        case .inProcess:
            let claude = try LocalDisk().makeFolder(named: "drakkar-host-claude")
            defer { try? FileManager.default.removeItem(at: claude) }
            // Its flows' plugins in a folder of its own, as a server's in its `support/`.
            let support = try LocalDisk().makeFolder(named: "drakkar-host-support")
            defer { try? FileManager.default.removeItem(at: support) }
            let host = InProcessHost(
                claude: ClaudeFolders(root: claude),
                flowPlugins: support
            )
            try await body(host, claude)
        case .linuxStdio(let name):
            // A Delete waits for the test's answer as long as the test's reads of a machine under load may take.
            let home = FreshHome(on: try LinuxMachines.require(name))
                .with(environment: ["DRAKKAR_HOST_RETIRE_WAIT_MS": String(Self.retireWait.components.seconds * 1000)])
            let host = FreshLinuxHost(home: home, hostId: HostID(rawValue: UUID().uuidString.lowercased()))
            // The agents' Claude Code on a server: the host's own, apart from the user's `~/.claude`.
            let claude = URL(filePath: home.hostFolder + "/claude/config", directoryHint: .isDirectory)
            do {
                try await host.keepHostId()
                try await host.disk.makeFolders(claude)
                try await body(host, claude)
            } catch {
                // What its host wrote, on stderr before the home goes: why a daemon did not start or answer is there.
                let log = try? await home.run("tail -n 40 '\(home.hostFolder)/logs/drakkar-host.log'")
                let text = "The host in \(home.path) on \(name) ended in \(error); its log:\n\(log?.output ?? "none")\n"
                FileHandle.standardError.write(Data(text.utf8))
                await home.remove()
                throw error
            }
            await home.remove()
        }
    }
}

/// `drakkar-host proxy --stdio` on a Linux machine: each connection is a process of its own.
struct LinuxStdioHost: HostUnderTest {
    let machine: LinuxMachine

    var identity: HostEngine.Identity { machine.identity }

    func connect() throws -> any HostTransport {
        try machine.proxy()
    }

    var disk: any TestDisk { machine.disk }
}

/// `drakkar-host proxy --stdio` in a home of its own on a Linux machine: its daemon is the test's alone.
struct FreshLinuxHost: HostUnderTest {
    let home: FreshHome
    let hostId: HostID

    var identity: HostEngine.Identity { HostEngine.Identity(hostId: hostId, build: home.machine.identity.build) }

    /// Keeps the host's id in the home before its daemon starts, beside the machine's id, as the images keep theirs.
    func keepHostId() async throws {
        let state = home.hostFolder + "/state"
        let line =
            "install -d -m 700 '\(home.hostFolder)' '\(state)' && "
            + "machine=$(cat /etc/machine-id /var/lib/dbus/machine-id 2>/dev/null | grep -m 1 . || true) && "
            + "printf '%s\\n%s\\n' '\(hostId.rawValue)' \"$machine\" >'\(state)/host-id' && chmod 600 '\(state)/host-id'"
        let result = try await home.run(line)
        guard result.status == 0 else {
            throw FixtureError(description: "No host id in \(home.path): \(result.errors)")
        }
    }

    func connect() throws -> any HostTransport {
        try home.proxy()
    }

    var disk: any TestDisk { home.machine.disk }
}

/// The engine on this system's platform, reached in memory.
struct InProcessHost: HostUnderTest {
    let engine: HostEngine
    /// The root of the flow plugins the engine builds, `nil` for one of its own.
    let flowPlugins: URL?

    init(
        role: HostEngine.Role = .userMac,
        platform: any HostPlatform = Self.systemPlatform,
        storage: HostStorage = .inMemory,
        claude: ClaudeFolders = Self.noClaude,
        agent: AgentUnderTest = .claude,
        agents: AgentRegistry = AgentRegistry([]),
        connections: ConnectionStore? = nil,
        book: (any ConnectionsBook & ConnectionsBookEdits)? = nil,
        connectionUndoWindow: Duration = RemovedConnection.undoWindow,
        automations: AutomationRunnerParts = .idle(),
        ask: AskParts = .unanswered,
        turnTimings: AgentTurnTimings = AgentTurnTimings(),
        liveSessions: (@Sendable () -> AsyncStream<[AgentPresence]>)? = nil,
        flowPlugins: URL? = nil,
        languageServers: LanguageServerSetup = .ofTheTest,
        devices: DeviceParts = .none,
        deviceSeams: DeviceLinkSeams = DeviceLinkSeams(),
        deleteParts: DeleteParts = DeleteParts()
    ) {
        self.flowPlugins = flowPlugins
        let identity = HostEngine.Identity(hostId: HostID(rawValue: UUID().uuidString), build: "test-build")
        let adapters = agent.adapters(claude: claude, registry: agents)
        let seams = HostEngine.TestSeams(
            turnTimings: turnTimings,
            connectionUndoWindow: connectionUndoWindow,
            liveSessions: liveSessions,
            deleteParts: deleteParts,
            connectionsCopy: role == .server ? book : nil,
            devices: deviceSeams
        )
        assert(connections == nil || role == .server, "Only a server keeps a copy of the Mac's connections")
        switch role {
        case .userMac:
            engine = HostEngine.userMacForTests(
                identity: identity,
                platform: platform,
                storage: storage,
                adapters: adapters,
                languageServers: languageServers,
                connections: book ?? MemoryConnectionsBook(),
                automations: automations,
                ask: ask,
                flowPlugins: flowPlugins.map { FlowPluginSetup(folder: $0) } ?? .ofItsOwn,
                devices: devices,
                seams: seams
            )
        case .server:
            engine = HostEngine.serverForTests(
                identity: identity,
                platform: platform,
                storage: storage,
                adapters: adapters,
                languageServers: languageServers,
                connections: connections ?? ConnectionStore(folder: nil, log: DrakkarLog.silent),
                automations: automations,
                ask: ask,
                flowPlugins: flowPlugins.map { FlowPluginSetup(folder: $0) } ?? .ofItsOwn,
                devices: devices,
                seams: seams
            )
        case .scheduler:
            engine = HostEngine.schedulerForTests(
                identity: identity,
                platform: platform,
                adapters: adapters,
                seams: seams
            )
        }
        EngineWindow.open(on: engine)
    }

    var identity: HostEngine.Identity { engine.identity }

    func connect() async -> any HostTransport {
        await engine.connectInMemory()
    }

    var disk: any TestDisk { LocalDisk() }

    /// A folder of Claude Code that is not there: the user's own is never read by a test.
    static var noClaude: ClaudeFolders {
        ClaudeFolders(root: FileManager.default.temporaryDirectory.appending(path: "no-claude-\(UUID().uuidString)"))
    }

    /// The platform the app gives the engine on this system, with the tests' programs and a Trash that
    /// takes nothing: what it does not take is removed, as on a server, and the user's Trash stays as it was.
    static var systemPlatform: any HostPlatform {
        platform(processes: TestProcesses())
    }

    /// The platform of ``systemPlatform`` with its programs run by `processes`.
    static func platform(processes: any ProcessRunner) -> any HostPlatform {
        #if canImport(DrakkarHostDarwin)
            DarwinPlatform(
                processes: processes,
                trash: { _ in throw CocoaError(.featureUnsupported) },
                shell: "/bin/sh",
                removesWhatTrashRefuses: true
            )
        #else
            RecordingPlatform(processes: processes)
        #endif
    }
}

/// A platform that keeps what the engine logs; its programs run as the tests run them.
final class RecordingPlatform: HostPlatform {
    let system = HostSystem(os: "linux", arch: "aarch64")
    let processes: any ProcessRunner
    let watcher: (any FolderWatcher)? = RecordingPlatform.folderWatcher
    /// Runs setup and teardown without the user's login files.
    let shell = "/bin/sh"
    let terminals: any HostTerminals
    let relay: any RelayNetwork
    private let lines = Lines()

    /// - Parameters:
    ///   - processes: Runs the engine's programs.
    ///   - terminals: Opens the engine's terminals; by default the surface runs them itself, as on a Mac.
    ///   - relay: Opens the sockets to the relay; none by default.
    init(
        processes: any ProcessRunner = TestProcesses(),
        terminals: any HostTerminals = DirectTerminals(),
        relay: any RelayNetwork = NoRelayNetwork()
    ) {
        self.relay = relay
        self.processes = processes
        self.terminals = terminals
    }

    /// The folder watcher of every such platform. On Linux the host's own, inotify, which tells of a folder made and
    /// gone again at once, as a workspace's worktree added and removed: a poll misses what is gone by its next look.
    /// One for all, as on a Linux host: an instance each would run into the user's limit of inotify instances.
    #if canImport(DrakkarHostLinux)
        private static let folderWatcher: any FolderWatcher = InotifyWatcher(log: .silent)
    #else
        private static let folderWatcher: any FolderWatcher = PollingWatcher()
    #endif

    var log: DrakkarLog { DrakkarLog(.host, backend: lines) }

    #if canImport(DrakkarHostLinux)
        /// The server probe of a Linux host, which reads this machine's `/proc`.
        var serverProbe: (any ServerProbe)? { LinuxServerProbe() }

        /// Swaps as a Linux host does.
        func exchange(_ first: String, _ second: String) -> Int32? {
            LinuxPlatform.exchange(first, second)
        }
    #endif

    /// The errors logged so far.
    var errors: [String] { records.filter { $0.level >= .error }.map(\.message) }

    var records: [LogRecord] { lines.records.withLock { $0 } }

    func trash(_ item: URL) throws {
        throw CocoaError(.featureUnsupported)
    }

    /// A machine without a trash, as a server: what goes is removed.
    var removesWhatTrashRefuses: Bool { true }
}

private final class Lines: LogBackend {
    let records = Mutex<[LogRecord]>([])

    func accepts(_ level: LogLevel, in category: LogCategory) -> Bool { true }

    func write(_ record: LogRecord) {
        records.withLock { $0.append(record) }
    }
}
