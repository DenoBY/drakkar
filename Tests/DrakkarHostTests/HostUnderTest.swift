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

/// The hosts ``HostConformanceTests`` runs against.
enum HostKind: String, CaseIterable, Sendable, CustomStringConvertible {
    /// The engine in this process over a transport in memory, as the app runs this Mac's host.
    case inProcess

    var description: String { rawValue }

    func start() -> any HostUnderTest {
        switch self {
        case .inProcess: InProcessHost()
        }
    }

    /// Starts the host with its programs run by `processes`, where the host runs in this process; a host of its own
    /// runs its own.
    func start(processes: any ProcessRunner) -> any HostUnderTest {
        switch self {
        case .inProcess: InProcessHost(platform: InProcessHost.platform(processes: processes))
        }
    }
}

/// The engine on this system's platform, reached in memory.
struct InProcessHost: HostUnderTest {
    let engine: HostEngine

    init(
        platform: any HostPlatform = Self.systemPlatform,
        storage: HostStorage = .inMemory,
        claude: ClaudeFolders = Self.noClaude,
        agents: AgentRegistry = AgentRegistry([])
    ) {
        engine = HostEngine(
            identity: HostEngine.Identity(hostId: HostID(rawValue: UUID().uuidString), build: "test-build"),
            platform: platform,
            storage: storage,
            claude: claude,
            agents: agents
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
            DarwinPlatform(processes: processes, trash: { _ in throw CocoaError(.featureUnsupported) }, shell: "/bin/sh")
        #else
            RecordingPlatform(processes: processes)
        #endif
    }
}

/// A platform that keeps what the engine logs; its programs run as the tests run them.
final class RecordingPlatform: HostPlatform {
    let system = HostSystem(os: "linux", arch: "aarch64")
    let processes: any ProcessRunner
    let watcher: any FolderWatcher = PollingWatcher()
    /// Runs setup and teardown without the user's login files.
    let shell = "/bin/sh"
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
