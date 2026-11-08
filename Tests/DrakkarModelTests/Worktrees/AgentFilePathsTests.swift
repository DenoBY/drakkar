import DrakkarModel
import Testing

struct AgentFilePathsTests {
    @Test("A path is under an unreadable one only when it is it or lies inside it")
    func isUnder() {
        let unreadable = [".claude/a"]
        #expect(AgentFilePaths.isUnder(".claude/a", anyOf: unreadable))
        #expect(AgentFilePaths.isUnder(".claude/a/b.md", anyOf: unreadable))
        #expect(!AgentFilePaths.isUnder(".claude/ab", anyOf: unreadable))
        #expect(!AgentFilePaths.isUnder(".claude/ab/a", anyOf: unreadable))
        #expect(!AgentFilePaths.isUnder(".claude", anyOf: unreadable))
        #expect(!AgentFilePaths.isUnder(".claude/a", anyOf: [String]()))
    }

    @Test("Outermost keeps each path once and drops the ones inside another, not a sibling with its prefix")
    func outermost() {
        let unreadable = [".claude/a", ".claude/a/b.md", ".claude/a/c/d.md", ".claude/ab", "CLAUDE.md", "CLAUDE.md"]
        #expect(AgentFilePaths.outermost(unreadable) == [".claude/a", ".claude/ab", "CLAUDE.md"])
        #expect(AgentFilePaths.outermost([]).isEmpty)
    }
}
