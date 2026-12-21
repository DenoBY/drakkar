import DrakkarModel
import Testing

struct HostMarksTests {
    @Test("The folders of marks are the host's own and that of the Claude Code it installs")
    func folders() {
        #expect(HostMarks.folders == ["marks", "claude/marks"])
    }
}
