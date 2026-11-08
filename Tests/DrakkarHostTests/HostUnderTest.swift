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
    /// `drakkar-host proxy --stdio` of a Linux build, over its stdin and stdout as over ssh: in a Docker
    /// container on macOS, a child process on Linux.
    case linuxStdio

    var description: String { rawValue }

    /// The host of this kind.
    ///
    /// - Throws: Cancels the test, which is then skipped, when there is no Linux host here.
    func start() throws -> any HostUnderTest {
        switch self {
        case .inProcess: InProcessHost()
        case .linuxStdio: LinuxStdioHost(machine: try LinuxMachines.require()[0])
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

    init(platform: any HostPlatform = Self.systemPlatform) {
        engine = HostEngine(
            identity: HostEngine.Identity(hostId: HostID(rawValue: UUID().uuidString), build: "test-build"),
            platform: platform
        )
    }

    var identity: HostEngine.Identity { engine.identity }

    func connect() async -> any HostTransport {
        await engine.connectInMemory()
    }

    /// The platform the app gives the engine on this system.
    static var systemPlatform: any HostPlatform {
        #if canImport(DrakkarHostDarwin)
            DarwinPlatform()
        #else
            RecordingPlatform()
        #endif
    }
}

/// A platform that keeps what the engine logs.
final class RecordingPlatform: HostPlatform {
    let system = HostSystem(os: "linux", arch: "aarch64")
    private let lines = Lines()

    var log: any HostLog { lines }

    /// The errors logged so far.
    var errors: [String] { lines.errors.withLock { $0 } }
}

private final class Lines: HostLog {
    let errors = Mutex<[String]>([])

    func error(_ message: String) {
        errors.withLock { $0.append(message) }
    }
}
