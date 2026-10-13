import AppKit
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

private func document(path: String = "app.py", withText: Bool = true) -> DiffDocument {
    var diff = GitParser.unifiedDiff(diffText)[0]
    diff.change.path = path
    return DiffDocument(diff: diff, newFileLines: withText ? newLines : nil)
}

private func roles(_ tokens: [SyntaxToken], in text: String) -> [String: SyntaxRole] {
    let units = Array(text.utf16)
    var result: [String: SyntaxRole] = [:]
    for token in tokens {
        result[String(decoding: units[token.range], as: UTF16.self)] = token.role
    }
    return result
}

@Test("New lines take their colours from the whole new file, line-relative")
func newFileLines() {
    let colors = DiffSyntaxColors(document: document())
    #expect(roles(colors.tokens(for: .new(1)), in: newLines[0])["def"] == .keyword)
    #expect(roles(colors.tokens(for: .new(2)), in: newLines[1])["'two'"] == .string)
}

@Test("A string spanning lines colours its continuation line too")
func multilineString() {
    let tokens = DiffSyntaxColors(document: document()).tokens(for: .new(4))
    #expect(tokens.first?.role == .string)
    #expect(tokens.first?.range.lowerBound == 0)
}

@Test("Removed lines are coloured with their hunk's old side")
func removedLine() {
    let tokens = DiffSyntaxColors(document: document()).tokens(for: .old(2))
    #expect(roles(tokens, in: "    x = 1")["1"] == .number)
}

@Test("Without the full text new lines are coloured with their hunk")
func withoutFullText() {
    let tokens = DiffSyntaxColors(document: document(withText: false)).tokens(for: .new(4))
    #expect(tokens.first?.role == .string)
}

@Test("A file in a language Drakkar does not colour stays plain")
func unknownLanguage() {
    #expect(DiffSyntaxColors(document: document(path: "notes.unknownext")).tokens(for: .new(1)).isEmpty)
}

@Test("Setting a document leaves lexing to a background task; rows are plain until it ends")
func lexesInBackground() async {
    let view = DiffView()
    view.document = document()
    #expect(view.syntaxColors.tokens(for: .new(1)).isEmpty)
    await view.syntaxColorsReady()
    #expect(!view.syntaxColors.tokens(for: .new(1)).isEmpty)
}

@Test("Colours lexed for an earlier document are ignored")
func staleColoursIgnored() async {
    let view = DiffView()
    view.document = document()
    let first = view.documentGeneration
    view.document = document(path: "notes.unknownext")
    await view.syntaxColorsReady()
    view.applySyntaxColors(DiffSyntaxColors(document: document()), generation: first)
    #expect(view.syntaxColors.tokens(for: .new(1)).isEmpty)
}
