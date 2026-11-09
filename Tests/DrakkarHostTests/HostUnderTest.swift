import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import Foundation
import Synchronization

#if canImport(DrakkarHostDarwin)
    import DrakkarHostDarwin
#endif

/// A host the conformance suite runs against: each test opens its own connections to it.
protocol HostUnderTest: Sendable {
    /// The id and build the host must report.
    var identity: HostEngine.Identity { get }

    /// Opens a new connection to the host.
    func connect() async throws -> any HostTransport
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

    /// The hosts on the machine of the test, which see the repositories and files it makes: git, files and
    /// their events; a Linux machine has none of them and refuses the watch and the trash.
    static var seeingTestFiles: [HostKind] { [.inProcess] }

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
}

/// `drakkar-host proxy --stdio` on a Linux machine: each connection is a process of its own.
struct LinuxStdioHost: HostUnderTest {
    let machine: LinuxMachine

    var identity: HostEngine.Identity { machine.identity }

    func connect() throws -> any HostTransport {
        try machine.proxy()
    }
}

/// The engine on this system's platform, reached in memory.
struct InProcessHost: HostUnderTest {
    let engine: HostEngine

    init(
        platform: any HostPlatform = Self.systemPlatform,
        storage: HostStorage = .inMemory,
        claude: ClaudeFolders = Self.noClaude
    ) {
        engine = HostEngine(
            identity: HostEngine.Identity(hostId: HostID(rawValue: UUID().uuidString), build: "test-build"),
            platform: platform,
            storage: storage,
            claude: claude
        )
    }

    var identity: HostEngine.Identity { engine.identity }

    func connect() async -> any HostTransport {
        await engine.connectInMemory()
    }

    /// A folder of Claude Code that is not there: the user's own is never read by a test.
    static var noClaude: ClaudeFolders {
        ClaudeFolders(root: FileManager.default.temporaryDirectory.appending(path: "no-claude-\(UUID().uuidString)"))
    }

    /// The platform the app gives the engine on this system, with the tests' programs and a Trash that
    /// takes nothing.
    static var systemPlatform: any HostPlatform {
        platform(processes: TestProcesses())
    }

    /// The platform of ``systemPlatform`` with its programs run by `processes`.
    static func platform(processes: any ProcessRunner) -> any HostPlatform {
        #if canImport(DrakkarHostDarwin)
            DarwinPlatform(processes: processes, trash: { _ in throw CocoaError(.featureUnsupported) })
        #else
            RecordingPlatform(processes: processes)
        #endif
    }
}

/// A platform that keeps what the engine logs; its programs run as the tests run them.
final class RecordingPlatform: HostPlatform {
    let system = HostSystem(os: "linux", arch: "aarch64")
    let processes: any ProcessRunner
    let watcher: (any FolderWatcher)? = PollingWatcher()
    private let lines = Lines()

    init(processes: any ProcessRunner = TestProcesses()) {
        self.processes = processes
    }

    var log: any HostLog { lines }

    /// The errors logged so far.
    var errors: [String] { lines.errors.withLock { $0 } }

    func trash(_ item: URL) throws {
        throw CocoaError(.featureUnsupported)
    }
}

private final class Lines: HostLog {
    let errors = Mutex<[String]>([])

    func error(_ message: String) {
        errors.withLock { $0.append(message) }
    }
}
