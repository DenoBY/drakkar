import DrakkarModel
import Testing

@testable import DrakkarHost

struct AgentFilesRulesTests {
    @Test
    func aRecordOfAnAgentThisBuildLacksKeepsToTheRulesOfTheAgentsItKnows() {
        let record = AgentFilesRecord(agent: "other", base: "/base", roots: [".claude", "NOTES.md"])
        let set = AgentFilesSync.fileSet(of: record, agents: AgentDefinitions.known.registry)
        #expect(set.roots == [".claude", "NOTES.md"])
        #expect(!set.carries(".claude/worktrees/a/file"))
        #expect(set.carries(".claude/skills/build/SKILL.md"))
        #expect(set.carries("NOTES.md"))
    }
}
