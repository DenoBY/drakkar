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
    @Test("The end on SIGTERM ends the process only once the servers of the engine's gateway are gone")
    func signalEndLeavesNoServerOfTheGateway() async throws {
        let temp = try TempFolder()
        let server = try RecordedServer(in: temp.url)
        let store = ConnectionStore(folder: nil, log: DrakkarLog.silent)
        try await store.put(server.connection)
        let engine = HostEngine(
            identity: HostEngine.Identity(hostId: HostID(rawValue: UUID().uuidString), build: "test-build"),
            platform: LinuxPlatform(logFile: nil, process: "test"),
            storage: .inMemory,
            adapters: HostAgentAdapters([ClaudeHostAdapter(folders: ClaudeFolders(root: temp.url))]),
            home: temp.url,
            connections: store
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
        let gateway = try #require(await engine.connectionGateway())
        let answer = await gateway.call(RecordedServer.name, tool: "echo", arguments: [:], for: .agent(.scratch))
        #expect(answer.text == "done")
        let pid = try #require(server.pid)
        #expect(kill(pid, 0) == 0)

        await daemon.terminate()
        var ended = ends.makeAsyncIterator()
        let first = await ended.next()
        #expect(first?.status == 0)
        #expect(first?.serverGone == true)
    }
}
