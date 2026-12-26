import DrakkarCore
import DrakkarModel
import Foundation
import Testing

@Suite("A server of the machine list and its agents")
struct SavedServerTests {
    private static let others = AgentKind.agents.filter { $0 != .claude }

    @Test("A server with another agent, beside Claude or alone, reads back as written", arguments: others)
    func serverOfAnotherAgent(agent: AgentKind) throws {
        var server = SavedServer(name: "dev-1", address: "me@dev-1")
        server[agent] = SavedServerAgent(signInMethod: .apiKey, syncsInstructions: false)
        server.known = ServerFacts(agents: [agent: ServerAgentFacts(version: "0.180.0", account: "API key")])
        let both = try JSONDecoder().decode(SavedServer.self, from: JSONEncoder().encode(server))
        #expect(both == server)
        #expect(both.agents == [.claude, agent])

        server[.claude] = nil
        let alone = try JSONDecoder().decode(SavedServer.self, from: JSONEncoder().encode(server))
        #expect(alone == server)
        #expect(alone.agents == [agent] && alone[.claude] == nil)
        #expect(alone[agent] == SavedServerAgent(signInMethod: .apiKey, syncsInstructions: false))
        #expect(alone.known?[agent]?.version == "0.180.0")
    }

    @Test("The agents that can start are those installed and signed in; all of them until the server told")
    func startableAgents() {
        var server = SavedServer(name: "dev-1", address: "me@dev-1")
        server[.codex] = SavedServerAgent()
        #expect(server.startableAgents == [.claude, .codex])
        server[.codex]?.signInMethod = .account
        #expect(server.startableAgents == [.codex])
        server[.claude]?.signInMethod = .token
        #expect(server.startableAgents == [.claude, .codex])
        server.known = ServerFacts(agents: [.claude: ServerAgentFacts(version: "2.1.96")])
        #expect(server.startableAgents == [.claude])
        server.known?[.codex] = ServerAgentFacts(version: "0.180.0")
        #expect(server.startableAgents == [.claude, .codex])
    }
}
