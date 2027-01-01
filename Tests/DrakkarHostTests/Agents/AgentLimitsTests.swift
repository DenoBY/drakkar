import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

@Suite(.hangGuard)
struct AgentLimitsTests {
    private static let session = "11111111-1111-4111-8111-111111111111"
    private static let reset = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 + 3600).rounded())

    private static func usage(_ percent: Int) -> AgentUsage {
        AgentUsage(sessionID: session, fiveHour: AgentUsage.Limit(percent: percent, resetsAt: reset))
    }

    private static func device(of host: InProcessHost) async throws -> HostClient {
        let client = HostClient(
            identity: HostClient.Identity(
                build: host.identity.build,
                client: ClientInfo(kind: .ios, id: "device", name: "Device"),
                requiresExactBuild: false
            )
        )
        let peer = HostEngine.Peer.device(HostEngine.DeviceID(rawValue: "one"))
        let handshake = try await client.connect(over: await host.engine.connectInMemory(as: peer))
        #expect(handshake.capabilities.contains(.limits))
        return client
    }

    private static func snapshot(_ delivery: EventDelivery?) throws -> [AgentLimits] {
        guard case .snapshot(_, let snapshots)? = delivery else { return [] }
        return AgentLimits.list(from: try #require(snapshots.first?.payload))
    }

    @Test(arguments: [HostEngine.Role.userMac, .server])
    func deviceThatCameAfterTheAgentsEndedIsToldTheirLimits(role: HostEngine.Role) async throws {
        let codexQueue = try CodexQueue(inbox: FakeInbox(), panes: [:])
        let host = InProcessHost(role: role, agent: .codex(queue: codexQueue))
        let early = try await Self.device(of: host)
        var news = await early.events([.limits]).makeAsyncIterator()
        #expect(try Self.snapshot(try await news.next()).isEmpty)

        _ = await host.engine.receiveHook(AgentUnderTest.claude.request(Self.usage(40), pane: "pane-1"))
        let claude = AgentLimits(agent: .claude, fiveHour: Self.usage(40).fiveHour, week: nil)
        guard case .event(let first)? = try await news.next() else {
            Issue.record("Not told")
            return
        }
        #expect(first.body == .limits([claude]))

        host.engine.queueLive(.usage(agentID: "pane-2", agent: .codex, Self.usage(70)))
        let codex = AgentLimits(agent: .codex, fiveHour: Self.usage(70).fiveHour, week: nil)
        guard case .event(let second)? = try await news.next() else {
            Issue.record("Not told")
            return
        }
        #expect(second.body == .limits([claude, codex]))

        let over = AgentUnderTest.claude.request(.sessionEnded, session: Self.session, pane: "pane-1")
        _ = await host.engine.receiveHook(over)
        let late = try await Self.device(of: host)
        var deliveries = await late.events([.limits]).makeAsyncIterator()
        #expect(try Self.snapshot(try await deliveries.next()) == [claude, codex])
    }

    @Test func limitsOfAnUnknownAgentCostOnlyThemselves() {
        let payload: JSONValue = [
            ["agent": "someone", "week": ["percent": 5]], ["agent": "codex", "week": ["percent": 7], "day": 1],
        ]
        let codex = AgentLimits(agent: .codex, fiveHour: nil, week: AgentUsage.Limit(percent: 7))
        #expect(AgentLimits.list(from: payload) == [codex])
    }
}
