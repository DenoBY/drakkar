import DrakkarHost
import DrakkarHostDarwin
import DrakkarModel
import DrakkarState
import Foundation

extension LocalHost {
    /// This Mac's host as the app builds it: the engine in this process on the macOS platform.
    static func inProcess() -> LocalHost {
        let identity = HostEngine.Identity(hostId: HostID(rawValue: UUID().uuidString), build: "test")
        let engine = HostEngine(identity: identity, platform: DarwinPlatform())
        return LocalHost(
            hostId: identity.hostId,
            build: identity.build,
            name: "Test Mac",
            connect: { await engine.connectInMemory() }
        )
    }
}
