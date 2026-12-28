import Foundation
import Testing

@testable import DrakkarCore

/// Lines cut out of a file, as Find in files shows them, coloured as in the file.
@Suite struct FragmentHighlightTests {
    private let php = SyntaxLanguage.php

    /// Token texts of `text` with their roles.
    private func texts(_ tokens: [SyntaxToken], in text: String) -> [String] {
        let source = text as NSString
        return tokens.map { token in
            "\(token.role):\(source.substring(with: NSRange(location: token.range.lowerBound, length: token.range.count)))"
        }
    }

    @Test("A PHP line without the opening tag is code from its start; a method cut from its class names no function")
    func phpLine() {
        let line = "public static function tryMultiple($limit)"
        let spans = texts(SyntaxHighlighter.tokens(inFragment: line, language: php), in: line)
        #expect(spans.contains("keyword:public"))
        #expect(spans.contains("keyword:function"))
        #expect(spans.contains("variable:$limit"))
    }

    @Test("Another language's line is coloured as it is")
    func otherLanguage() throws {
        let python = try #require(SyntaxLanguage.forPath("a.py"))
        let line = "def run(self):"
        #expect(
            SyntaxHighlighter.tokens(inFragment: line, language: python)
                == SyntaxHighlighter.tokens(in: line, language: python)
        )
    }

    @Test(
        "An excerpt that starts inside PHP tags is code from its first line",
        arguments: [
            "    return $this->sum;\n}",
            "    return $this->sum;\n?>\n<p><?= $title ?></p>",
            "    return $this->sum . '<?xml version=\"1.0\"?>';",
            "    return $this->sum <\n        $limit;",
        ]
    )
    func excerptOfCode(text: String) {
        let spans = texts(SyntaxHighlighter.tokens(inExcerpt: text, language: php), in: text)
        #expect(spans.first == "keyword:return")
        #expect(spans.contains("selfReference:$this"))
    }

    @Test(
        "An excerpt with its opening tag, or of a template's HTML, is coloured as a file is",
        arguments: [
            "<?php\nreturn $this->sum;",
            "<ul>\n    <?php foreach ($rows as $row): ?>\n    <li><?= $row ?></li>",
            "    text\n    <li class=\"row\">one</li>\n</ul>",
            "<!-- rows -->\n@foreach ($rows as $row)",
        ]
    )
    func excerptOfTemplate(text: String) {
        let whole = SyntaxHighlighter.tokens(in: text, language: php)
        #expect(!whole.isEmpty)
        #expect(SyntaxHighlighter.tokens(inExcerpt: text, language: php) == whole)
    }

    @Test("An excerpt in another language is coloured as it is", arguments: ["a.py", "a.swift", "a.html", "a.ts"])
    func excerptOfOtherLanguage(path: String) throws {
        let language = try #require(SyntaxLanguage.forPath(path))
        let text = "return <b>x</b> ?> \"y\" 12"
        #expect(
            SyntaxHighlighter.tokens(inExcerpt: text, language: language)
                == SyntaxHighlighter.tokens(in: text, language: language)
        )
    }

    @Test("Lines from the middle of a file keep a doc comment opened above them and the opening tag")
    func linesOfFile() {
        let lines = ["<?php", "class A {", "    /**", "     * @return bool", "     */", "    function a() {}", "}"]
        let tokens = SyntaxHighlighter.tokens(ofLines: lines[..<6], from: 4, language: php)
        #expect(tokens.count == 3)
        let doc = texts(tokens[0], in: lines[3])
        #expect(doc.contains { $0.hasSuffix(":@return") && !$0.hasPrefix("text:") })
        let function = texts(tokens[2], in: lines[5])
        #expect(function.contains("keyword:function"))
        #expect(function.contains("function:a"))
    }
}
