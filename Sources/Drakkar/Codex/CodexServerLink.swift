import DrakkarHost
import DrakkarServices

extension UnixSocketLink: CodexByteLink {}

extension UnixSocketDialer: CodexServerDialing {
    package func connect(to path: String) async throws -> any CodexByteLink { try await link(to: path) }
}
