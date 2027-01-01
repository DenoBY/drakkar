import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Synchronization
import Testing

@testable import DrakkarState

@MainActor
@Suite(.hangGuard)
struct ServerTerminalCloseTests {
    private nonisolated final class Lines: LogBackend {
        let failures = Mutex<[String]>([])

        func accepts(_ level: LogLevel, in category: LogCategory) -> Bool { level == .error }

        func write(_ record: LogRecord) {
            failures.withLock { $0.append("\(record.message) \(record.detail ?? "")") }
        }
    }

    @Test("A close whose answer was lost goes again after the next handshake, and ends the session once")
    func closesOnceAcrossADrop() async throws {
        let server = PlaceStoresTests.Server(workspaces: [])
        let calls = HostCallLog()
        let cut = CallCut()
        let lines = Lines()
        let session = TerminalSessionID(rawValue: "s-1")
        let closes = { calls.sent.filter { $0.method == RPCMethod.terminalClose.name }.count }
        let connect = {
            try await server.client.connect(over: cut.wrap(calls.wrap(await server.host.connect())))
        }
        _ = try await connect()
        cut.arm(after: RPCMethod.terminalClose.name)
        PanePrograms.close(session, on: server.client, log: DrakkarLog(.terminal, backend: lines))
        #expect(await eventually { server.terminals.closed.withLock { $0 } == [session] })
        #expect(await eventually { await server.client.state == .disconnected })
        await server.client.abandonPending()
        #expect(await eventually { lines.failures.withLock { $0.count } == 1 })

        cut.heal()
        _ = try await connect()
        #expect(await eventually { closes() == 2 })
        await server.client.disconnect()
        _ = try await connect()
        _ = try await server.client.call(.terminalList, Empty())
        #expect(closes() == 2)
        #expect(server.terminals.closed.withLock { $0 } == [session])
        #expect(lines.failures.withLock { $0.count } == 1)
        await server.client.disconnect()
    }
}
