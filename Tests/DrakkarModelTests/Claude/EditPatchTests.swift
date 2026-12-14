import Testing

@testable import DrakkarModel

struct EditPatchTests {
    @Test("A new file's diff keeps the lines tool output keeps and counts every line it added")
    func createdFileIsCut() {
        let content = (1...5000).map { "line \($0)" }.joined(separator: "\n") + "\n"
        let patch = EditPatch(created: content)
        #expect(patch.additions == 5000)
        #expect(patch.hunks.flatMap(\.lines).count == ToolOutput.maxLines)
        #expect(patch.hunks.first?.newCount == 5000)
    }

    @Test("A new file of one long line is cut to the character limit")
    func longLineIsCut() {
        let patch = EditPatch(created: String(repeating: "x", count: ToolOutput.maxCharacters * 10))
        #expect(patch.additions == 1)
        #expect(patch.hunks.flatMap(\.lines).first?.text.count == ToolOutput.maxCharacters)
    }

    @Test("Line counts match the lines found, with or without a trailing newline")
    func lineCount() {
        for content in ["", "\n", "a", "a\n", "a\nb", "a\r\nb\r\n", "\n\n"] {
            let lines = EditPatch.lines(of: content)
            #expect(EditPatch.lineCount(of: content) == lines.count, "\(content.debugDescription)")
        }
    }
}
