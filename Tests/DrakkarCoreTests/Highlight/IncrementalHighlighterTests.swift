import Foundation
import Testing

@testable import DrakkarCore

struct IncrementalHighlighterTests {
    /// Applies each replacement in turn and checks the colours against a fresh highlight of the text.
    private func check(_ path: String, _ text: String, _ edits: [(String, String)]) throws {
        let language = try #require(SyntaxLanguage.forPath(path))
        let highlighter = IncrementalHighlighter(language: language)
        var text = text
        highlighter.update(text)
        #expect(highlighter.tokens == SyntaxHighlighter.tokens(in: text, language: language))
        for (target, replacement) in edits {
            let range = try #require(text.range(of: target), "\(target) in \(path)")
            text.replaceSubrange(range, with: replacement)
            highlighter.update(text)
            #expect(
                highlighter.tokens == SyntaxHighlighter.tokens(in: text, language: language),
                "after \(target) → \(replacement) in \(path)"
            )
        }
    }

    @Test("Typing a quote colours the rest of the line as a string, deleting it puts the code back")
    func openingQuote() throws {
        try check(
            "a.py",
            "def f(x):\n    return x + 1  # one\n\nclass A:\n    pass\n",
            [("x + 1", "x + \"1"), ("\"1", "1"), ("pass", "def g(self): return None")]
        )
    }

    @Test("Opening a block comment recolours everything after it")
    func blockComment() throws {
        try check(
            "a.swift",
            "func a() -> Int { 1 }\nlet s = \"x \\(a())\"\nstruct B { var c = 2 }\n",
            [("func a()", "/* func a()"), ("/* func", "func"), ("var c = 2", "var c = \"\\(self)\"")]
        )
    }

    @Test("An edit inside a fence recolours the rest of the fence")
    func fencedCode() throws {
        try check(
            "README.md",
            "# T\n\n```python\nx = 1\ny = 2\n```\n\nText `code`.\n",
            [("x = 1", "x = \"\"\"1"), ("\"\"\"1", "1"), ("```python", "```js"), ("Text", "# Text")]
        )
    }

    @Test("PHP: an edit in the HTML recolours the HTML document around the code")
    func phpTemplate() throws {
        try check(
            "page.php",
            "<div class=\"a\"><?php echo $x; ?></div>\n<p>after</p>\n",
            [("<div", "<script>let q = 1;</script><div"), ("echo $x;", "echo \"$x\";"), ("<p>", "<!-- <p>")]
        )
    }

    @Test("JavaScript: substitutions and JSX keep their colours across edits")
    func javascript() throws {
        try check(
            "App.jsx",
            "const a = `x ${b}`;\nconst el = <div id=\"a\">{a}</div>;\n",
            [("${b}", "${b + \"c\"}"), ("id=\"a\"", "id=\"a\" title={1}"), ("const a", "let a")]
        )
    }

    @Test("A local edit recolours only around it")
    func localEdit() throws {
        let language = try #require(SyntaxLanguage.forPath("a.go"))
        let line = "func f(a int) string { return \"x\" } // c\n"
        var text = String(repeating: line, count: 2_000)
        let highlighter = IncrementalHighlighter(language: language)
        #expect(highlighter.update(text) == 0..<(text as NSString).length)
        #expect(highlighter.update(text).isEmpty)
        let middle = (text as NSString).length / 2
        text = (text as NSString).replacingCharacters(in: NSRange(location: middle, length: 0), with: "z")
        let changed = highlighter.update(text)
        #expect(changed.contains(middle))
        #expect(changed.count < line.utf16.count * 3)
        #expect(highlighter.tokens == SyntaxHighlighter.tokens(in: text, language: language))
    }

    @Test("A text over the limit leaves no colours and takes them back when it shrinks")
    func overLimit() throws {
        let language = try #require(SyntaxLanguage.forPath("a.py"))
        let highlighter = IncrementalHighlighter(language: language)
        highlighter.update("x = 1")
        highlighter.update("x = 1\n" + String(repeating: "#", count: SyntaxHighlighter.maximumLength))
        #expect(highlighter.tokens.isEmpty)
        highlighter.update("x = 2")
        #expect(highlighter.tokens == SyntaxHighlighter.tokens(in: "x = 2", language: language))
    }

    @Test("An edit's positions counted from a nearby node match those counted from the start")
    func editPoints() throws {
        let old = SourceText("a\nbb\n\u{1F44B} ccc\nd" as NSString)
        let new = SourceText("a\nbb\n\u{1F44B} cXYcc\nd" as NSString)
        let edit = try #require(IncrementalHighlighter.edit(from: old, to: new, tree: nil))
        #expect(edit.start == 9 && edit.oldEnd == 9 && edit.newEnd == 11)
        #expect(edit.input.startPoint == old.point(at: 9))
        #expect(edit.input.startPoint.row == 2 && edit.input.startPoint.column == 8)
        #expect(edit.input.newEndPoint == new.point(at: 11))
        #expect(old.point(at: 12, after: (4, old.point(at: 4))) == old.point(at: 12))
    }
}
