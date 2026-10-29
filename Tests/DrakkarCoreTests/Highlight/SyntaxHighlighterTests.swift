import Foundation
import SwiftTreeSitter
import Testing

@testable import DrakkarCore

/// Token texts with their roles, in order.
func syntaxSpans(_ text: String, _ path: String) throws -> [String] {
    let language = try #require(SyntaxLanguage.forPath(path))
    let source = text as NSString
    return SyntaxHighlighter.tokens(in: text, language: language).map { token in
        let range = NSRange(location: token.range.lowerBound, length: token.range.count)
        return "\(token.role):\(source.substring(with: range))"
    }
}

struct SyntaxHighlighterTests {
    private func spans(_ text: String, _ path: String) throws -> [String] {
        try syntaxSpans(text, path)
    }

    @Test("Every language's queries compile against its grammar")
    func queriesCompile() throws {
        for language in SyntaxLanguage.all + [.markdownInline] {
            guard let grammar = language.grammar else { continue }
            try grammar.compile()
            #expect(grammar.queries != nil, "\(language.name)")
        }
    }

    @Test("Python: def, dunder, self, built-in types, None, kwargs, `,`")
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
                "keyword:def", "magic:__init__", "selfReference:self", "keyword:,", "builtin:str", "keyword:None",
                "selfReference:self", "builtin:dict", "builtin:str", "keyword:,",
                "keyword:def", "function:open", "selfReference:self", "keyword:None",
                "string:'ssh'", "keyword:,", "selfReference:self", "keyword:,", "string:\"--stdio\"",
                "selfReference:self", "parameter:version", "keyword:,", "number:1", "comment:# say hi",
            ]
        )
    }

    @Test("Python: string prefixes, triple-quoted strings span lines, f-string code is code")
    func pythonStrings() throws {
        let code = "x = f\"{a + 1}\" + rb'\\x00'\ndoc = \"\"\"one\ntwo\"\"\"\n"
        #expect(
            try spans(code, "a.py") == [
                "string:f\"", "number:1", "string:\"", "string:rb'\\x00'", "string:\"\"\"one\ntwo\"\"\"",
            ]
        )
    }

    @Test("Swift: attributes, nested block comments, ranges, escapes and interpolation")
    func swift() throws {
        let code = """
            @MainActor func load<T: Decodable>(_ id: Int) async throws -> T {
                /* outer /* inner */ still comment */
                for i in 0..<10 { print("a \\"b\\" \\(i)", 0x1F, 1.5e3) }
                defer { cache = nil }
                return self.value
            }
            """
        #expect(
            try spans(code, "View.swift") == [
                "metadata:@MainActor", "keyword:func", "function:load", "keyword:Int", "keyword:async",
                "keyword:throws",
                "comment:/* outer /* inner */ still comment */",
                "keyword:for", "keyword:in", "number:0", "number:10", "string:\"a ", "keyword:\\\"", "string:b",
                "keyword:\\\"", "string: \\(", "string:)\"",
                "number:0x1F", "number:1.5e3",
                "keyword:defer", "keyword:nil",
                "keyword:return", "selfReference:self",
            ]
        )
    }

    @Test("Swift: code inside an interpolation is coloured as code, its quotes do not end the string")
    func swiftInterpolation() throws {
        let code = #"let s = "a \(f("x", (1))) b"; return nil"#
        #expect(
            try spans(code, "a.swift") == [
                "keyword:let", #"string:"a \("#, #"string:"x""#, "number:1", #"string:) b""#, "keyword:nil",
            ]
        )
    }

    @Test("Go: the method name follows the receiver")
    func goReceiver() throws {
        let code = "func (s *Server) Start(ctx context.Context) error {\n\treturn nil // done\n}"
        #expect(
            try spans(code, "server.go") == [
                "keyword:func", "receiver:s", "typeReference:Server", "function:Start", "packageName:context",
                "typeReference:Context", "keyword:error", "keyword:return", "keyword:nil", "comment:// done",
            ]
        )
    }

    @Test("Rust: a lifetime is a lifetime, not a character literal")
    func rustLifetimes() throws {
        let code = "fn first<'a>(s: &'a str) -> Option<char> { Some('x') }"
        #expect(
            try spans(code, "lib.rs") == [
                "keyword:fn", "function:first", "lifetime:'a", "lifetime:'a", "keyword:str", "keyword:Option",
                "keyword:char", "keyword:Some",
                "string:'x'",
            ]
        )
    }

    @Test("Shell: `$#` is a variable, ` #` starts a comment, a heredoc is a string with code in it")
    func shell() throws {
        let code = "if [ $# -eq 0 ]; then echo \"none\"; fi # check\ncat <<EOF\nhi $USER\nEOF\n"
        #expect(
            try spans(code, "run.sh") == [
                "keyword:if", "number:0", "keyword:then", "shellCommand:echo", "string:\"none\"", "keyword:fi",
                "comment:# check", "shellCommand:cat", "keyword:<<EOF", "string:hi ", "string:\n", "keyword:EOF",
            ]
        )
    }

    @Test("Dockerfile: instructions, keys, stages, flags; RUN and its heredoc are shell, COPY's heredoc a string")
    func dockerfile() throws {
        let code = """
            FROM --platform=linux/amd64 golang:1.22 AS build
            ENV CGO=0 NAME="app"
            RUN go build -o /out "./cmd" \\
                && exit 0 # built
            RUN <<EOF
            if true; then echo; fi
            EOF
            COPY <<EOF /etc/motd
            if hi
            EOF
            EXPOSE 8080

            """
        #expect(
            try spans(code, "Dockerfile") == [
                "keyword:FROM", "parameter:--platform=linux/amd64", "keyword:AS", "function:build",
                "keyword:ENV", "keyword:CGO", "keyword:NAME", "string:\"app\"",
                "keyword:RUN", "shellCommand:go", "string:\"./cmd\"", "keyword:exit", "number:0", "comment:# built",
                "keyword:RUN", "keyword:<<EOF", "keyword:if", "keyword:true", "keyword:then", "shellCommand:echo",
                "keyword:fi", "shellCommand:EOF",
                "keyword:COPY", "keyword:<<EOF", "string:if hi", "keyword:EOF",
                "keyword:EXPOSE", "number:8080",
            ]
        )
    }

    @Test("Make: directives, variables, targets; recipe lines are shell, continuation lines with them")
    func make() throws {
        let code = """
            CC ?= clang
            .PHONY: all
            all: app ## default
            app: $(wildcard *.c)
            \t@echo "built" $@
            \tif [ -n "$$X" ]; then \\
            \t  exit 1; \\
            \tfi

            include debug.mk

            """
        #expect(
            try spans(code, "Makefile") == [
                "keyword:CC", "keyword:.PHONY", "function:all", "comment:## default", "function:app",
                "keyword:wildcard", "shellCommand:echo", "string:\"built\"", "keyword:$@",
                "keyword:if", "string:\"$$X\"", "keyword:then", "keyword:exit", "number:1", "keyword:fi",
                "keyword:include",
            ]
        )
    }

    @Test("PHP: $this, magic methods, attributes, interpolation and heredoc")
    func php() throws {
        let code = """
            <?php
            #[Route('/a')] function a() {} # done
            class U { public function __construct(private $repo) { $this->repo = "Hi {$repo->name}"; } }
            $h = <<<EOT
            Hello $name
            EOT;
            """
        #expect(
            try spans(code, "User.php") == [
                "keyword:<?php", "metadata:#[Route", "string:'/a'", "metadata:]", "keyword:function", "function:a",
                "comment:# done",
                "keyword:class", "keyword:public", "keyword:function", "magic:__construct", "keyword:private",
                "variable:$repo", "selfReference:$this", "variable:repo", "string:\"Hi {", "variable:$repo",
                "variable:name", "string:}\"", "keyword:;",
                "variable:$h", "string:<<<EOT\nHello ", "variable:$name", "string:\nEOT", "keyword:;",
            ]
        )
    }

    @Test("PHP: the HTML around the code is HTML, with its script in JavaScript")
    func phpInHTML() throws {
        let code = "<p class=\"a\"><?php echo $x; ?></p>\n<script>const a = 1</script>\n"
        #expect(
            try spans(code, "page.php") == [
                "markupTag:<p", "markupAttribute:class", "markupValue:\"a\"", "markupTag:>", "keyword:<?php",
                "keyword:echo", "variable:$x", "keyword:;", "keyword:?>", "markupTag:</p>",
                "markupTag:<script>", "keyword:const", "number:1", "markupTag:</script>",
            ]
        )
    }

    @Test("JavaScript: template strings span lines, their substitutions are code")
    func javascriptTemplate() throws {
        let code = "const s = `a\n${b + \"c\" + 1}`; // end"
        #expect(
            try spans(code, "a.js") == [
                "keyword:const", "string:`a\n", "string:\"c\"", "number:1", "string:`", "keyword:;", "comment:// end",
            ]
        )
    }

    @Test("JSX: tags, attributes and expressions")
    func jsx() throws {
        let code = #"const el = <div className="x" onClick={() => go(1)}>Hi {this.name}</div>;"#
        #expect(
            try spans(code, "App.jsx") == [
                "keyword:const", "markupTag:div", "markupAttribute:className", "string:\"x\"",
                "markupAttribute:onClick", "function:go", "number:1", "selfReference:this", "variable:name",
                "markupTag:div", "keyword:;",
            ]
        )
    }

    @Test("TypeScript and TSX: predefined types, type keywords, JSX only in TSX")
    func typescript() throws {
        #expect(
            try spans("function parse(v: unknown): v is string { return true as any }", "a.ts") == [
                "keyword:function", "function:parse", "keyword:unknown", "keyword:is", "keyword:string",
                "keyword:return", "keyword:true", "keyword:as", "keyword:any",
            ]
        )
        #expect(
            try spans(#"const App = (): JSX.Element => <main id="a">{1 as number}</main>;"#, "App.tsx") == [
                "keyword:const", "function:App", "markupTag:main", "markupAttribute:id", "string:\"a\"", "number:1",
                "keyword:as", "keyword:number", "markupTag:main", "keyword:;",
            ]
        )
    }

    @Test("Ruby: method names, self, symbols stay plain, heredoc with interpolation")
    func ruby() throws {
        let code = "def greet(name) # c\n  self.x = nil\n  <<~EOS\n    Hi #{name}\n  EOS\nend\n"
        #expect(
            try spans(code, "a.rb") == [
                "keyword:def", "function:greet", "comment:# c", "selfReference:self", "keyword:nil",
                "string:<<~EOS\n    Hi ", "string:\n  EOS", "keyword:end",
            ]
        )
    }

    @Test("Java: methods, primitive types, text blocks")
    func java() throws {
        let code = "public static void main(String[] args) { var b = true; String s = \"\"\"\n  x\"\"\"; } // c"
        #expect(
            try spans(code, "Main.java") == [
                "keyword:public", "keyword:static", "keyword:void", "function:main", "keyword:var",
                "keyword:true;", "string:\"\"\"\n  x\"\"\"", "keyword:;", "comment:// c",
            ]
        )
    }

    @Test("Kotlin: generic functions, named arguments, string templates")
    func kotlin() throws {
        let code = "fun <T> String.parse(value: T) = call(name = \"a ${value}\")"
        #expect(
            try spans(code, "a.kt") == [
                "keyword:fun", "keyword:String", "function:parse", "parameter:name", "string:\"a ${", "string:}\"",
            ]
        )
    }

    @Test("C and C++ are separate: C++ keywords and this only in C++")
    func cAndCpp() throws {
        #expect(
            try spans("#include <stdio.h>\nstatic int add(int a) { return NULL; } /* c */", "a.c") == [
                "keyword:#include", "string:<stdio.h>", "keyword:static", "keyword:int", "function:add",
                "keyword:int", "keyword:return", "keyword:NULL", "comment:/* c */",
            ]
        )
        #expect(
            try spans("class Box { public: int get() const { return this->v; } };", "box.cpp") == [
                "keyword:class", "keyword:public", "keyword:int", "function:get", "keyword:const", "keyword:return",
                "selfReference:this", "variable:v",
            ]
        )
    }

    @Test("C#: methods, predefined types, interpolated strings")
    func csharp() throws {
        let code = "public async Task<int> Load(int id) { var s = $\"Hi {id}\"; return this.n ?? null; }"
        #expect(
            try spans(code, "a.cs") == [
                "keyword:public", "keyword:async", "keyword:int", "function:Load", "keyword:int", "keyword:var",
                "string:$\"Hi ", "string:\"", "keyword:return", "selfReference:this", "keyword:null",
            ]
        )
    }

    @Test("Lua: functions, self, long strings and comments")
    func lua() throws {
        let code = "function M:run(self) return nil end --[[ c ]] local s = [[x]]"
        #expect(
            try spans(code, "a.lua") == [
                "keyword:function", "function:run", "selfReference:self", "keyword:return", "keyword:nil",
                "keyword:end", "comment:--[[ c ]]", "keyword:local", "string:[[x]]",
            ]
        )
    }

    @Test("SQL: keywords in any case, literals, both comment styles")
    func sql() throws {
        let code = "select id FROM t WHERE n > 18 AND s = 'a' -- c\n/* b */"
        #expect(
            try spans(code, "q.sql") == [
                "keyword:select", "keyword:FROM", "keyword:WHERE", "number:18", "keyword:AND", "string:'a'",
                "comment:-- c", "comment:/* b */",
            ]
        )
    }

    @Test("JSON, YAML and TOML: strings, numbers, constants, comments; JSON keys, `:` and `,`")
    func data() throws {
        #expect(
            try spans(#"{"a": [1, 2.5, true, null]}"#, "a.json") == [
                "variable:\"a\"", "keyword::", "number:1", "keyword:,", "number:2.5", "keyword:,", "keyword:true,",
                "keyword:null",
            ]
        )
        #expect(
            try spans("# c\nkey: value\nq: \"x\"\nn: 12\nf: true\n", "a.yml") == [
                "docComment:# c", "keyword:key", "keyword:q", "string:\"x\"", "keyword:n", "number:12", "keyword:f",
                "keyword:true",
            ]
        )
        #expect(
            try spans("# c\n[server]\nhost = \"x\"\nport = 8080\non = true\n", "a.toml") == [
                "comment:# c", "string:\"x\"", "number:8080", "keyword:true",
            ]
        )
    }

    @Test("YAML: keys of block and flow mappings, quoted and numeric ones too, anchors and aliases are markup tags")
    func yamlKeys() throws {
        let code = """
            base: &base
              host: local
              "port": 8080
              'tls': yes
            prod:
              <<: *base
              200: OK
              opts: {retry: 3, name: 'x'}
              url: "http://a"

            """
        #expect(
            try spans(code, "a.yaml") == [
                "keyword:base", "markupTag:&base", "keyword:host", "keyword:\"port\"", "number:8080", "keyword:'tls'",
                "keyword:prod", "keyword:<<", "markupTag:*base", "keyword:200", "keyword:opts", "keyword:retry",
                "number:3", "keyword:name", "string:'x'", "keyword:url", "string:\"http://a\"",
            ]
        )
    }

    @Test("A .env file: keys and export are keywords, each value is a string end to end, a reference in it a keyword")
    func dotenv() throws {
        let code = """
            # db
            PRODUCTION=false
            API_URL=https://host/api/v1
            PORT=8080
            DB_URL="pg://${DB_HOST}/app"
            CACHE=$HOME/cache
            EMPTY=
            export MODE='prod'
            NAME=Drakkar app # shown

            """
        #expect(
            try spans(code, ".env") == [
                "comment:# db", "keyword:PRODUCTION", "string:false", "keyword:API_URL", "string:https://host/api/v1",
                "keyword:PORT", "string:8080", "keyword:DB_URL", "string:\"pg://", "keyword:${DB_HOST}",
                "string:/app\"", "keyword:CACHE", "keyword:$HOME", "string:/cache", "keyword:EMPTY", "keyword:export",
                "keyword:MODE", "string:'prod'", "keyword:NAME", "string:Drakkar app # shown",
            ]
        )
        #expect(
            try spans(code, "env.sh") == [
                "comment:# db", "number:8080", "string:\"pg://", "string:/app\"", "keyword:export", "string:'prod'",
                "shellCommand:app", "comment:# shown",
            ]
        )
    }

    @Test("A .env value is one string to the end of its line, whatever a shell would make of it")
    func dotenvWholeValue() throws {
        let code = """
            WALLET_TOKEN=1|ED4IJWDoJGY44nmJJbY3KA5gx8hqSgCtYs3h3sD8
            AND=a&b
            SEMI=a;b
            REDIRECT=<in >out
            SUB=(x) `y`
            HASH=x # not a comment
              # indented comment
            QUOTED="a | b # c"
            SINGLE='$HOME stays text'
            REF=pre${VAR}post$OTHER\\$NOT
            SPACED = a b
            export LIST=1 2
            export ONLY
            EMPTY=
            """
        #expect(
            try spans(code, ".env") == [
                "keyword:WALLET_TOKEN", "string:1|ED4IJWDoJGY44nmJJbY3KA5gx8hqSgCtYs3h3sD8",
                "keyword:AND", "string:a&b", "keyword:SEMI", "string:a;b", "keyword:REDIRECT", "string:<in >out",
                "keyword:SUB", "string:(x) `y`", "keyword:HASH", "string:x # not a comment",
                "comment:# indented comment", "keyword:QUOTED", "string:\"a | b # c\"",
                "keyword:SINGLE", "string:'$HOME stays text'",
                "keyword:REF", "string:pre", "keyword:${VAR}", "string:post", "keyword:$OTHER", "string:\\$NOT",
                "keyword:SPACED", "string:a b", "keyword:export", "keyword:LIST", "string:1 2",
                "keyword:export", "keyword:ONLY", "keyword:EMPTY",
            ]
        )
    }

    @Test("A .env file with CRLF line ends: the carriage return is not part of a value or a comment")
    func dotenvCRLF() throws {
        let code = "A=1|2\r\nB=x y\r\n# c\r\nC=\r\n"
        #expect(
            try spans(code, ".env") == [
                "keyword:A", "string:1|2", "keyword:B", "string:x y", "comment:# c", "keyword:C",
            ]
        )
    }

    @Test("A dotenv fence in Markdown colours its lines as a .env file")
    func dotenvFence() throws {
        let code = "```dotenv\nA=1|2 # x\n```\n"
        #expect(
            try spans(code, "README.md") == [
                "keyword:```", "variable:dotenv", "keyword:A", "string:1|2 # x", "keyword:```",
            ]
        )
    }

    @Test("HTML: tags, attributes, comments, style and script in their languages")
    func html() throws {
        let code = "<p class=\"a\"><!-- c --></p><style>a { color: red; }</style><script>let x = `t`</script>"
        #expect(
            try spans(code, "index.html") == [
                "markupTag:<p", "markupAttribute:class", "markupValue:\"a\"", "markupTag:>", "comment:<!-- c -->",
                "markupTag:</p><style>a", "markupAttribute:color", "markupValue:red", "keyword:;",
                "markupTag:</style><script>", "keyword:let", "string:`t`", "markupTag:</script>",
            ]
        )
    }

    @Test("CSS: selectors, properties, values, at-rules")
    func css() throws {
        let code = "/* c */ @media (max-width: 600px) { .a:hover { margin: 0 !important; content: \"x\"; } }"
        #expect(
            try spans(code, "a.css") == [
                "comment:/* c */", "keyword:@media", "markupAttribute:max-width", "number:600", "markupValue:px",
                "markupTag:.a:hover", "markupAttribute:margin", "number:0", "keyword:!important", "keyword:;",
                "markupAttribute:content", "string:\"x\"", "keyword:;",
            ]
        )
    }

    @Test("Markdown: headings, inline code and links, fenced code in its own language")
    func markdown() throws {
        let code = """
            # Title `x`

            See [docs](http://a.b) and `code`.

            ```py
            def f(): return "s"
            ```

            > ```js
            > const a = 1
            > ```
            """
        #expect(
            try spans(code, "README.md") == [
                "keyword:# Title `", "string:x", "keyword:`\n",
                "hyperlink:docs", "function:http://a.b", "keyword:`", "string:code", "keyword:`",
                "keyword:```", "variable:py", "keyword:def", "function:f", "keyword:return", "string:\"s\"",
                "keyword:```",
                "keyword:> ```", "variable:js", "keyword:> const", "number:1", "keyword:> ```",
            ]
        )
    }

    @Test("A text longer than the limit stays plain")
    func tooLong() throws {
        let language = try #require(SyntaxLanguage.forPath("a.py"))
        let text = "x = 1\n" + String(repeating: "#", count: SyntaxHighlighter.maximumLength)
        #expect(SyntaxHighlighter.tokens(in: text, language: language).isEmpty)
    }

    @Test("An unterminated string does not colour the rest of the file")
    func unterminated() throws {
        #expect(try spans("x = 'open\ny = 2", "a.py").contains("number:2"))
    }

    @Test("Offsets are UTF-16 units")
    func utf16Offsets() throws {
        let language = try #require(SyntaxLanguage.forPath("a.py"))
        let tokens = SyntaxHighlighter.tokens(in: "s = '\u{1F44B}' # x", language: language)
        #expect(tokens.map(\.range) == [4..<8, 9..<12])
    }

    @Test("Languages are found by file name and by fence tag")
    func lookup() {
        #expect(SyntaxLanguage.forPath("index.blade.php")?.name == "php")
        #expect(SyntaxLanguage.forPath("Package.swift")?.name == "swift")
        #expect(SyntaxLanguage.forPath("a.h")?.name == "c")
        #expect(SyntaxLanguage.forPath("a.hpp")?.name == "cpp")
        #expect(SyntaxLanguage.forPath("App.tsx")?.name == "tsx")
        #expect(SyntaxLanguage.forPath("App.jsx")?.name == "javascript")
        #expect(SyntaxLanguage.forPath("README.md")?.name == "markdown")
        #expect(SyntaxLanguage.forPath("README") == nil)
        for name in [".env", ".env.example", ".env.production", "/app/.env.testing", "x.env", ".ENV.Local"] {
            #expect(SyntaxLanguage.forPath(name)?.name == "dotenv", "\(name)")
        }
        #expect(SyntaxLanguage.forPath("a.sh")?.name == "shell")
        #expect(SyntaxLanguage.forPath(".env.local.json")?.name == "json")
        #expect(SyntaxLanguage.forPath(".envrc") == nil)
        #expect(SyntaxLanguage.forPath("environment") == nil)
        #expect(SyntaxLanguage.forPath("a.envelope") == nil)
        for name in ["Dockerfile", "Dockerfile.dev", "/app/docker/Dockerfile", "api.dockerfile", "Containerfile"] {
            #expect(SyntaxLanguage.forPath(name)?.name == "dockerfile", "\(name)")
        }
        #expect(SyntaxLanguage.forPath(".dockerignore") == nil)
        for name in ["Makefile", "makefile", "GNUmakefile", "rules.mk", "build.make"] {
            #expect(SyntaxLanguage.forPath(name)?.name == "make", "\(name)")
        }
        #expect(SyntaxLanguage.forPath("Makefile.PL") == nil)
        #expect(SyntaxLanguage.forFenceTag("docker")?.name == "dockerfile")
        #expect(SyntaxLanguage.forFenceTag("Dockerfile")?.name == "dockerfile")
        #expect(SyntaxLanguage.forFenceTag("makefile")?.name == "make")
        #expect(SyntaxLanguage.forFenceTag("mk")?.name == "make")
        #expect(SyntaxLanguage.forFenceTag("py")?.name == "python")
        #expect(SyntaxLanguage.forFenceTag("bash")?.name == "shell")
        #expect(SyntaxLanguage.forFenceTag("ts")?.name == "typescript")
        #expect(SyntaxLanguage.forFenceTag("C++")?.name == "cpp")
        #expect(SyntaxLanguage.forFenceTag("yml")?.name == "yaml")
        #expect(SyntaxLanguage.forFenceTag("markdown_inline") == nil)
        #expect(SyntaxLanguage.forFenceTag("brainfuck") == nil)
    }

    @Test("Each role has its design-system colour and style, no two roles both alike")
    func colors() {
        #expect(SyntaxRole.keyword.color == DesignTokens.Color.syntaxKeyword)
        #expect(SyntaxRole.comment.color == DesignTokens.Color.syntaxComment)
        #expect(SyntaxRole.docTag.color == SyntaxRole.docComment.color)
        #expect(SyntaxRole.docComment.style == .italic)
        #expect(SyntaxRole.docTag.style == [.bold, .italic, .underline])
        #expect(SyntaxRole.text.color == nil)
        struct Look: Hashable {
            let color: RGBA?
            let style: SyntaxStyle
        }
        let looks = Set(SyntaxRole.allCases.map { Look(color: $0.color, style: $0.style) })
        #expect(looks.count == SyntaxRole.allCases.count)
        #expect(Set(SyntaxRole.allCases.map(\.name)).count == SyntaxRole.allCases.count)
    }

    @Test("A capture names a role and the styles it adds; an unknown name paints nothing")
    func captureNames() {
        for role in SyntaxRole.allCases {
            #expect(GrammarQueries.paint(forCapture: role.name) == CapturePaint(role: role, style: role.style))
        }
        #expect(GrammarQueries.paint(forCapture: "variable.italic") == CapturePaint(role: .variable, style: .italic))
        #expect(
            GrammarQueries.paint(forCapture: "function.bold.italic")
                == CapturePaint(role: .function, style: [.bold, .italic])
        )
        #expect(GrammarQueries.paint(forCapture: "plain") == CapturePaint(role: nil, style: []))
        #expect(GrammarQueries.paint(forCapture: "variable.slanted") == nil)
        #expect(GrammarQueries.paint(forCapture: "plain.italic") == nil)
        #expect(GrammarQueries.paint(forCapture: "_name") == nil)
    }

    @Test("Inside a doc comment a node takes its own colour and keeps the comment's style; elsewhere it replaces both")
    func docCommentOverlay() throws {
        let python = try #require(SyntaxLanguage.python.grammar)
        let highlights = """
            (assignment right: (string) @string.bold)
            (expression_statement (string) @doc-comment)
            (string) @doc-comment
            (expression_statement (string (string_start) @doc-tag))
            (expression_statement (string (string_content) @variable))
            (escape_sequence) @keyword
            (expression_statement (string (string_end) @text))
            (identifier) @variable.italic
            """
        let language = SyntaxLanguage(
            "overlay",
            [".overlay"],
            grammar: python.language.tsLanguage,
            highlights: highlights
        )
        let code = "\"\"\"Doc \\t end\"\"\"\nx = \"a\\tb\"\n"
        let source = code as NSString
        let tokens = SyntaxHighlighter.tokens(in: code, language: language).map { token in
            "\(token.role)\(token.style.isEmpty ? "" : ".\(token.style.rawValue)"):"
                + source.substring(with: NSRange(location: token.range.lowerBound, length: token.range.count))
        }
        let italic = SyntaxStyle.italic.rawValue
        let bold = SyntaxStyle.bold.rawValue
        let tag = SyntaxStyle([.bold, .italic, .underline]).rawValue
        #expect(
            tokens == [
                "docTag.\(tag):\"\"\"", "variable.\(italic):Doc ", "keyword.\(italic):\\t", "variable.\(italic): end",
                "text.\(italic):\"\"\"",
                "variable.\(italic):x", "string.\(bold):\"a", "keyword:\\t", "string.\(bold):b\"",
            ]
        )
    }
}
