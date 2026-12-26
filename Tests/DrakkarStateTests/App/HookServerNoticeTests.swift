import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarState

/// A hook server the test makes lose its port; Restart listening takes a new port and token.
final class LosingHookServer: HookServer, Sendable {
    let events = AsyncStream<AgentEvent> { _ in }
    let outages: AsyncStream<Void>
    private let outageSink: AsyncStream<Void>.Continuation
    let unexpandedMCPHeaders: AsyncStream<AgentKind>
    private let unexpandedSink: AsyncStream<AgentKind>.Continuation
    /// Endpoints handed out, in order.
    let endpoints = Mutex<[HookEndpoint]>([])
    /// False makes the next starts fail.
    let canListen = Mutex(true)
    private let current = Mutex<HookEndpoint?>(nil)

    init() {
        (outages, outageSink) = AsyncStream.makeStream(of: Void.self)
        (unexpandedMCPHeaders, unexpandedSink) = AsyncStream.makeStream(of: AgentKind.self)
    }

    func start() async throws(HookServerError) -> HookEndpoint {
        guard canListen.withLock({ $0 }) else { throw .listenFailed(reason: "test") }
        return current.withLock { current in
            if let current { return current }
            let number = endpoints.withLock { $0.count }
            let endpoint = HookEndpoint(
                url: URL(string: "http://127.0.0.1:\(5000 + number)/hook") ?? URL(filePath: "/"),
                token: "token-\(number)"
            )
            endpoints.withLock { $0.append(endpoint) }
            current = endpoint
            return endpoint
        }
    }

    func listenAgain() async throws(HookServerError) -> HookEndpoint {
        current.withLock { $0 = nil }
        return try await start()
    }

    /// Loses the port, as the real server does when it cannot bind it again.
    func losePort() {
        current.withLock { $0 = nil }
        outageSink.yield()
    }

    /// Takes an MCP request whose token Claude Code did not fill in, as the real server does.
    func receiveUnexpandedMCPHeaders() {
        unexpandedSink.yield(.claude)
    }

    func stop() async {}
    func provideMCPTools(_ handler: any MCPToolHandler) async {}
}

/// The hook URLs the hook files were written for, in order.
final class WrittenHooks: Sendable {
    let urls = Mutex<[URL]>([])
}

@MainActor
@Suite("Hook server lost and back", .hangGuard)
struct HookServerNoticeTests {
    let server = LosingHookServer()
    let written = WrittenHooks()

    private func harness(agent: AgentUnderTest = .claude) -> Harness {
        let written = written
        return Harness(
            agent: agent,
            hookServer: server,
            writeHookSettings: { endpoint in
                written.urls.withLock { $0.append(endpoint.url) }
                return ClaudeLaunchFiles(settings: URL(filePath: "/hooks.json"))
            }
        )
    }

    /// The hook URL a started claude got.
    private func hookURL(of pane: PaneModel) -> String? {
        pane.command?.environment[DrakkarEnvironment.hookURL]
    }

    #if DEBUG
        private func harness(
            writingClaude: @escaping @Sendable (HookEndpoint) throws -> ClaudeLaunchFiles,
            writingFake: @escaping @Sendable (HookEndpoint) throws -> Void
        ) -> Harness {
            Harness(
                agent: .fake,
                hookServer: server,
                writeHookSettings: writingClaude,
                writeFakeHooks: writingFake
            )
        }

        private func start(_ kind: AgentKind, in project: ProjectStore) async throws -> PaneModel {
            let pane = try #require(project.tabState.newTab(kind).agentPane)
            #expect(await eventually { pane.command != nil || pane.launch.unlaunched != nil })
            return pane
        }

        @Test("An agent whose files cannot be written does not start; the others start and report")
        func oneAgentsFilesNotWritten() async throws {
            let harness = harness(
                writingClaude: { _ in ClaudeLaunchFiles(settings: URL(filePath: "/hooks.json")) },
                writingFake: { _ in throw CocoaError(.fileWriteNoPermission) }
            )
            let project = await harness.open()
            let claude = try await start(.claude, in: project)
            #expect(hookURL(of: claude) == "http://127.0.0.1:5000/hook")
            let fake = try await start(.fake, in: project)
            #expect(fake.command == nil && fake.launch.unlaunched != nil)
        }

        @Test("Files not written for a new proxy leave the agent its earlier start; not written for a new port, none")
        func oneAgentsFilesNotWrittenAgain() async throws {
            let writes = Mutex(0)
            let harness = harness(
                writingClaude: { _ in
                    let count = writes.withLock {
                        $0 += 1; return $0
                    }
                    guard count == 1 else { throw CocoaError(.fileWriteNoPermission) }
                    return ClaudeLaunchFiles(settings: URL(filePath: "/hooks.json"))
                },
                writingFake: { _ in }
            )
            let project = await harness.open()
            _ = await harness.store.hookListening.launcher?.value
            harness.store.hookListening.writeAgentFilesAgain()
            #expect(hookURL(of: try await start(.claude, in: project)) == "http://127.0.0.1:5000/hook")

            await harness.store.hookListening.restartListening()
            #expect(hookURL(of: try await start(.fake, in: project)) == "http://127.0.0.1:5001/hook")
            let claude = try await start(.claude, in: project)
            #expect(claude.command == nil && claude.launch.unlaunched != nil)
        }
    #endif

    /// Opens the project, loses the port and waits for the notice.
    private func lost(_ harness: Harness) async -> ProjectStore {
        let project = await harness.open()
        #expect(await eventually { written.urls.withLock { $0.count } == 1 })
        server.losePort()
        #expect(await eventually { harness.store.hookNotice?.kind == .lost(agent: .claude) })
        return project
    }

    @Test("A lost port shows the notice; Restart listening writes the hooks for a new port and token")
    func restartWithoutAgents() async throws {
        let harness = harness()
        let project = await lost(harness)
        let window = try #require(harness.store.appWindows.window(of: project))
        #expect(harness.store.hookNotice(in: window)?.kind == .lost(agent: .claude))

        await harness.store.hookListening.restartListening()
        let endpoints = server.endpoints.withLock { $0 }
        #expect(endpoints.map(\.url.port) == [5000, 5001])
        #expect(endpoints[0].token != endpoints[1].token)
        #expect(written.urls.withLock { $0.last?.port } == 5001)
        // No agent runs with the old address: nothing more to say.
        #expect(harness.store.hookNotice == nil)
    }

    @Test(
        "Agents started before the restart get Listening again; ones started after it use the new port",
        arguments: AgentUnderTest.all
    )
    func restartWithAgents(agent: AgentUnderTest) async throws {
        let harness = harness(agent: agent)
        let project = await harness.open()
        let pane = try #require(project.tabState.newTab(agent.kind).agentPane)
        #expect(await eventually { pane.command != nil })
        server.losePort()
        #expect(await eventually { harness.store.hookNotice?.kind == .lost(agent: agent.kind) })

        await harness.store.hookListening.restartListening()
        let notice = try #require(harness.store.hookNotice)
        #expect(notice.kind == .listeningAgain)
        harness.store.dismissHookNotice(id: notice.id)

        let later = try #require(project.tabState.newTab(agent.kind).agentPane)
        #expect(await eventually { later.command != nil })
        #expect(hookURL(of: later) == "http://127.0.0.1:5001/hook")
        #expect(harness.store.hookNotice == nil)
    }

    @Test("A restart during the start of a claude starts it with the new port")
    func restartDuringStart() async throws {
        let harness = harness()
        let project = await lost(harness)
        let (entered, enteredSink) = AsyncStream.makeStream(of: Void.self)
        let (release, releaseSink) = AsyncStream.makeStream(of: Void.self)
        harness.locator.pause.withLock {
            $0 = {
                enteredSink.yield()
                for await _ in release { return }
            }
        }
        let pane = try #require(project.tabState.newTab(.claude).agentPane)
        var waiting = entered.makeAsyncIterator()
        await waiting.next()
        await harness.store.hookListening.restartListening()
        harness.locator.pause.withLock { $0 = nil }
        releaseSink.yield()
        #expect(await eventually { pane.command != nil })
        #expect(hookURL(of: pane) == "http://127.0.0.1:5001/hook")
    }

    @Test("A restart that cannot listen brings the lost notice back; claude still starts, as before")
    func restartFails() async throws {
        let harness = harness()
        let project = await lost(harness)
        server.canListen.withLock { $0 = false }
        await harness.store.hookListening.restartListening()
        #expect(harness.store.hookNotice?.kind == .lost(agent: .claude))
        let pane = try #require(project.tabState.newTab(.claude).agentPane)
        #expect(await eventually { pane.command != nil })
        #expect(hookURL(of: pane) == "http://127.0.0.1:5000/hook")
    }

    @Test("The lost notice closed with × comes back when a claude starts while the server is down")
    func reminderOnNewClaude() async throws {
        let harness = harness()
        let project = await lost(harness)
        let notice = try #require(harness.store.hookNotice)
        harness.store.dismissHookNotice(id: notice.id)
        #expect(harness.store.hookNotice == nil)
        _ = project.tabState.newTab(.claude)
        #expect(await eventually { harness.store.hookNotice?.kind == .lost(agent: .claude) })

        await harness.store.hookListening.restartListening()
        if let again = harness.store.hookNotice { harness.store.dismissHookNotice(id: again.id) }
        let pane = try #require(project.tabState.newTab(.claude).agentPane)
        #expect(await eventually { pane.command != nil })
        #expect(harness.store.hookNotice == nil)
    }

    @Test("Unexpanded MCP headers show one notice a launch, without a version when claude tells none")
    func toolsUnreachableOnce() async throws {
        let harness = harness()
        let project = await harness.open()
        server.receiveUnexpandedMCPHeaders()
        #expect(await eventually { harness.store.hookNotice != nil })
        let notice = try #require(harness.store.hookNotice)
        #expect(notice.kind == .toolsUnreachable(agent: .claude, version: nil))
        let window = try #require(harness.store.appWindows.window(of: project))
        #expect(harness.store.hookNotice(in: window)?.id == notice.id)

        harness.store.dismissHookNotice(id: notice.id)
        await harness.store.hookListening.toolsUnreachable(agent: .claude)
        #expect(harness.store.hookNotice == nil)
    }

    @Test("Unexpanded MCP headers do not cover the lost notice, and a lost port replaces theirs")
    func toolsUnreachableAndLost() async throws {
        let harness = harness()
        _ = await lost(harness)
        await harness.store.hookListening.toolsUnreachable(agent: .claude)
        #expect(harness.store.hookNotice?.kind == .lost(agent: .claude))

        let other = LosingHookServer()
        let second = Harness(hookServer: other)
        _ = await second.open()
        other.receiveUnexpandedMCPHeaders()
        #expect(await eventually { second.store.hookNotice?.kind == .toolsUnreachable(agent: .claude, version: nil) })
        other.losePort()
        #expect(await eventually { second.store.hookNotice?.kind == .lost(agent: .claude) })
    }

    @Test("A loss with no window open waits in the history, and stays an unsolved problem once a window opens")
    func noticeWithoutWindow() async throws {
        let harness = harness()
        await harness.store.start(launchDirectory: nil)
        server.losePort()
        #expect(await eventually { harness.store.noticeCenter.problems == [.hookServerLost(agent: .claude)] })
        #expect(harness.store.hookNotice == nil)
        #expect(harness.store.noticeCenter.history.map(\.content) == [.hookServer(.lost(agent: .claude))])
        #expect(harness.store.noticeCenter.missedCount == 1)
        _ = await harness.store.open(harness.root)
        #expect(harness.store.noticeCenter.problems == [.hookServerLost(agent: .claude)])
    }

    @Test("Files written again for a new proxy leave a lost server as it is, and Restart listening its notices")
    func filesWrittenAgainWhileLost() async throws {
        let harness = harness()
        _ = await lost(harness)
        harness.store.hookListening.writeAgentFilesAgain()
        _ = await harness.store.hookListening.launcher?.value
        #expect(server.endpoints.withLock { $0.count } == 1)
        #expect(written.urls.withLock { $0.map(\.port) } == [5000, 5000])
        #expect(harness.store.hookListening.isHookServerDown)

        // A restart that cannot listen, the files written again while it waits, still brings the lost notice back.
        server.canListen.withLock { $0 = false }
        let gate = Latch()
        let before = harness.store.hookListening.launcher
        harness.store.hookListening.launcher = Task {
            await gate.wait()
            return await before?.value
        }
        let restart = Task { await harness.store.hookListening.restartListening() }
        #expect(await eventually { harness.store.hookNotice == nil })
        harness.store.hookListening.writeAgentFilesAgain()
        gate.open()
        await restart.value
        #expect(harness.store.hookNotice?.kind == .lost(agent: .claude))
    }
}
