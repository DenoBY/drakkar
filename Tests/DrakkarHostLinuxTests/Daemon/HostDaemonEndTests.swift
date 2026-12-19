import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost
@testable import DrakkarHostLinux

#if canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

@Suite("The daemon's end", .hangGuard)
struct HostDaemonEndTests {
    @Test("The end on SIGTERM ends the process once the gateway's servers are gone, their children too")
    func signalEndLeavesNoServerOfTheGateway() async throws {
        let temp = try TempFolder()
        let server = try RecordedServer(in: temp.url, keepsAChild: true)
        let store = ConnectionStore(folder: nil, log: DrakkarLog.silent)
        try await store.put(server.connection)
        let platform = LinuxPlatform(logFile: nil, process: "test")
        let engine = HostEngine(
            role: .server,
            identity: HostEngine.Identity(hostId: HostID(rawValue: UUID().uuidString), build: "test-build"),
            platform: platform,
            storage: .inMemory,
            adapters: HostAgentAdapters([ClaudeHostAdapter(folders: ClaudeFolders(root: temp.url))]),
            home: temp.url,
            connections: ServerConnectionsBook(
                store: store,
                machineFolder: nil,
                processes: platform.processes,
                log: DrakkarLog.silent
            ),
            connectionReplica: store
        )
        let (ends, end) = AsyncStream.makeStream(of: (status: Int32, serverGone: Bool).self)
        let daemon = HostDaemon(
            folder: HostFolder(home: temp.url.path(percentEncoded: false)),
            run: try temp.folder("run").path(percentEncoded: false),
            log: DrakkarLog.silent
        ) { status in
            let gone = server.pid.map { kill($0, 0) == -1 && errno == ESRCH }
            end.yield((status, gone == true))
        }
        await daemon.serve(DaemonEngine(engine))
        let gateway = try #require(engine.connections?.gateway as? ServerConnectionGateway)
        let answer = await gateway.call(RecordedServer.name, tool: "echo", arguments: [:], for: .agent(.scratch))
        #expect(answer.text == "done")
        let pid = try #require(server.pid)
        let child = try #require(server.childPid)
        #expect(kill(pid, 0) == 0)
        #expect(kill(child, 0) == 0)

        await daemon.terminate()
        var ended = ends.makeAsyncIterator()
        let first = await ended.next()
        #expect(first?.status == 0)
        #expect(first?.serverGone == true)
        // Not the daemon's child: once the stop of the server's group ended it, the system's init reaps it.
        #expect(await eventually { kill(child, 0) == -1 && errno == ESRCH })
    }
}
