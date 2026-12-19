import DrakkarModel
import Testing

struct ClaudeFlowToolsTests {
    @Test
    func flowLineSaveGivesClaudesToolsAsTheExampleOfACheck() throws {
        let save = try #require(FlowMCPTools.definitions(for: .claude).first { $0.name == FlowMCPTools.flowLineSave })
        #expect(
            save.description.contains(
                "tool-check (timing before|after|after-failure, tools such as `Edit, Write` or `Bash: git commit*`, "
                    + "action command|reminder, block; text), "
            )
        )
    }
}
