import DrakkarCore
import DrakkarModel
import Foundation
import Testing

@Suite("A server of the machine list and its agents")
struct SavedServerTests {
    private static let ofOneAgent = Data(
        #"""
        {"name": "dev-1", "address": "me@dev-1", "port": 22, "signInMethod": "token", "tokenSince": 800000000,
         "syncInstructions": true, "syncConnections": false, "setupFinished": true,
         "known": {"claudeVersion": "2.1.96", "account": "me@example.com"}}
        """#.utf8
    )

    private static let others = AgentKind.agents.filter { $0 != .claude }

    private func json(_ data: Data) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: data)
    }

    @Test("A server kept when there was one agent has Claude, and is written back with the same keys")
    func serverOfOneAgent() throws {
        let server = try JSONDecoder().decode(SavedServer.self, from: Self.ofOneAgent)
        #expect(server.agents == [.claude])
        #expect(
            server[.claude]
                == SavedServerAgent(signInMethod: .token, tokenSince: Date(timeIntervalSinceReferenceDate: 800_000_000))
        )
        #expect(server.known?[.claude] == ServerAgentFacts(version: "2.1.96", account: "me@example.com"))
        #expect(try json(JSONEncoder().encode(server)) == json(Self.ofOneAgent))
    }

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
