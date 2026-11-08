import DrakkarModel
import Testing

struct CherryParserTests {
    @Test("Commits whose patch the upstream has are applied, the rest missing; other lines are skipped")
    func marks() {
        // Captured from `git cherry main topic`.
        let output =
            "- 3f1c2a9e4b7d6c5a8e9f0a1b2c3d4e5f6a7b8c9d\n+ 9a8b7c6d5e4f3a2b1c0d9e8f7a6b5c4d3e2f1a0b\nwarning: noise\n"
        let marks = GitParser.cherry(output)
        #expect(marks == CherryMarks(applied: 1, missing: 1))
        #expect(!marks.holdsAll)
        #expect(GitParser.cherry("- 3f1c2a9e4b7d6c5a8e9f0a1b2c3d4e5f6a7b8c9d\n").holdsAll)
        #expect(!GitParser.cherry("").holdsAll)
    }
}
