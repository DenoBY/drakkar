import DrakkarHost
import DrakkarModel
import DrakkarTestSupport
import Testing

@testable import DrakkarHostLinux

@Suite(.hangGuard)
struct CodexSocketDialerTests {
    @Test func aConnectionThatCameTooLateIsClosed() async throws {
        let folder = try TempFolder()
        let path = folder.url.path + "/codex.sock"
        let server = try await UnixSocketServer.listen(at: path)
        let caller = Task {
            await TimeLimit.run(within: .seconds(600)) {
                let link = try? await CodexSocketDialer().connect(to: path)
                try? await Task.sleep(for: .seconds(600))
                return link
            }
        }
        var connections = server.connections.makeAsyncIterator()
        let accepted = try #require(await connections.next())

        caller.cancel()
        let given = await caller.value
        #expect(given == nil)
        for await _ in accepted.incoming {}
        await server.close()
    }

    @Test func aClosedConnectionEndsAfterItsLastBytes() async throws {
        let folder = try TempFolder()
        let path = folder.url.path + "/codex.sock"
        let server = try await UnixSocketServer.listen(at: path)
        let link = try await CodexSocketDialer().connect(to: path)
        var connections = server.connections.makeAsyncIterator()
        let accepted = try #require(await connections.next())

        try await accepted.send([1])
        #expect(try await link.read() == [1])
        try await link.write([2, 3])
        link.close()
        link.close()
        var heard: [UInt8] = []
        for await bytes in accepted.incoming { heard += bytes }
        #expect(heard == [2, 3])
        await server.close()
    }
}
