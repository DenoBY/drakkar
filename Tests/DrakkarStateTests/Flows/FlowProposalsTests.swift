import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// The changes of the flows a host's agents ask for: the app takes each as a change of its own agent, so a line that
/// runs something waits for Allow, and refuses what the flow tools refuse an agent.
@Suite("Proposals of flow changes", .hangGuard)
@MainActor
struct FlowProposalsTests {
    static let rule = FlowLine(id: "tests-first", title: "Tests first", kind: .rule(text: "Write the test first."))
    static let branch = FlowLine(
        id: "branch",
        title: "Branch",
        kind: .messageCommand(FlowCommand(command: "make lint"))
    )

    private func opened(_ flows: [Flow]) async throws -> (Harness, HostEngine) {
        let harness = Harness(flowStore: FakeFlowStore(flows, tracksApprovals: true))
        _ = await harness.open()
        return (harness, try #require(harness.hooks.engine.withLock { $0 }))
    }

    /// Whether this Mac's host has no proposal waiting.
    private func noneWaiting(on harness: Harness) async -> Bool {
        (try? await HostFlows(client: harness.thisMac.client).proposals().isEmpty) == true
    }

    @Test("A command an agent of a host adds lands in the flow waiting for Allow, with a notice that offers it")
    func lineWaitsForAllow() async throws {
        let (harness, engine) = try await opened([Flow(slug: "default", name: "Default", lines: [Self.rule])])
        let flows = harness.store.flows
        await engine.propose(.saveLine(flow: "default", line: Self.branch), by: .claude, agentID: nil)
        #expect(await eventually { flows.flow("default")?.line("branch") == Self.branch })
        #expect(flows.isAwaitingApproval("branch", in: "default"))
        #expect(await eventually { await noneWaiting(on: harness) })
        let notice = harness.store.noticeCenter.firstNotice { content in
            if case .flow(let notices) = content { notices.contains { $0.line == "branch" } } else { false }
        }
        guard case .flow(let shown)? = notice?.content else {
            Issue.record("No notice of the change")
            return
        }
        #expect(shown.first?.allowing == Self.branch)
        #expect(shown.first?.title.contains("added a check") == true)
    }

    @Test("A plugin line, a set turned on and a flow that is gone are refused, and taken all the same")
    func refused() async throws {
        let flow = Flow(
            slug: "default",
            name: "Default",
            lines: [Self.rule],
            sets: [FlowSet(id: "planning", name: "Planning", enabled: false)]
        )
        let (harness, engine) = try await opened([flow])
        let plugin = FlowLine(id: "tools", title: "Tools", kind: .plugin(name: "tools"))
        await engine.propose(.saveLine(flow: "default", line: plugin), by: .claude, agentID: nil)
        await engine.propose(
            .saveSet(flow: "default", set: FlowSet(id: "planning", name: "Planning", enabled: true)),
            by: .claude,
            agentID: nil
        )
        await engine.propose(.deleteLine(flow: "gone", id: "tests-first"), by: .claude, agentID: nil)
        #expect(await eventually { await noneWaiting(on: harness) })
        #expect(harness.store.flows.flow("default") == flow)
    }

    @Test("A flow an agent of a host creates is made once")
    func flowMadeOnce() async throws {
        let (harness, engine) = try await opened([Flow(slug: "default", name: "Default", lines: [Self.rule])])
        await engine.propose(.createFlow(name: "Review"), by: .claude, agentID: nil)
        #expect(await eventually { harness.store.flows.flows.contains { $0.name == "Review" } })
        #expect(await eventually { await noneWaiting(on: harness) })
        #expect(harness.store.flows.flows.filter { $0.name == "Review" }.count == 1)
    }
}
