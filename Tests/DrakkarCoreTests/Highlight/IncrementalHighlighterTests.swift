import Foundation
import SwiftTreeSitter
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

    @Test("Doc comments: an edit inside one reparses its tags, turning a comment into one parses it; TODO follows")
    func docComments() throws {
        try check(
            "a.ts",
            "/**\n * @param {string} a\n */\nfunction f(a) {}\n/* @returns {number} */\nlet x = 1; // later\n",
            [("{string} a", "{number} a TODO"), ("/* @returns", "/** @returns"), ("// later", "// fixme later")]
        )
        try check(
            "Job.php",
            "<?php\n/**\n * @param int $x\n */\nfunction f($x) {}\n/* @var int $y */\n$y = 1;\n",
            [("int $x", "Shop|int $x"), ("/* @var", "/** @var"), ("$y = 1;", "$y = 1; // TODO")]
        )
        // HTML around the code repaints the whole text, doc comments from the colours kept for their text.
        try check(
            "page.php",
            "<p>a</p>\n<?php\n/** @param int $x */\nfunction f($x) {}\n/** @param int $x */\n?>\n<b>b</b>\n",
            [
                ("<p>a", "<p>ab"), ("int $x */\nfunction", "string $x */\nfunction"), ("<b>b", "<i>b"),
                ("/** @param int", "/* @param int"),
            ]
        )
    }

    @Test(".env: edits recolour the lines they touch, joined and split lines included")
    func dotenv() throws {
        try check(
            ".env",
            "A=1\nB=x|y\n# c\nD=2\n",
            [("x|y", "x|y z"), ("A=1", "A=1 $B"), ("# c", "C=${D}"), ("\nB", "B"), ("=2", "=2\n#"), ("A", "export A")]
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

    @Test("PHP: an edit recolours only around it without HTML around the code, the whole text with it")
    func phpLocalEdit() throws {
        let language = try #require(SyntaxLanguage.forPath("a.php"))
        let block = "/**\n * @param int $a\n */\nfunction f($a) { return \"x\"; } // c\n"
        for prefix in ["", "<p>a</p>\n"] {
            var text = prefix + "<?php\n" + String(repeating: block, count: 500)
            let highlighter = IncrementalHighlighter(language: language)
            highlighter.update(text)
            let middle = (text as NSString).range(of: "int $a", options: .backwards).location
            text = (text as NSString).replacingCharacters(in: NSRange(location: middle, length: 0), with: "Shop|")
            let changed = highlighter.update(text)
            #expect(changed.contains(middle))
            if prefix.isEmpty {
                #expect(changed.count < block.utf16.count * 3)
            } else {
                #expect(changed == 0..<(text as NSString).length)
            }
            #expect(highlighter.tokens == SyntaxHighlighter.tokens(in: text, language: language))
        }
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

    @Test("An edit's positions counted from a nearby node of the old text's tree match those counted from the start")
    func editPoints() throws {
        let oldText = "a = 1\nbb = [2]\n\u{1F44B} = \"ccc\"\nd = 4\n"
        let old = SourceText(oldText as NSString)
        let new = SourceText("a = 1\nbb = [2]\n\u{1F44B} = \"cXYcc\"\nd = 4\n" as NSString)
        let tree = try #require(SyntaxLayer.parse(old, language: .python, ranges: nil, parser: Parser()))
        let edit = try #require(IncrementalHighlighter.edit(from: old, to: new, tree: tree))
        #expect(edit.start == 22 && edit.oldEnd == 22 && edit.newEnd == 24)
        // The anchor the tree gives is a node on the third line, not the start of the text.
        let node = try #require(tree.rootNode?.descendant(in: UInt32(44)..<UInt32(44)))
        #expect(node.byteRange.lowerBound > 0)
        #expect(edit.input.startPoint == old.point(at: 22))
        #expect(edit.input.startPoint.row == 2 && edit.input.startPoint.column == 14)
        #expect(edit.input.oldEndPoint == old.point(at: 22))
        #expect(edit.input.newEndPoint == new.point(at: 24))
    }

}
