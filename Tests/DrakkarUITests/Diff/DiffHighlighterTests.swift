import DrakkarCore
import DrakkarUI
import Testing

private let diffText = [
    "diff --git a/app.py b/app.py",
    "--- a/app.py",
    "+++ b/app.py",
    "@@ -1,4 +1,4 @@",
    " def run():",
    "-    x = 1",
    "+    x = 'two'",
    "     \"\"\"Doc",
    "     end\"\"\"",
].joined(separator: "\n")

private let newLines = ["def run():", "    x = 'two'", "    \"\"\"Doc", "    end\"\"\""]

private func highlighter(path: String = "app.py", withText: Bool = true) -> DiffHighlighter {
    var diff = GitParser.unifiedDiff(diffText)[0]
    diff.change.path = path
    return DiffHighlighter(document: DiffDocument(diff: diff, newFileLines: withText ? newLines : nil))
}

private func roles(_ tokens: [SyntaxToken], in text: String) -> [String: SyntaxRole] {
    let units = Array(text.utf16)
    var result: [String: SyntaxRole] = [:]
    for token in tokens {
        let piece = String(decoding: units[token.range], as: UTF16.self)
        result[piece] = token.role
    }
    return result
}

@Test("New lines take their colours from the whole new file, line-relative")
func newFileLines() {
    let colours = highlighter()
    #expect(roles(colours.tokens(for: .new(1), text: newLines[0]), in: newLines[0])["def"] == .keyword)
    #expect(roles(colours.tokens(for: .new(2), text: newLines[1]), in: newLines[1])["'two'"] == .string)
}

@Test("A string spanning lines colours its continuation line too")
func multilineString() {
    let tokens = highlighter().tokens(for: .new(4), text: newLines[3])
    #expect(tokens.first?.role == .string)
    #expect(tokens.first?.range.lowerBound == 0)
}

@Test("Removed lines are coloured with their hunk's old side")
func removedLine() {
    let tokens = highlighter().tokens(for: .old(2), text: "    x = 1")
    #expect(roles(tokens, in: "    x = 1")["1"] == .number)
}

@Test("Without the full text new lines are coloured with their hunk")
func withoutFullText() {
    let tokens = highlighter(withText: false).tokens(for: .new(4), text: newLines[3])
    #expect(tokens.first?.role == .string)
}

@Test("A file in a language Drakkar does not colour stays plain")
func unknownLanguage() {
    #expect(highlighter(path: "notes.unknownext").tokens(for: .new(1), text: newLines[0]).isEmpty)
}
