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

    @Test("The folder of a hook is found wherever the plugin is")
    func hookFolder() {
        #expect(ClaudeFlowDialect().hookFolder("gate") == "${CLAUDE_PLUGIN_ROOT}/hooks/gate")
    }
}
