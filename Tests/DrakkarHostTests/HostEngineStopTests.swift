import DrakkarLocalFiles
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
#if canImport(DrakkarHostLinux)
    import DrakkarHostLinux
#endif

@Suite("The engine's stop", .hangGuard)
struct HostEngineStopTests {
    @Test("The servers its gateway keeps are gone once it stopped, its work ended; a second stop waits for it")
    func stopEndsTheServersAndTheWork() async throws {
        let temp = try TempFolder()
        let server = try RecordedServer(in: temp.url)
        let store = ConnectionStore(folder: nil, log: DrakkarLog.silent)
        try await store.put(server.connection)
        let host = InProcessHost(role: .server, connections: store)
        let gateway = try #require(host.engine.connectionsBook?.gateway as? MachineConnectionGateway)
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

    @Test("An engine that goes without a stop ends its work that follows a stream, such as its folder watches")
    func goneEngineFollowsNothing() async throws {
        let temp = try TempFolder()
        let store = ConnectionStore(folder: temp.url, log: DrakkarLog.silent)
        var host: InProcessHost? = InProcessHost(role: .server, connections: store)
        let background = try #require(host?.engine.background)
        #expect(!background.isEmpty)
        host = nil
        #expect(await eventually { background.isEmpty })
    }

    @Test("A server still starting when the engine stops is gone once it stopped")
    func stopEndsAServerInItsStart() async throws {
        let temp = try TempFolder()
        let server = try RecordedServer(in: temp.url, holdsInitialize: true)
        let store = ConnectionStore(folder: nil, log: DrakkarLog.silent)
        try await store.put(server.connection)
        let host = InProcessHost(role: .server, connections: store)
        let gateway = try #require(host.engine.connectionsBook?.gateway as? MachineConnectionGateway)
        async let answer = gateway.call(RecordedServer.name, tool: "echo", arguments: [:], for: .agent(.scratch))
        try await server.initializeAsked()
        let pid = try #require(server.pid)

        await host.engine.stop()
        #expect(kill(pid, 0) == -1 && errno == ESRCH)
        #expect(await answer.isError)
        #expect(await gateway.running.isEmpty)
    }

    @Test("A setup or teardown running when the engine stops is gone once it stopped; one after it does not start")
    func stopEndsTheScripts() async throws {
        let temp = try TempFolder()
        let host = InProcessHost(platform: InProcessHost.platform(processes: Self.machineProcesses))
        let maker = await host.engine.maker
        let running = TrashedWorktree.Teardown(
            command: "sleep 600 & echo \"$$ $!\" > pids.new && mv pids.new pids; wait",
            environment: [:],
            approvedFiles: nil,
            workspace: "w"
        )
        let run = Task { await maker.runReadied(running, in: temp.url, limit: nil) }
        let pids = try #require(
            await eventuallyRead {
                try? String(contentsOf: temp.url.appending(path: "pids"), encoding: .utf8)
                    .split(separator: " ")
                    .compactMap { pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            }
        )
        let (shell, child) = (try #require(pids.first), try #require(pids.last))

        await host.engine.stop()
        #expect(kill(shell, 0) == -1 && errno == ESRCH)
        guard case .cancelled = await run.value.outcome else {
            Issue.record("The run was not stopped")
            return
        }
        #expect(await eventually { kill(child, 0) == -1 && errno == ESRCH })

        let late = TrashedWorktree.Teardown(command: "touch late", environment: [:], approvedFiles: nil, workspace: "w")
        let ran = await maker.runReadied(late, in: temp.url, limit: nil)
        #expect(!FileManager.default.fileExists(atPath: temp.url.appending(path: "late").path))
        guard case .cancelled = ran.outcome else {
            Issue.record("A run after the stop started")
            return
        }
    }

    /// The runner of this machine's host where the tests have it: on Linux the daemon's own, which ends a group that
    /// outlives SIGTERM with SIGKILL; the tests' runner sends SIGTERM alone.
    private static var machineProcesses: any ProcessRunner {
        #if canImport(DrakkarHostLinux)
            SpawnRunner()
        #else
            TestProcesses()
        #endif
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
