import DrakkarModel
import Foundation
import Testing

@Suite("Claude flow dialect")
struct ClaudeFlowDialectTests {
    @Test("The folder of a hook is found wherever the plugin is")
    func hookFolder() {
        #expect(ClaudeFlowDialect().hookFolder("gate") == "${CLAUDE_PLUGIN_ROOT}/hooks/gate")
    }
}
