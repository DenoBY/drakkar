import DrakkarHost
import Synchronization

package struct CodexSocketDialer: CodexServerDialing {
    package init() {}

    package func connect(to path: String) async throws -> any CodexByteLink {
        CodexSocketLink(transport: try await SocketTransport.connect(to: path).0)
    }
}

private final class CodexSocketLink: CodexByteLink {
    private let transport: SocketTransport
    private let isClosed = Atomic(false)

    init(transport: SocketTransport) {
        self.transport = transport
    }

    deinit {
        close()
    }

    func write(_ bytes: [UInt8]) async throws { try await transport.send(bytes) }

    func read() async throws -> [UInt8]? {
        for await bytes in transport.incoming { return bytes }
        return nil
    }

    func close() {
        guard !isClosed.exchange(true, ordering: .acquiringAndReleasing) else { return }
        Task { [transport] in await transport.close() }
    }
}
