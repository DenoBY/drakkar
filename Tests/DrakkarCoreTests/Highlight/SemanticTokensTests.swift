import DrakkarCore
import DrakkarModel
import Foundation
import Testing

struct SemanticTokensTests {
    private let legend = SemanticTokensLegend(
        tokenTypes: ["function", "variable", "keyword", "class", "selfParameter", "string", "method"],
        tokenModifiers: ["declaration", "defaultLibrary", "readonly"]
    )

    @Test("Relative positions decode to UTF-16 offsets; tokens without a role are left out")
    func decode() {
        let text = "def run(self):\n    x = str(1)\n"
        let data = [
            0, 4, 3, 0, 1,  // run: function, declaration
            0, 4, 4, 4, 0,  // self: selfParameter
            1, 4, 1, 1, 0,  // x: variable, no role
            0, 4, 3, 3, 2,  // str: class, defaultLibrary
        ]
        #expect(
            SemanticTokens.tokens(data: data, legend: legend, text: text, encoding: .utf16, language: "python") == [
                SyntaxToken(range: 4..<7, role: .function),
                SyntaxToken(range: 8..<12, role: .selfReference),
                SyntaxToken(range: 23..<26, role: .keyword),
            ]
        )
    }

    @Test("A server counting UTF-8 bytes lands on the same characters")
    func utf8Positions() {
        let text = "s = '\u{1F44B}'; go()\n"
        // The emoji is 4 bytes and 2 UTF-16 units: `go` is character 12 in UTF-8, offset 10 in UTF-16.
        let data = [0, 12, 2, 0, 1]
        #expect(
            SemanticTokens.tokens(data: data, legend: legend, text: text, encoding: .utf8, language: "python")
                == [SyntaxToken(range: 10..<12, role: .function)]
        )
    }

    @Test("Roles as in Darcula: a function only where declared, fields, constants, a package only in Go")
    func roles() {
        func paint(_ type: String, _ modifiers: Set<String> = [], in language: String = "typescript")
            -> SemanticTokens.Paint?
        {
            SemanticTokens.paint(type: type, modifiers: modifiers, language: language)
        }
        #expect(paint("method", ["definition"]) == .init(.function))
        #expect(paint("function") == nil)
        #expect(paint("struct", ["defaultLibrary"]) == .init(.keyword))
        #expect(paint("struct") == nil)
        #expect(paint("keyword") == .init(.keyword))
        #expect(paint("comment") == .init(.comment))
        #expect(paint("comment", ["documentation"]) == .init(.docComment))
        #expect(paint("parameter") == nil)
        #expect(paint("variable") == nil)
        #expect(paint("variable", ["readonly"]) == nil)
        #expect(paint("variable", ["readonly"], in: "go") == .init(.variable, style: .italic))
        #expect(paint("variable", ["static"], in: "rust") == .init(.variable, style: .italic))
        #expect(paint("property") == .init(.variable))
        #expect(paint("property", ["static"]) == .init(.variable, style: .italic))
        #expect(paint("enumMember") == .init(.variable, style: .italic))
        #expect(paint("decorator") == .init(.metadata))
        #expect(paint("typeParameter") == .init(.typeParameter))
        #expect(paint("macro", in: "cpp") == .init(.macro))
        #expect(paint("macro", in: "rust") == nil)
        #expect(paint("lifetime", in: "rust") == .init(.lifetime))
        #expect(paint("namespace", in: "go") == .init(.packageName))
        #expect(paint("namespace") == nil)
        #expect(paint("regexp") == .init(.number))
        #expect(paint("unheardOf") == nil)
    }

    @Test("Semantic colours replace tree-sitter's inside their spans and keep magic names")
    func overlay() {
        let syntax = [
            SyntaxToken(range: 0..<3, role: .keyword),
            SyntaxToken(range: 4..<12, role: .magic),
            SyntaxToken(range: 20..<30, role: .string),
        ]
        let semantic = [
            SyntaxToken(range: 4..<12, role: .function),
            SyntaxToken(range: 14..<17, role: .function),
            SyntaxToken(range: 24..<26, role: .keyword),
        ]
        #expect(
            SemanticTokens.overlay(semantic, on: syntax) == [
                SyntaxToken(range: 0..<3, role: .keyword),
                SyntaxToken(range: 4..<12, role: .magic),
                SyntaxToken(range: 14..<17, role: .function),
                SyntaxToken(range: 20..<24, role: .string),
                SyntaxToken(range: 24..<26, role: .keyword),
                SyntaxToken(range: 26..<30, role: .string),
            ]
        )
        #expect(SemanticTokens.overlay([], on: syntax) == syntax)
    }

    @Test("A server's comment or string gives way to what tree-sitter found in it: doc comments, to-dos, escapes")
    func overlayKeepsDocAndEscapes() {
        // Tree-sitter's doc comment with its tag, a comment with a to-do mark, a string with an escape
        // and an attribute; the server colours them as comments, a string and a macro.
        let syntax = [
            SyntaxToken(range: 0..<4, role: .docComment),
            SyntaxToken(range: 4..<10, role: .docTag, style: [.bold, .italic, .underline]),
            SyntaxToken(range: 10..<15, role: .docComment),
            SyntaxToken(range: 16..<19, role: .comment),
            SyntaxToken(range: 19..<23, role: .todo),
            SyntaxToken(range: 23..<29, role: .comment),
            SyntaxToken(range: 30..<32, role: .string),
            SyntaxToken(range: 32..<34, role: .keyword),
            SyntaxToken(range: 34..<36, role: .string),
            SyntaxToken(range: 37..<44, role: .metadata),
        ]
        let semantic = [
            SyntaxToken(range: 0..<15, role: .comment),
            SyntaxToken(range: 16..<29, role: .comment),
            SyntaxToken(range: 30..<36, role: .string),
            SyntaxToken(range: 38..<44, role: .macro),
        ]
        #expect(
            SemanticTokens.overlay(semantic, on: syntax) == [
                SyntaxToken(range: 0..<4, role: .docComment),
                SyntaxToken(range: 4..<10, role: .docTag, style: [.bold, .italic, .underline]),
                SyntaxToken(range: 10..<15, role: .docComment),
                SyntaxToken(range: 16..<19, role: .comment),
                SyntaxToken(range: 19..<23, role: .todo),
                SyntaxToken(range: 23..<29, role: .comment),
                SyntaxToken(range: 30..<32, role: .string),
                SyntaxToken(range: 32..<34, role: .keyword),
                SyntaxToken(range: 34..<36, role: .string),
                SyntaxToken(range: 37..<44, role: .metadata),
            ]
        )
        // A keyword outside a string is the server's to recolour.
        #expect(
            SemanticTokens.overlay(
                [SyntaxToken(range: 0..<6, role: .function)],
                on: [
                    SyntaxToken(range: 0..<6, role: .keyword)
                ]
            ) == [SyntaxToken(range: 0..<6, role: .function)]
        )
    }

    @Test("An edit keeps the colours before it, shifts those after and drops those it touches")
    func moved() {
        let tokens = [
            SyntaxToken(range: 0..<3, role: .keyword),
            SyntaxToken(range: 4..<7, role: .function),
            SyntaxToken(range: 10..<13, role: .function),
        ]
        // `run` gains a letter; `def` before stays, `abc` after moves by one.
        #expect(
            SemanticTokens.moved(tokens, from: "def run(): abc", to: "def runs(): abc") == [
                SyntaxToken(range: 0..<3, role: .keyword), SyntaxToken(range: 11..<14, role: .function),
            ]
        )
        #expect(SemanticTokens.moved(tokens, from: "def run(): abc", to: "def run(): abc") == tokens)
    }

    @Test("Capabilities: a legend only from a server that colours whole documents")
    func capabilities() {
        let full: JSONValue = [
            "semanticTokensProvider": [
                "full": ["delta": true], "legend": ["tokenTypes": ["function"], "tokenModifiers": ["declaration"]],
            ]
        ]
        #expect(
            ServerCapabilities(json: full).semanticTokensLegend
                == SemanticTokensLegend(tokenTypes: ["function"], tokenModifiers: ["declaration"])
        )
        let rangeOnly: JSONValue = [
            "semanticTokensProvider": ["range": true, "legend": ["tokenTypes": [], "tokenModifiers": []]]
        ]
        #expect(ServerCapabilities(json: rangeOnly).semanticTokensLegend == nil)
        #expect(ServerCapabilities(json: [:]).semanticTokensLegend == nil)
    }
}
