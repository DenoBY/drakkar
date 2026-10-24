import DrakkarCore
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
            SemanticTokens.tokens(data: data, legend: legend, text: text, encoding: .utf16) == [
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
            SemanticTokens.tokens(data: data, legend: legend, text: text, encoding: .utf8)
                == [SyntaxToken(range: 10..<12, role: .function)]
        )
    }

    @Test("Roles: a function only where declared, a library type as a keyword, unknown types none")
    func roles() {
        #expect(SemanticTokens.role(type: "method", modifiers: ["definition"]) == .function)
        #expect(SemanticTokens.role(type: "function", modifiers: []) == nil)
        #expect(SemanticTokens.role(type: "struct", modifiers: ["defaultLibrary"]) == .keyword)
        #expect(SemanticTokens.role(type: "struct", modifiers: []) == nil)
        #expect(SemanticTokens.role(type: "keyword", modifiers: []) == .keyword)
        #expect(SemanticTokens.role(type: "comment", modifiers: ["documentation"]) == .comment)
        #expect(SemanticTokens.role(type: "parameter", modifiers: []) == nil)
        #expect(SemanticTokens.role(type: "unheardOf", modifiers: []) == nil)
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
        let full: LSPAny = [
            "semanticTokensProvider": [
                "full": ["delta": true], "legend": ["tokenTypes": ["function"], "tokenModifiers": ["declaration"]],
            ]
        ]
        #expect(
            ServerCapabilities(json: full).semanticTokensLegend
                == SemanticTokensLegend(tokenTypes: ["function"], tokenModifiers: ["declaration"])
        )
        let rangeOnly: LSPAny = [
            "semanticTokensProvider": ["range": true, "legend": ["tokenTypes": [], "tokenModifiers": []]]
        ]
        #expect(ServerCapabilities(json: rangeOnly).semanticTokensLegend == nil)
        #expect(ServerCapabilities(json: [:]).semanticTokensLegend == nil)
    }
}
