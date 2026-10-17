import DrakkarCore
import Foundation
import Testing

struct SyntaxHighlighterTests {
    /// Token texts with their roles, in order.
    private func spans(_ text: String, _ path: String) throws -> [String] {
        let language = try #require(SyntaxLanguage.forPath(path))
        let source = text as NSString
        return SyntaxHighlighter.tokens(in: text, language: language).map { token in
            let range = NSRange(location: token.range.lowerBound, length: token.range.count)
            return "\(token.role):\(source.substring(with: range))"
        }
    }

    @Test("Python like the Editor board: def, dunder, self, built-in types, None, kwargs")
    func python() throws {
        let code = """
            class Connection:
                def __init__(self, host: str) -> None:
                    self._attached: dict[str, Session] = {}

                def open(self) -> None:
                    argv = ['ssh', self.host, "--stdio"]
                    self._daemon.hello(version=PROTOCOL_VERSION, flag == 1)  # say hi
            """
        #expect(
            try spans(code, "a.py") == [
                "keyword:class",
                "keyword:def", "magic:__init__", "selfReference:self", "keyword:str", "keyword:None",
                "selfReference:self", "keyword:dict", "keyword:str",
                "keyword:def", "function:open", "selfReference:self", "keyword:None",
                "string:'ssh'", "selfReference:self", "string:\"--stdio\"",
                "selfReference:self", "parameter:version", "number:1", "comment:# say hi",
            ]
        )
    }

    @Test("Python string prefixes and triple-quoted strings span lines")
    func pythonStrings() throws {
        let code = "x = f\"{a}\" + rb'\\x00'\ndoc = \"\"\"one\ntwo\"\"\"\n"
        #expect(try spans(code, "a.py") == ["string:f\"{a}\"", "string:rb'\\x00'", "string:\"\"\"one\ntwo\"\"\""])
    }

    @Test("Swift: attributes, nested block comments, ranges and escapes")
    func swift() throws {
        let code = """
            @MainActor func load<T: Decodable>(_ id: Int) async throws -> T {
                /* outer /* inner */ still comment */
                for i in 0..<10 { print("a \\"b\\" \\(i)", 0x1F, 1.5e3) }
                return self.value
            }
            """
        #expect(
            try spans(code, "View.swift") == [
                "keyword:@MainActor", "keyword:func", "function:load", "keyword:Int", "keyword:async",
                "keyword:throws",
                "comment:/* outer /* inner */ still comment */",
                "keyword:for", "keyword:in", "number:0", "number:10", "string:\"a \\\"b\\\" \\(i)\"",
                "number:0x1F", "number:1.5e3",
                "keyword:return", "selfReference:self",
            ]
        )
    }

    @Test("Swift: quotes inside an interpolation do not end the string")
    func swiftInterpolation() throws {
        let code = #"let s = "a \(f("x", (1))) b"; return nil"#
        #expect(
            try spans(code, "a.swift") == [
                "keyword:let", #"string:"a \(f("x", (1))) b""#, "keyword:return", "keyword:nil",
            ]
        )
    }

    @Test("Go: the method name follows the receiver")
    func goReceiver() throws {
        let code = "func (s *Server) Start(ctx context.Context) error {\n\treturn nil // done\n}"
        #expect(
            try spans(code, "server.go") == [
                "keyword:func", "function:Start", "keyword:error", "keyword:return", "keyword:nil", "comment:// done",
            ]
        )
    }

    @Test("Rust: a lifetime is not a character literal")
    func rustLifetimes() throws {
        let code = "fn first<'a>(s: &'a str) -> char { 'x' }"
        #expect(
            try spans(code, "lib.rs") == ["keyword:fn", "function:first", "keyword:str", "keyword:char", "string:'x'"]
        )
    }

    @Test("Shell: `$#` is a variable, ` #` starts a comment")
    func shellComments() throws {
        let code = "if [ $# -eq 0 ]; then echo \"none\"; fi # check"
        #expect(
            try spans(code, "run.sh") == [
                "keyword:if", "number:0", "keyword:then", "string:\"none\"", "keyword:fi", "comment:# check",
            ]
        )
    }

    @Test("PHP: $this and magic methods")
    func php() throws {
        let code = "public function __construct(private $repo) { $this->repo = $repo; }"
        #expect(
            try spans(code, "User.php") == [
                "keyword:public", "keyword:function", "magic:__construct", "keyword:private", "selfReference:$this",
            ]
        )
    }

    @Test("PHP: #[ opens an attribute, # alone a comment")
    func phpAttributes() throws {
        let code = "#[Route('/a')] public function a() {} # done"
        #expect(
            try spans(code, "a.php") == [
                "string:'/a'", "keyword:public", "keyword:function", "function:a", "comment:# done",
            ]
        )
    }

    @Test("A text longer than the limit stays plain")
    func tooLong() throws {
        let language = try #require(SyntaxLanguage.forPath("a.py"))
        let text = "x = 1\n" + String(repeating: "#", count: SyntaxHighlighter.maximumLength)
        #expect(SyntaxHighlighter.tokens(in: text, language: language).isEmpty)
    }

    @Test("JavaScript template strings span lines")
    func javascriptTemplate() throws {
        let code = "const s = `a\n${b}`; // end"
        #expect(try spans(code, "a.js") == ["keyword:const", "string:`a\n${b}`", "comment:// end"])
    }

    @Test("Kotlin: generic functions and named arguments")
    func kotlin() throws {
        let code = "fun <T> String.parse(value: T) = call(name = value)"
        let found = try spans(code, "a.kt")
        #expect(found == ["keyword:fun", "keyword:String", "function:parse", "parameter:name"])
    }

    @Test("An unterminated string stops at the end of its line")
    func unterminated() throws {
        #expect(try spans("x = 'open\ny = 2", "a.py") == ["string:'open", "number:2"])
    }

    @Test("Offsets are UTF-16 units")
    func utf16Offsets() throws {
        let language = try #require(SyntaxLanguage.forPath("a.py"))
        let tokens = SyntaxHighlighter.tokens(in: "s = '👋' # x", language: language)
        #expect(tokens.map(\.range) == [4..<8, 9..<12])
    }

    @Test("Languages are found by file name and by fence tag")
    func lookup() {
        #expect(SyntaxLanguage.forPath("index.blade.php")?.name == "php")
        #expect(SyntaxLanguage.forPath("Package.swift")?.name == "swift")
        #expect(SyntaxLanguage.forPath("README") == nil)
        #expect(SyntaxLanguage.forFenceTag("py")?.name == "python")
        #expect(SyntaxLanguage.forFenceTag("bash")?.name == "shell")
        #expect(SyntaxLanguage.forFenceTag("brainfuck") == nil)
    }

    @Test("Each role has its design-system colour")
    func colors() {
        #expect(SyntaxRole.keyword.color == DesignTokens.Color.syntaxKeyword)
        #expect(SyntaxRole.comment.color == DesignTokens.Color.syntaxComment)
        #expect(Set(SyntaxRole.allCases.map(\.color)).count == SyntaxRole.allCases.count)
    }
}
