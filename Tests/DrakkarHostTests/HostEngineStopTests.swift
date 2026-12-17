import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

@Suite("The engine's stop", .hangGuard)
struct HostEngineStopTests {
    @Test("The servers its gateway keeps are gone once it stopped, its work ended; a second stop waits for it")
    func stopEndsTheServersAndTheWork() async throws {
        let temp = try TempFolder()
        let server = try RecordedServer(in: temp.url)
        let store = ConnectionStore(folder: nil, log: DrakkarLog.silent)
        try await store.put(server.connection)
        let host = InProcessHost(connections: store)
        let gateway = try #require(await host.engine.connectionGateway())
        let answer = await gateway.call(RecordedServer.name, tool: "echo", arguments: [:], for: .agent(.scratch))
        #expect(answer.text == "done")
        let pid = try #require(server.pid)
        #expect(kill(pid, 0) == 0)

        async let first: Void = host.engine.stop()
        async let second: Void = host.engine.stop()
        _ = await (first, second)
        #expect(kill(pid, 0) == -1 && errno == ESRCH)
        #expect(await gateway.running.isEmpty)
        #expect(host.engine.background.isEmpty)

        try FileManager.default.removeItem(at: temp.url.appending(path: "srv.pid"))
        let late = await gateway.call(RecordedServer.name, tool: "echo", arguments: [:], for: .agent(.scratch))
        #expect(late.isError)
        #expect(server.pid == nil)
    }

    @Test("A server still starting when the engine stops is gone once it stopped")
    func stopEndsAServerInItsStart() async throws {
        let temp = try TempFolder()
        let server = try RecordedServer(in: temp.url, holdsInitialize: true)
        let store = ConnectionStore(folder: nil, log: DrakkarLog.silent)
        try await store.put(server.connection)
        let host = InProcessHost(connections: store)
        let gateway = try #require(await host.engine.connectionGateway())
        async let answer = gateway.call(RecordedServer.name, tool: "echo", arguments: [:], for: .agent(.scratch))
        try await server.initializeAsked()
        let pid = try #require(server.pid)

        await host.engine.stop()
        #expect(kill(pid, 0) == -1 && errno == ESRCH)
        #expect(await answer.isError)
        #expect(await gateway.running.isEmpty)
    }

    @Test("A stopped engine closes a new connection at once")
    func stoppedEngineTakesNoConnection() async {
        let host = InProcessHost()
        await host.engine.stop()
        let transport = await host.engine.connectInMemory()
        var received = 0
        for await _ in transport.incoming { received += 1 }
        #expect(received == 0)
    }
}
