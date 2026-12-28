import DrakkarProtocol
import DrakkarTestSupport
import Testing

@testable import DrakkarHost

@Suite(.hangGuard)
struct UploadTests {
    private func ends() async -> (client: FrameConnection, call: HostCall) {
        let (near, far) = InMemoryTransport.pair()
        let client = FrameConnection(transport: near, role: .client, configuration: .inMemory)
        let host = FrameConnection(transport: far, role: .host, configuration: .inMemory)
        await client.start()
        await host.start()
        let device = HostEngine.Peer.device(HostEngine.DeviceID(rawValue: "one"))
        return (client, HostCall(method: "m", message: [], connection: host, origin: "", peer: device))
    }

    @Test(arguments: [0, 1])
    func uploadThatBringsNothingMoreIsGivenUp(after chunks: Int) async throws {
        let (client, call) = await ends()
        for index in 0..<chunks { try client.send(DataChunk(stream: 1, offset: UInt64(index), bytes: [1])) }
        await #expect(throws: HostError.refused(.uploadStalled)) {
            _ = try await call.upload(1, patience: .milliseconds(50))
        }
        #expect(await client.end == nil)
    }

    @Test func uploadThatCameIsWhole() async throws {
        let (client, call) = await ends()
        try client.send(DataChunk(stream: 1, offset: 0, bytes: [1, 2]))
        try client.send(DataChunk(stream: 1, offset: 2, flags: .end, bytes: [3]))
        #expect(try await call.upload(1, patience: .seconds(3600)) == [1, 2, 3])
    }
}
