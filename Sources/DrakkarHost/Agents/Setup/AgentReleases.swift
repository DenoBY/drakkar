import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Where the releases of an agent are published, as its own installer finds them.
package protocol AgentReleases: Sendable {
    /// The agent's program inside the folder of a version, such as `bin/codex`.
    var program: String { get }

    /// The machine's name in the releases, `nil` for a CPU without builds.
    ///
    /// - Parameters:
    ///   - arch: The CPU as Linux names it: `aarch64` or `x86_64`.
    ///   - musl: Whether the machine's C library is musl, as on Alpine.
    func linuxPlatform(arch: String, musl: Bool) -> String?

    func latest(_ fetch: AgentReleaseFetch) async throws(AgentSetupFailure) -> AgentVersion

    func download(of version: AgentVersion, for platform: String, _ fetch: AgentReleaseFetch)
        async throws(AgentSetupFailure) -> AgentDownload
}

/// Reads a small file of a release server at an address, on failure in curl's words.
package typealias AgentReleaseFetch = @Sendable (_ url: String) async throws(AgentSetupFailure) -> Data

package struct AgentDownload: Sendable, Hashable {
    package enum Checksum: Sendable, Hashable {
        case sha256(String)
        case sha512(String)

        var hex: String {
            switch self {
            case .sha256(let hex), .sha512(let hex): hex.lowercased()
            }
        }

        /// The program of coreutils and busybox that tells it.
        var program: String {
            switch self {
            case .sha256: "sha256sum"
            case .sha512: "sha512sum"
            }
        }
    }

    package enum Content: Sendable, Hashable {
        case program
        /// A `.tar.gz` with the version's folder `depth` folders down.
        case archive(depth: Int)
    }

    package var url: String
    package var size: Int?
    package var checksum: Checksum
    package var content: Content
}
