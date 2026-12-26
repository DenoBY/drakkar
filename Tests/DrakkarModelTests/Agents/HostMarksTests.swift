import DrakkarModel
import Testing

struct HostMarksTests {
    @Test("The folders of marks are the host's own and those of the agents it installs")
    func folders() {
        #expect(HostMarks.folders.starts(with: ["marks", "claude/marks", "codex/marks"]))
    }
}
