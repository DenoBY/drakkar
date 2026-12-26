import Foundation
import Testing

@testable import DrakkarModel

@Suite("The agent automation_save takes on a server")
struct AutomationSaveTargetTests {
    private static func save(_ agent: AgentKind?, startable: [AgentKind]) throws -> AgentKind {
        var arguments: [String: JSONValue] = ["name": "Nightly", "prompt": "Go."]
        if let agent { arguments["agent"] = .string(agent.rawValue) }
        return try AutomationToolAnswers.settings(
            from: arguments,
            replacing: nil,
            projectPath: "/shop",
            project: nil,
            for: AutomationSaveTarget(machine: .server, newAgent: .claude, startable: startable)
        ).agent
    }

    @Test("One of those that can start there; a new automation without one takes the main agent when it is there")
    func startable() throws {
        #expect(try Self.save(nil, startable: [.claude, .codex]) == .claude)
        #expect(try Self.save(nil, startable: [.codex]) == .codex)
        #expect(try Self.save(.codex, startable: [.claude, .codex]) == .codex)
        let other = #expect(throws: AutomationToolRefusal.self) { try Self.save(.claude, startable: [.codex]) }
        #expect(
            other?.message
                == "claude is not installed or not signed in on this server; `agent` can be: codex."
        )
        let none = #expect(throws: AutomationToolRefusal.self) { try Self.save(nil, startable: []) }
        #expect(none?.message.hasSuffix("Ask the user to set one up in Settings › Machines.") == true)
    }

    @Test("A save that keeps the agent, named again or not, does not ask whether it can start")
    func keepsAgent() {
        var existing = Automation(id: UUID(), name: "Nightly", schedule: .manual)
        existing.agent = .codex
        #expect(AutomationToolAnswers.choosesAgent([:], replacing: nil))
        #expect(!AutomationToolAnswers.choosesAgent(["prompt": "Go on."], replacing: existing))
        #expect(!AutomationToolAnswers.choosesAgent(["agent": "codex"], replacing: existing))
        #expect(AutomationToolAnswers.choosesAgent(["agent": "claude"], replacing: existing))
    }
}
