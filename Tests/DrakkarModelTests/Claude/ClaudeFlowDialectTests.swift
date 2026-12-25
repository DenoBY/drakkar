import DrakkarModel
import Foundation
import Testing

@Suite("Claude flow dialect")
struct ClaudeFlowDialectTests {
    @Test("A notice in a hook's answer is shown to the user and decides nothing")
    func notice() throws {
        let data = try #require(ClaudeFlowDialect().hookNotice("Restart it."))
        #expect(try JSONDecoder().decode(JSONValue.self, from: data) == ["systemMessage": "Restart it."])
    }

    @Test("Each moment a line runs at has its hook event")
    func events() {
        let events = FlowCheckMoment.allCases.map(ClaudeFlowDialect().event(of:))
        #expect(
            events == ["PreToolUse", "PostToolUse", "PostToolUseFailure", "UserPromptSubmit", "Stop", "SubagentStop"]
        )
    }
}
