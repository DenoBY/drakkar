import DrakkarModel
import Testing

@testable import DrakkarCore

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

@Test("A removed line inside a comment opened above its hunk is coloured as a comment, as the new side")
func removedLineInComment() {
    let text = [
        "diff --git a/a.swift b/a.swift",
        "--- a/a.swift",
        "+++ b/a.swift",
        "@@ -3,3 +3,3 @@",
        " b",
        "-c",
        "+C",
        " d",
    ].joined(separator: "\n")
    let diff = GitParser.unifiedDiff(text)[0]
    let lines = ["/*", "a", "b", "C", "d", "*/", "let x = 1"]
    let colors = DiffSyntaxColors(document: DiffDocument(diff: diff, newFileLines: lines))
    #expect(colors.tokens(for: .new(4)).first?.role == .comment)
    #expect(colors.tokens(for: .old(4)).first?.role == .comment)
}

@Test("Removed lines are coloured with their hunk when the old file is too long to highlight whole")
func removedLineOfLongOldFile() {
    let text = [
        "diff --git a/a.swift b/a.swift",
        "--- a/a.swift",
        "+++ b/a.swift",
        "@@ -1,2 +1 @@",
        "-let b = 2",
        "-let c = 3",
        "+let a = 1",
    ].joined(separator: "\n")
    let diff = GitParser.unifiedDiff(text)[0]
    let long = String(repeating: "a", count: SyntaxHighlighter.maximumLength - 12)
    let colors = DiffSyntaxColors(document: DiffDocument(diff: diff, newFileLines: ["let a = 1", long]))
    #expect(colors.tokens(for: .new(1)).first?.role == .keyword)
    #expect(colors.tokens(for: .old(2)).first?.role == .keyword)
}

@Test("Without the full text new lines are coloured with their hunk")
func withoutFullText() {
    let tokens = DiffSyntaxColors(document: document(withText: false)).tokens(for: .new(4))
    #expect(tokens.first?.role == .string)
}

@Test("A cancelled highlighting stops between texts")
func cancelledHighlighting() async {
    let colors = await Task { () -> DiffSyntaxColors in
        withUnsafeCurrentTask { $0?.cancel() }
        return DiffSyntaxColors(document: document(withText: false))
    }.value
    #expect(colors.tokens(for: .old(2)).isEmpty)
    #expect(colors.tokens(for: .new(4)).isEmpty)
}

@Test("A file in a language Drakkar does not colour stays plain")
func unknownLanguage() {
    #expect(DiffSyntaxColors(document: document(path: "notes.unknownext")).tokens(for: .new(1)).isEmpty)
}

private func phpHunk(at line: Int, _ lines: [String]) -> FileDiff {
    let old = lines.filter { !$0.hasPrefix("+") }.count
    let new = lines.filter { !$0.hasPrefix("-") }.count
    let header = ["diff --git a/a.php b/a.php", "--- a/a.php", "+++ b/a.php"]
    let text = header + ["@@ -\(line),\(old) +\(line),\(new) @@"] + lines
    return GitParser.unifiedDiff(text.joined(separator: "\n"))[0]
}

@Test("A PHP hunk from the middle of a file, without its full text, is coloured as code on both sides")
func phpHunkWithoutFullText() {
    let diff = phpHunk(at: 40, ["     {", "-        return $this->sum;", "+        return $this->total;", "     }"])
    let colors = DiffSyntaxColors(document: DiffDocument(diff: diff))
    let removed = roles(colors.tokens(for: .old(41)), in: "        return $this->sum;")
    let added = roles(colors.tokens(for: .new(41)), in: "        return $this->total;")
    #expect(removed["return"] == .keyword)
    #expect(added["return"] == .keyword)
}

@Test("A hunk of a PHP template that shows only HTML is coloured as HTML")
func phpTemplateHunkWithoutFullText() {
    let diff = phpHunk(at: 40, [" <ul>", "-    <li>one</li>", "+    <li>two</li>", " </ul>"])
    let colors = DiffSyntaxColors(document: DiffDocument(diff: diff))
    let html = SyntaxHighlighter.tokens(in: "    <li>two</li>", language: .php)
    #expect(!html.isEmpty)
    #expect(colors.tokens(for: .new(41)) == html)
}

@Test("With the full text a PHP hunk takes the colours of the whole file")
func phpHunkWithFullText() {
    let lines = ["<?php", "function a() {", "    return 2;", "}"]
    let diff = phpHunk(at: 2, [" function a() {", "-    return 1;", "+    return 2;", " }"])
    let colors = DiffSyntaxColors(document: DiffDocument(diff: diff, newFileLines: lines))
    let whole = DiffSyntaxColors.highlight(lines, language: .php)
    #expect(whole.indices.map { colors.tokens(for: .new($0 + 1)) } == whole)
    #expect(roles(colors.tokens(for: .old(3)), in: "    return 1;")["return"] == .keyword)
}
