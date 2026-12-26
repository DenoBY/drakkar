import DrakkarHost

package struct CodexSocketDialer: CodexServerDialing {
    package init() {}

    package func connect(to path: String) async throws -> any CodexByteLink {
        CodexSocketLink(transport: try await SocketTransport.connect(to: path).0)
    }
}

private struct CodexSocketLink: CodexByteLink {
    let transport: SocketTransport

    func write(_ bytes: [UInt8]) async throws { try await transport.send(bytes) }

    func read() async throws -> [UInt8]? {
        for await bytes in transport.incoming { return bytes }
        return nil
    }

    func close() {
        Task { await transport.close() }
    }
}
