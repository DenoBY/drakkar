import DrakkarHost
import DrakkarHostDarwin
import DrakkarModel
import DrakkarServices
import DrakkarState
import Foundation

extension LocalHost {
    /// This Mac's host as the app builds it: the engine in this process on the macOS platform.
    ///
    /// - Parameters:
    ///   - processes: What the engine starts its programs with, git among them.
    ///   - trash: Where its git moves what a conflict's choice removes; by default nothing goes.
    ///   - storage: Where it keeps the projects' data; by default only while the test runs.
    /// - Returns: The host, for an ``AppStore`` or a ``MachineStore``.
    static func inProcess(
        processes: any ProcessRunner = SystemProcessRunner(),
        trash: @escaping DarwinPlatform.Trash = { _ in throw CocoaError(.featureUnsupported) },
        storage: HostStorage = .inMemory
    ) -> LocalHost {
        let identity = HostEngine.Identity(hostId: HostID(rawValue: UUID().uuidString), build: "test")
        let engine = HostEngine(
            identity: identity,
            platform: DarwinPlatform(processes: processes, trash: trash),
            storage: storage,
            claude: ClaudeFolders(
                root: FileManager.default.temporaryDirectory.appending(path: "no-claude-\(UUID().uuidString)")
            ),
            agents: AgentAdapters.registry
        )
        return LocalHost(
            hostId: identity.hostId,
            build: identity.build,
            connect: { await engine.connectInMemory() }
        )
    }
}
