import DrakkarCore
import DrakkarServices
import Foundation
import Synchronization
import Testing

@testable import DrakkarState

/// A hook server the test makes lose its port; each start after that listens on a new one.
final class LosingHookServer: HookServer, Sendable {
    let events = AsyncStream<HookEvent> { _ in }
    let outages: AsyncStream<Void>
    private let outageSink: AsyncStream<Void>.Continuation
    /// Ports handed out by `start()`, in order.
    let ports = Mutex<[Int]>([])
    /// False makes the next starts fail.
    let canListen = Mutex(true)
    private let current = Mutex<Int?>(nil)

    init() {
        (outages, outageSink) = AsyncStream.makeStream(of: Void.self)
    }

    func start() async throws(HookServerError) -> HookEndpoint {
        guard canListen.withLock({ $0 }) else { throw .listenFailed(reason: "test") }
        let port = current.withLock { current in
            if let current { return current }
            let port = 5000 + ports.withLock { $0.count }
            current = port
            return port
        }
        ports.withLock { if $0.last != port { $0.append(port) } }
        return HookEndpoint(url: URL(string: "http://127.0.0.1:\(port)/hook") ?? URL(filePath: "/"), token: "t")
    }

    /// Loses the port, as the real server does when it cannot bind it again.
    func losePort() {
        current.withLock { $0 = nil }
        outageSink.yield()
    }

    func stop() async {}
    func provideSessionContext(_ provider: @escaping SessionContextProvider) async {}
    func provideMCPTools(_ handler: any MCPToolHandler) async {}
    func provideStatusLine(_ provider: @escaping StatusLineProvider) async {}
    func provideFlowChecks(_ provider: @escaping FlowCheckProvider) async {}
}

/// The hook URLs the hook files were written for, in order.
final class WrittenHooks: Sendable {
    let urls = Mutex<[URL]>([])
}

@MainActor
@Suite("Hook server lost and back")
struct HookServerNoticeTests {
    let server = LosingHookServer()
    let written = WrittenHooks()

    private func harness() -> Harness {
        let written = written
        return Harness(
            hookServer: server,
            writeHookSettings: { endpoint in
                written.urls.withLock { $0.append(endpoint.url) }
                return HookFiles(settings: URL(filePath: "/hooks.json"))
            }
        )
    }

    @Test("A lost port shows the notice in a window; Restart listening writes the hooks for a new port")
    func restartWithoutAgents() async throws {
        let harness = harness()
        let project = await harness.open()
        let window = try #require(harness.store.window(of: project))
        #expect(await eventually { written.urls.withLock { $0.count } == 1 })
        server.losePort()
        #expect(await eventually { harness.store.hookNotice?.kind == .lost })
        #expect(harness.store.hookNotice(in: window)?.kind == .lost)

        await harness.store.restartListening()
        #expect(server.ports.withLock { $0 } == [5000, 5001])
        #expect(written.urls.withLock { $0.last?.port } == 5001)
        // No agent runs with the old address: nothing more to say.
        #expect(harness.store.hookNotice == nil)
    }

    @Test("Agents started before the restart get Listening again; ones started after it use the new port")
    func restartWithAgents() async throws {
        let harness = harness()
        let project = await harness.open()
        let tab = project.newTab(.claude)
        let pane = try #require(tab.agentPane)
        #expect(await eventually { pane.command != nil })
        server.losePort()
        #expect(await eventually { harness.store.hookNotice?.kind == .lost })

        await harness.store.restartListening()
        let notice = try #require(harness.store.hookNotice)
        #expect(notice.kind == .listeningAgain)
        harness.store.dismissHookNotice(id: notice.id)
        #expect(harness.store.hookNotice == nil)

        let later = try #require(project.newTab(.claude).agentPane)
        #expect(await eventually { later.command != nil })
        let environment = try #require(later.command?.environment)
        #expect(environment.values.contains { $0.contains("127.0.0.1:5001") })
    }

    @Test("A restart that cannot listen brings the lost notice back")
    func restartFails() async throws {
        let harness = harness()
        _ = await harness.open()
        #expect(await eventually { written.urls.withLock { $0.count } == 1 })
        server.losePort()
        #expect(await eventually { harness.store.hookNotice?.kind == .lost })
        server.canListen.withLock { $0 = false }
        await harness.store.restartListening()
        #expect(harness.store.hookNotice?.kind == .lost)
    }

    @Test("A notice raised with no window open goes to the first window")
    func noticeWithoutWindow() async throws {
        let harness = harness()
        await harness.store.start(launchDirectory: nil)
        server.losePort()
        #expect(await eventually { harness.store.hookNotice?.kind == .lost })
        #expect(harness.store.hookNotice?.windowID == nil)
        let project = await harness.store.open(harness.root)
        let window = try #require(harness.store.window(of: project))
        #expect(harness.store.hookNotice(in: window)?.kind == .lost)
    }
}
