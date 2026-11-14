import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarState

@Suite("This Mac's host knows the workspace of each pane's agent")
@MainActor
struct AgentPlacementsTests {
    @Test("A shell pane is placed in its tab's workspace when it starts and forgotten when its tab closes")
    func shellPane() async throws {
        let harness = Harness()
        let project = await harness.open()
        let engine = try #require(harness.hooks.engine.withLock { $0 })
        let tab = project.addTab(in: project.main.path, kind: .shell, start: nil)
        let pane = try #require(tab.orderedPanes.first)
        let main = AgentWorkspace(
            project: project.project.root.path(percentEncoded: false),
            folder: project.main.path.path(percentEncoded: false),
            projectName: project.project.name
        )
        #expect(await eventually { engine.workspace(ofAgent: pane.agentID) == main })
        project.removeTab(tab)
        #expect(await eventually { engine.workspace(ofAgent: pane.agentID) == nil })
    }

    @Test("The host follows the turn of a pane's agent from its start, and takes its exit and its retirement")
    func toldTurn() async throws {
        let harness = Harness(repository: FakeRepository(workspaces: ["ws-1"]))
        let project = await harness.open()
        let engine = try #require(harness.hooks.engine.withLock { $0 })
        let tab = project.newClaudeTab(session: "77777777-7777-4777-8777-777777777777")
        let pane = try #require(tab.orderedPanes.first)
        #expect(await eventually { await engine.turn(ofAgent: pane.agentID)?.isStarting == true })
        #expect(await eventually { pane.command != nil })
        project.paneExited(pane, code: 3)
        #expect(await eventually { await engine.turn(ofAgent: pane.agentID)?.ownStatus == .exited(code: 3) })
        let child = project.workspaces[0]
        project.open(child)
        let other = try #require(project.tab(for: child)?.orderedPanes.first { $0.kind.isAgent })
        #expect(await eventually { await engine.turn(ofAgent: other.agentID)?.isStarting == true })
        project.retireTabs(at: [PathKey.normalized(child.path)], mergedInto: nil, batch: UUID())
        #expect(await eventually { await engine.turn(ofAgent: other.agentID)?.isRetired == true })
    }

    @Test("Scratch's agent is placed in no workspace")
    func scratch() async throws {
        let harness = Harness()
        _ = await harness.open()
        let engine = try #require(harness.hooks.engine.withLock { $0 })
        let agentID = try #require(await harness.scratchAgent())
        let pane = try #require(harness.store.scratch.pane)
        #expect(harness.store.agentPlacement(of: pane) == AgentPlacement(agentID: agentID, workspace: nil))
        #expect(engine.workspace(ofAgent: agentID) == nil)
    }
}

/// Terminals of a server: every open is a session, answered once ``release()`` lets it go.
private final class HeldSessions: HostTerminals, Sendable {
    let opened = Mutex(0)
    let closed = Mutex<[TerminalSessionID]>([])
    private let gate = AsyncStream<Void>.makeStream()

    func release() {
        gate.continuation.finish()
    }

    func open(_ params: TerminalOpenParams) async throws(HostError) -> TerminalLaunch {
        opened.withLock { $0 += 1 }
        for await _ in gate.stream {}
        return .session(TerminalSessionID(rawValue: "s-1"))
    }

    func attach(_ params: TerminalAttachParams, input: InboundStream) async throws(HostError) -> any TerminalFeed {
        throw .notFound
    }

    func resize(_ params: TerminalResizeParams) async throws(HostError) {}

    func close(_ session: TerminalSessionID) async throws(HostError) {
        closed.withLock { $0.append(session) }
    }

    func list() async -> [TerminalSessionInfo] { [] }

    func signal(_ params: TerminalSignalParams) async throws(HostError) {}

    func foreground(of session: TerminalSessionID) async throws(HostError) -> TerminalForeground {
        throw .notFound
    }

    func paste(_ bytes: [UInt8], named name: String, into session: TerminalSessionID) async throws(HostError)
        -> String
    {
        throw .notFound
    }
}

@Suite("A session an agent's start made that no pane takes")
@MainActor
struct DiscardedSessionTests {
    @Test("The pane closed while its agent started: the session its start made is ended")
    func paneClosed() async throws {
        let terminals = HeldSessions()
        let harness = Harness(repository: FakeRepository(workspaces: ["ws-1"]), terminals: terminals)
        let project = await harness.open()
        project.open(project.workspaces[0])
        let tab = try #require(project.tab(for: project.workspaces[0]))
        #expect(await eventually { terminals.opened.withLock { $0 } == 1 })
        project.removeTab(tab)
        terminals.release()
        #expect(await eventually { terminals.closed.withLock { $0 } == [TerminalSessionID(rawValue: "s-1")] })
    }
}
