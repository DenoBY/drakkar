import DrakkarLink
import DrakkarProtocol

/// Whom the server trusts comes over ssh, never by a call, which any process of the user could make.
package enum ServerDevicesCommand: Sendable, Hashable {
    case trust(SigningPublicKey)
    case forget(SigningPublicKey)

    package static let name = "devices"

    package init?(arguments: [String]) {
        guard arguments.count == 2, let owner = SigningPublicKey(hex: arguments[1]) else { return nil }
        switch arguments[0] {
        case "--owner": self = .trust(owner)
        case "--forget": self = .forget(owner)
        default: return nil
        }
    }

    package func run(in files: ServerDeviceFiles) async throws(ServerDeviceFiles.Failure) -> ServerDeviceKeys? {
        switch self {
        case .trust(let owner):
            let keys = try await files.trust(owner)
            return ServerDeviceKeys(link: keys.link.hex, relay: keys.relay.hex)
        case .forget(let owner):
            try await files.forget(owner)
            return nil
        }
    }
}
