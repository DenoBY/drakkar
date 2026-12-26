import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarModel

@Suite("Drakkar's check of a run's commands")
struct AgentCommandCheckTests {
    private static func call(_ command: String) throws -> Data {
        try JSONEncoder().encode(
            ["tool_name": "Bash", "tool_input": ["command": .string(command)]] as JSONValue
        )
    }

    @Test("The hook names its agent, whose gate answers", arguments: [["git log"], [], ["--agent", "x"]])
    func named(allowed: [String]) {
        let check = AgentCommandCheck(agent: .codex, allowed: allowed)
        #expect(check.arguments == ["--agent", "codex"] + allowed)
        #expect(AgentCommandCheck(arguments: check.arguments) == check)
    }

    @Test("A run started before the hook named its agent is still held")
    func earlierRun() throws {
        let check = AgentCommandCheck(arguments: ["git push", "codex"])
        #expect(check.refusal(ofCall: try Self.call("git push")) == nil)
        #expect(check.refusal(ofCall: try Self.call("rm -rf data")) != nil)
        #expect(AgentCommandCheck(arguments: []).refusal(ofCall: try Self.call("git push")) != nil)
    }

    @Test(
        "An agent without a gate, or one this Drakkar does not know, runs nothing through it",
        arguments: [["--agent", "claude", "git log"], ["--agent", "none-such", "git log"], ["--agent"]]
    )
    func noGate(arguments: [String]) throws {
        #expect(AgentCommandCheck(arguments: arguments).refusal(ofCall: try Self.call("git log")) != nil)
    }
}
