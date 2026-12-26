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
    static let rule = FlowLine.rule("tests-first", "Tests first", "Write the test first.")
    /// The hooks an agent asks for, and the line they make.
    static let branchFile = FlowFileArguments(
        path: "claude/hooks/branch/hook.json",
        text: FlowLine.hookText(at: "UserPromptSubmit", "make lint"),
        name: "Branch",
        about: "Lints on each message"
    )
    static let branch: FlowLine = {
        var line = FlowLine.hook("branch", title: "Branch", at: "UserPromptSubmit", "make lint")
        line.about = "Lints on each message"
        return line
    }()

    private func opened(_ flows: [Flow]) async throws -> (Harness, HostEngine) {
        let harness = Harness(flowStore: FakeFlowStore(flows, tracksApprovals: true))
        _ = await harness.open()
        return (harness, try #require(harness.hooks.engine.withLock { $0 }))
    }

    /// Whether this Mac's host has no proposal waiting.
    private func noneWaiting(on harness: Harness) async -> Bool {
        (try? await HostFlows(client: harness.thisMac.client).proposals().isEmpty) == true
    }

    @Test("Hooks an agent of a host adds land in the flow waiting for Allow, with a notice")
    func lineWaitsForAllow() async throws {
        let (harness, engine) = try await opened([Flow(slug: "default", name: "Default", lines: [Self.rule])])
        let flows = harness.store.flows
        await engine.propose(.saveFile(flow: "default", file: Self.branchFile), by: .claude, agentID: nil)
        #expect(await eventually { flows.flow("default")?.line(Self.branch.id) == Self.branch })
        #expect(flows.isAwaitingApproval(Self.branch.id, in: "default"))
        #expect(await eventually { await noneWaiting(on: harness) })
        let notice = try #require(flows.requestNotices.first)
        #expect(notice.title == "Claude wants to add a hook · Branch")
    }

    @Test(
        "A change for an older Drakkar's format, a group turned on, a flow that is gone: refused, and taken all the same"
    )
    func refused() async throws {
        let flow = Flow(
            slug: "default",
            name: "Default",
            lines: [Self.rule],
            groups: [FlowGroup(id: "planning", name: "Planning", enabled: false)]
        )
        let (harness, engine) = try await opened([flow])
        await engine.propose(.outdated, by: .claude, agentID: nil)
        await engine.propose(
            .saveGroup(flow: "default", group: FlowGroup(id: "planning", name: "Planning", enabled: true)),
            by: .claude,
            agentID: nil
        )
        await engine.propose(.deleteFile(flow: "gone", path: Self.rule.id), by: .claude, agentID: nil)
        #expect(await eventually { await noneWaiting(on: harness) })
        #expect(harness.store.flows.flow("default") == flow)
        #expect(harness.store.flows.requests.isEmpty)
    }

    @Test("A change for an older Drakkar's format is refused with a reason that says to ask again")
    func outdated() async throws {
        let harness = Harness(flowStore: FakeFlowStore([Flow(slug: "default", name: "Default")]))
        _ = await harness.open()
        let author = FlowChangeAuthor(agent: .claude, agentID: nil, host: .thisMac)
        do throws(FlowProposalRefusal) {
            try await harness.store.flows.applyAgentChange(.outdated, by: author, scope: .everything)
            Issue.record("not refused")
        } catch {
            #expect(error.reason.contains("ask again"), "\(error.reason)")
        }
    }

    @Test("An agent of a project: its new flow becomes the project's own; Default, another flow and a shared one stay")
    func projectScope() async throws {
        let strict = Flow(slug: "strict", name: "Strict", lines: [Self.rule])
        let base = Flow(slug: "default", name: "Default", lines: [Self.rule])
        let harness = Harness(flowStore: FakeFlowStore([base, strict], tracksApprovals: true))
        let project = await harness.open()
        let engine = try #require(harness.hooks.engine.withLock { $0 })
        let flows = harness.store.flows
        let root = project.project.root
        let path = root.path(percentEncoded: false)
        _ = try await harness.thisMac.client.call(
            .agentPlace,
            AgentPlacement(agentID: "pane-p", workspace: AgentWorkspace(project: path, folder: path))
        )
        let propose = { (change: FlowProposalChange) in
            let proposal = await engine.propose(change, by: .claude, agentID: "pane-p")
            #expect(proposal.workspace?.project == path)
            #expect(await eventually { await noneWaiting(on: harness) })
        }

        await propose(.saveFile(flow: "default", file: Self.branchFile))
        await propose(.saveFile(flow: "strict", file: Self.branchFile))
        await propose(.renameFlow(flow: "strict", name: "Mine now"))
        #expect(flows.flow("default")?.lines == [Self.rule])
        #expect(flows.flow("strict") == strict)

        await propose(.createFlow(name: "Review"))
        let made = try #require(flows.flows.first { $0.name == "Review" })
        #expect(flows.assignedFlow(forProject: root) == made.slug)
        await propose(.createFlow(name: "Second"))
        #expect(!flows.flows.contains { $0.name == "Second" })
        await propose(.saveFile(flow: made.slug, file: Self.branchFile))
        #expect(flows.flow(made.slug)?.line(Self.branch.id) == Self.branch)
        #expect(flows.isAwaitingApproval(Self.branch.id, in: made.slug))

        // Another project has the flow too: the agent's change is refused.
        flows.setFlow(made.slug, forProject: root.deletingLastPathComponent().appending(path: "other"))
        await propose(.deleteFile(flow: made.slug, path: Self.branch.id))
        #expect(flows.flow(made.slug)?.line(Self.branch.id) == Self.branch)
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
