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

struct AskedEditPatchTests {
    private func shown(_ patch: EditPatch?) -> [String]? {
        patch.map { patch in
            patch.hunks.flatMap { hunk in
                ["@@ -\(hunk.oldStart),\(hunk.oldCount) +\(hunk.newStart),\(hunk.newCount) @@\(hunk.header)"]
                    + hunk.lines.map { line in
                        let sign = [.context: " ", .removed: "-", .added: "+"][line.kind] ?? "?"
                        let numbers = [line.oldNumber, line.newNumber].map { $0.map(String.init) ?? "" }
                        let end = line.endsWithoutLineBreak ? "⏎" : ""
                        return "\(numbers.joined(separator: ":")) \(sign)\(line.text)\(end)"
                    }
            }
        }
    }

    private static let file = (1...20).map { "line \($0)\n" }.joined()

    private func replacing(_ old: String, _ new: String, isEverywhere: Bool = false) -> EditPatch.Replacement {
        EditPatch.Replacement(old: old, new: new, isEverywhere: isEverywhere)
    }

    @Test func editStandsAmongItsLinesWithTheirNumbers() {
        let patch = EditPatch(replacing: [replacing("9\nline 10\n", "9\nten\nand more\n")], in: Self.file)
        #expect(
            shown(patch) == [
                "@@ -7,7 +7,8 @@", "7:7  line 7", "8:8  line 8", "9:9  line 9", "10: -line 10", ":10 +ten",
                ":11 +and more", "11:12  line 11", "12:13  line 12", "13:14  line 13",
            ]
        )
        #expect(patch?.additions == 2 && patch?.deletions == 1)
    }

    @Test func partOfALineShowsTheWholeLine() {
        let patch = EditPatch(replacing: [replacing("e 1", "e one", isEverywhere: true)], in: "line 1, line 1\nb")
        #expect(shown(patch) == ["@@ -1,2 +1,2 @@", "1: -line 1, line 1", ":1 +line one, line one", "2:2  b⏎"])
    }

    @Test func everyMatchIsShownNearOnesTogether() {
        let content = Self.file.replacing("line 2\n", with: "x\n").replacing("line 5\n", with: "x\n")
            .replacing("line 18\n", with: "x\n")
        let patch = EditPatch(replacing: [replacing("x\n", "y\nz\n", isEverywhere: true)], in: content)
        #expect(
            patch?.hunks.map { [$0.oldStart, $0.oldCount, $0.newStart, $0.newCount] } == [
                [1, 8, 1, 10], [15, 6, 17, 7],
            ]
        )
        #expect(patch?.additions == 6 && patch?.deletions == 3)
    }

    @Test func laterEditsAreNumberedByTheFileAndMayChangeEarlierOnes() {
        let edits = [
            replacing("line 2\n", "a\nb\nc\n"), replacing("line 15\n", ""), replacing("b\nc\nline 3\n", "d\n"),
        ]
        #expect(
            shown(EditPatch(replacing: edits, in: Self.file)) == [
                "@@ -1,6 +1,6 @@", "1:1  line 1", "2: -line 2", "3: -line 3", ":2 +a", ":3 +d", "4:4  line 4",
                "5:5  line 5", "6:6  line 6",
                "@@ -12,7 +12,6 @@", "12:12  line 12", "13:13  line 13", "14:14  line 14", "15: -line 15",
                "16:15  line 16", "17:16  line 17", "18:17  line 18",
            ]
        )
    }

    @Test func textTheFileDoesNotHoldOnceMakesNoPatch() {
        #expect(EditPatch(replacing: [replacing("line 99", "x")], in: Self.file) == nil)
        #expect(EditPatch(replacing: [replacing("line 1", "x")], in: Self.file) == nil)
        #expect(EditPatch(replacing: [replacing("", "x")], in: Self.file) == nil)
        let huge = replacing("i", String(repeating: "x", count: 1 << 20), isEverywhere: true)
        #expect(EditPatch(replacing: [huge], in: Self.file) == nil)
    }

    @Test func unplacedEditKeepsAllItsLinesWithoutNumbers() {
        let edit = replacing("a\nb\nc", "a\nx\nc", isEverywhere: true)
        #expect(
            shown(EditPatch(unplaced: [edit], everywhere: "Every match")) == [
                "@@ -0,3 +0,3 @@Every match", ":  a", ": -b", ": +x", ":  c",
            ]
        )
        let long = EditPatch(unplaced: [replacing("", Self.file + Self.file)], everywhere: "")
        #expect(long.additions == 40 && long.hunks.map(\.header) == [""])
    }

    @Test func fileWrittenWholeIsNotCut() {
        let content = (1...5000).map { "line \($0)\n" }.joined()
        let created = EditPatch(writing: content, over: nil)
        #expect(created.hunks.map { [$0.oldStart, $0.oldCount, $0.newStart, $0.newCount] } == [[0, 0, 1, 5000]])
        #expect(created.hunks[0].lines.count == 5000 && created.additions == 5000)
        let over = EditPatch(writing: content.replacing("line 2500\n", with: ""), over: content)
        #expect(over.additions == 0 && over.deletions == 1 && over.hunks[0].lines.count == 7)
        #expect(EditPatch(writing: "", over: "a\n").deletions == 1)
    }

    @Test func whatAFontDoesNotShowIsShown() {
        #expect(shown(EditPatch(writing: "a\n", over: "a")) == ["@@ -1,1 +1,1 @@", "1: -a⏎", ":1 +a"])
        let hidden = EditPatch(writing: "a\u{1B}]0;rm -rf\u{07}\u{202E}b\r\n", over: nil)
        #expect(hidden.hunks[0].lines.map(\.text) == ["a\u{241B}]0;rm -rf\u{2407}\u{FFFD}b"])
    }

    @Test func aDiffIsReadWholeByItsOwnCounts() {
        let diff =
            "@@ -9,3 +9,3 @@\n line 9\n--- a\n+\u{301}b\n line 11\n@@ -20,2 +20 @@ f()\n line 20\n-a\u{1B}\n\\ No newline at end of file\n"
        let patch = EditPatch(wholeUnified: diff)
        #expect(
            shown(patch) == [
                "@@ -9,3 +9,3 @@", "9:9  line 9", "10: --- a", ":10 +\u{301}b", "11:11  line 11",
                "@@ -20,2 +20,1 @@f()", "20:20  line 20", "21: -a\u{241B}⏎",
            ]
        )
        #expect(patch?.additions == 1 && patch?.deletions == 2)
        let long = (1...3000).map { "+line \($0)\n" }.joined()
        #expect(EditPatch(wholeUnified: "@@ -0,0 +1,3000 @@\n" + long)?.hunks[0].lines.count == 3000)
    }

    @Test(arguments: [
        "@@ -1 +1 @@\n-a", "@@ -1 +1 @@\n-a\n+b\n+c", "@@ -1 +1 @@\n-a\n?b", "@@ -1,2 +1 @@\n-a\n\n+b",
        "Binary files differ", "@@ -1 +1,2 @@\n-a\n-b\n+c\n+d",
        "@@ -1,9999999999 +1 @@\n-a\n+b", "x\n@@ -1 +1 @@\n-a\n+b",
    ])
    func aDiffNotUnderstoodToItsLastLineIsNone(_ diff: String) {
        #expect(EditPatch(wholeUnified: diff) == nil)
    }
}
