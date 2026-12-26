import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@Suite("What agents did not take of a flow")
@MainActor
struct FlowRefusalsTests {
    private static let gate = FlowLine(
        FlowPlace(agent: .fake, kind: .hook, name: "gate"),
        text: #"{"hooks": {"Someday": []}}"#
    )
    private static let rule = FlowLine(
        FlowPlace(kind: .rule, name: "tone"),
        text: String(repeating: "Be brief. ", count: 30)
    )
    private static let project = URL(filePath: "/projects/app/")

    private static func store(_ lines: [FlowLine]) async -> FlowsStore {
        let flows = FlowsStore(
            store: FakeFlowStore([Flow(slug: Flow.firstSlug, name: "Default", lines: lines)]),
            plugins: nil,
            definitions: AgentDefinitions(AgentDefinitions.known.all + [FakeAgent()]),
            agents: [.claude, .fake]
        )
        await flows.start()
        return flows
    }

    @Test("A refused line says so in the tree with the agent's words, until it changes or the agent takes it")
    func refusal() async throws {
        let flows = await Self.store([Self.gate])
        flows.take([FlowRefusal(line: Self.gate.id, answer: "unknown event")], of: .fake, inProject: Self.project)
        #expect(flows.refusal(of: Self.gate.id, in: Flow.firstSlug) == "unknown event")
        let flow = try #require(flows.flows.first)
        let node = FlowsPageState(reservedNames: []).tree(of: flow, flows: flows).last?.rows.first
        #expect(node?.isRefused == true && node?.detail == "\(AgentKind.fake.displayName) refused it")

        flows.take([], of: .claude, inProject: Self.project)
        #expect(flows.refusal(of: Self.gate.id, in: Flow.firstSlug) != nil)
        flows.take([], of: .fake, inProject: Self.project)
        #expect(flows.refusal(of: Self.gate.id, in: Flow.firstSlug) == nil)

        flows.take([FlowRefusal(line: Self.gate.id, answer: "unknown event")], of: .fake, inProject: Self.project)
        var changed = Self.gate
        changed.text = #"{"hooks": {}}"#
        try await flows.saveLine(changed, in: Flow.firstSlug, approvedByUser: true)
        #expect(flows.refusal(of: Self.gate.id, in: Flow.firstSlug) == nil)
    }

    @Test("A refusal of all hooks that names none is told of the flow, until the agent starts with them")
    func wholeRefusal() async {
        let flows = await Self.store([Self.gate])
        flows.take([FlowRefusal(line: nil, answer: "no")], of: .fake, inProject: Self.project)
        #expect(flows.refusedHooks[Flow.firstSlug] == [.fake: "no"])
        flows.take([], of: .fake, inProject: Self.project)
        #expect(flows.refusedHooks[Flow.firstSlug]?[.fake] == nil)
    }

    @Test("Rules longer than an agent takes are told for that agent, by its own limit")
    func cutRules() async throws {
        let flows = await Self.store([Self.rule])
        let flow = try #require(flows.flows.first)
        let cuts = flows.cutRules(of: flow)
        #expect(cuts.map(\.agent) == [.fake] && cuts.first?.limit == FakeFlowDialect().rulesLimit)
        #expect((cuts.first?.omitted ?? 0) > 0)
    }
}
