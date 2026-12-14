import DrakkarModel
import Testing

struct AgentFilePathsTests {
    @Test("Outermost keeps each path once and drops the ones inside another, not a sibling with its prefix")
    func outermost() {
        let unreadable = [".claude/a", ".claude/a/b.md", ".claude/a/c/d.md", ".claude/ab", "CLAUDE.md", "CLAUDE.md"]
        #expect(AgentFilePaths.outermost(unreadable) == [".claude/a", ".claude/ab", "CLAUDE.md"])
        #expect(AgentFilePaths.outermost([]).isEmpty)
    }
}
