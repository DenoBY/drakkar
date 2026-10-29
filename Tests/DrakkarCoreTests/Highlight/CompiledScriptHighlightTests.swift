import Foundation
import Testing

@testable import DrakkarCore

/// Darcula's colours for Python, Rust, Java, Kotlin, Swift, C, C++, C#, Ruby, Lua and Dockerfile.
@Suite struct CompiledScriptHighlightTests {
    /// Token texts with their roles and the styles they are drawn in: `variable.i:LIMIT` is an italic variable.
    private func spans(_ text: String, _ path: String) throws -> [String] {
        let language = try #require(SyntaxLanguage.forPath(path))
        let source = text as NSString
        return SyntaxHighlighter.tokens(in: text, language: language).map { token in
            var style = ""
            if token.style.contains(.bold) { style += "b" }
            if token.style.contains(.italic) { style += "i" }
            if token.style.contains(.underline) { style += "u" }
            let range = NSRange(location: token.range.lowerBound, length: token.range.count)
            return "\(token.role)\(style.isEmpty ? "" : ".\(style)"):\(source.substring(with: range))"
        }
    }

    @Test("Python: decorators, docstrings, built-ins, `,` and escapes; calls and attributes keep the text's colour")
    func python() throws {
        let code = """
            \"\"\"Jobs.\"\"\"
            @dataclass(frozen=True)
            class Job:
                \"\"\"Runs one job.\"\"\"
                def run(self, name: str, id=0) -> int:
                    \"\"\"Runs.\"\"\"
                    print(len(name), sep="\\t")
                    self.list = f"{{x}}"
                    return int(name)

            """
        #expect(
            try spans(code, "a.py") == [
                "docComment.i:\"\"\"Jobs.\"\"\"",
                "metadata:@dataclass", "parameter:frozen", "keyword:True",
                "keyword:class", "docComment.i:\"\"\"Runs one job.\"\"\"",
                "keyword:def", "function:run", "selfReference:self", "keyword:,", "builtin:str", "keyword:,",
                "number:0", "builtin:int",
                "docComment.i:\"\"\"Runs.\"\"\"",
                "builtin:print", "builtin:len", "keyword:,", "parameter:sep", "string:\"", "keyword:\\t",
                "string:\"",
                "selfReference:self", "string:f\"", "keyword:{{", "string:x", "keyword:}}", "string:\"",
                "keyword:return", "builtin:int",
            ]
        )
    }

    @Test("Python: a decorator is metadata whole, with a dotted name or arguments too")
    func pythonDecorators() throws {
        #expect(
            try spans("@app.route(\"/\")\n@property\ndef f(): pass\n", "a.py") == [
                "metadata:@app.route", "string:\"/\"", "metadata:@property", "keyword:def", "function:f",
                "keyword:pass",
            ]
        )
    }

    @Test("Python: a string is a docstring only first in a module, class or function body")
    func pythonDocstrings() throws {
        let code = "x = 1\n\"\"\"not a doc\"\"\"\ndef f():\n    if x:\n        'no'\n"
        #expect(
            try spans(code, "a.py") == [
                "number:1", "string:\"\"\"not a doc\"\"\"", "keyword:def", "function:f", "keyword:if", "string:'no'",
            ]
        )
    }

    @Test("Rust: doc comments, attributes, lifetimes, fields, constants in italic, `;` `,` and escapes")
    func rust() throws {
        let code = """
            #!/usr/bin/env run
            //! Crate.
            /// Parses the config.
            #[derive(Debug)]
            struct Config<'a> { name: &'a str }
            const LIMIT: u32 = 10;
            fn parse<'a>(s: &'a str) -> Config<'a> {
                println!("{}\\n", s);
                s.len(); 'outer: loop { break 'outer; }
                Config { name: s }.name
            }

            """
        #expect(
            try spans(code, "lib.rs") == [
                "comment:#!/usr/bin/env run\n", "docComment.i://! Crate.\n/// Parses the config.\n",
                "metadata:#[derive(Debug)]",
                "keyword:struct", "lifetime.i:'a", "variable:name", "lifetime.i:'a", "keyword:str",
                "keyword:const", "variable.i:LIMIT", "keyword:u32", "number:10", "keyword:;",
                "keyword:fn", "function:parse", "lifetime.i:'a", "lifetime.i:'a", "keyword:str", "lifetime.i:'a",
                "string:\"{}", "keyword:\\n", "string:\"", "keyword:,", "keyword:;",
                "keyword:;", "lifetime.i:'outer", "keyword:loop", "keyword:break", "lifetime.i:'outer", "keyword:;",
                "variable:name", "variable:name",
            ]
        )
    }

    @Test("Java: Javadoc, annotations, fields, static ones in italic, static calls in italic, `;` `,` and escapes")
    func java() throws {
        let code = """
            /** Loads a user. */
            @Override
            class A {
                private int count;
                static final int MAX = 3;
                @SuppressWarnings("x") User load(long id) {
                    this.count = 1; repo.find("a\\n");
                    return Repo.find(id, LIMIT, User.MAX);
                }
            }

            """
        #expect(
            try spans(code, "A.java") == [
                "docComment.i:/** Loads a user. */", "metadata:@Override", "keyword:class",
                "keyword:private", "keyword:int", "variable:count", "keyword:;",
                "keyword:static", "keyword:final", "keyword:int", "variable.i:MAX", "number:3", "keyword:;",
                "metadata:@SuppressWarnings", "string:\"x\"", "function:load", "keyword:long",
                "selfReference:this", "variable:count", "number:1", "keyword:;", "string:\"a", "keyword:\\n",
                "string:\"", "keyword:;",
                "keyword:return", "text.i:find", "keyword:,", "variable.i:LIMIT", "keyword:,", "variable.i:MAX",
                "keyword:;",
            ]
        )
    }

    @Test("Java: the words of a module declaration are keywords")
    func javaModule() throws {
        #expect(
            try spans("module a { requires transitive x; exports p to q; }", "module-info.java") == [
                "keyword:module", "keyword:requires", "keyword:transitive", "keyword:;", "keyword:exports",
                "keyword:to", "keyword:;",
            ]
        )
    }

    @Test("Kotlin: shebang, KDoc, annotations, properties, constants in italic; locals and calls keep the text's colour")
    func kotlin() throws {
        let code = """
            #!/usr/bin/env kotlin
            /** Greets the user. */
            @JvmStatic
            fun greet(name: String) = println('\\n')
            class User(val name: String, id: Int) {
                private var count: Int = 0
                fun f() { val n = 1; this.count = n; user.load(); User.MAX }
            }
            const val MAX = 3
            val user = User(name = "Ann")

            """
        #expect(
            try spans(code, "a.kt") == [
                "comment:#!/usr/bin/env kotlin", "docComment.i:/** Greets the user. */", "metadata:@JvmStatic",
                "keyword:fun", "function:greet", "keyword:String", "string:'", "keyword:\\n", "string:'",
                "keyword:class", "keyword:val", "variable:name", "keyword:String", "keyword:Int",
                "keyword:private", "keyword:var", "variable:count", "keyword:Int", "number:0",
                "keyword:fun", "function:f", "keyword:val", "number:1", "selfReference:this", "variable:count",
                "variable.i:MAX",
                "keyword:const", "keyword:val", "variable.i:MAX", "number:3",
                "keyword:val", "parameter:name", "string:\"Ann\"",
            ]
        )
    }

    @Test("Swift: `///` doc comments, attributes as metadata, escapes, the shebang")
    func swift() throws {
        let code = """
            #!/usr/bin/env swift
            /// Loads the feed.
            //// Not a doc.
            @MainActor func load() { print("a\\n") }

            """
        #expect(
            try spans(code, "a.swift") == [
                "comment:#!/usr/bin/env swift", "docComment.i:/// Loads the feed.", "comment://// Not a doc.",
                "metadata:@MainActor", "keyword:func", "function:load", "string:\"a", "keyword:\\n", "string:\"",
            ]
        )
    }

    @Test("C and C++: macros by name, fields, escapes; a method call keeps the text's colour")
    func c() throws {
        let code = """
            #define MAX_JOBS 8
            struct job { int id; };
            static int count(const struct job *j) {
                printf("%d\\n", j->id);
                return MAX_JOBS;
            }

            """
        #expect(
            try spans(code, "a.c") == [
                "keyword:#define", "macro:MAX_JOBS", "keyword:struct", "keyword:int", "variable:id",
                "keyword:static", "keyword:int", "function:count", "keyword:const", "keyword:struct",
                "string:\"%d", "keyword:\\n", "string:\"", "variable:id", "keyword:return", "macro:MAX_JOBS",
            ]
        )
        #expect(
            try spans("class Box { int v; int get(); void f() { this->v = get(); box.get(); } };", "box.cpp") == [
                "keyword:class", "keyword:int", "variable:v", "keyword:int", "keyword:void", "function:f",
                "selfReference:this", "variable:v",
            ]
        )
    }

    @Test("C#: `///` doc comments, attributes as metadata, escapes")
    func csharp() throws {
        let code = """
            /// <summary>Loads a user.</summary>
            [Obsolete("Use LoadAsync")]
            public User Load(int id) => repo.Find(id, "\\t");

            """
        #expect(
            try spans(code, "a.cs") == [
                "docComment.i:/// <summary>Loads a user.</summary>", "metadata:Obsolete", "string:\"Use LoadAsync\"",
                "keyword:public", "function:Load", "keyword:int", "string:\"", "keyword:\\t", "string:\"",
            ]
        )
    }

    @Test("Ruby: instance, class and global variables, constants in italic, a class name plain, escapes")
    func ruby() throws {
        let code = """
            class User
              MAX = 3
              def initialize(name)
                @name = name; @@count = 1; $debug = Foo::BAR
                puts "Hi\\n", 'a\\n'
              end
            end

            """
        #expect(
            try spans(code, "a.rb") == [
                "keyword:class", "variable.i:MAX", "number:3", "keyword:def", "function:initialize",
                "variable:@name", "variable:@@count", "number:1", "variable:$debug", "variable.i:BAR",
                "string:\"Hi", "keyword:\\n", "string:\"", "string:'a\\n'", "keyword:end", "keyword:end",
            ]
        )
    }

    @Test("Lua: the shebang, `<const>` and escapes")
    func lua() throws {
        let code = "#!/usr/bin/env lua\nlocal LIMIT <const> = 10\nreturn io.open(p, \"r\\n\")\n"
        #expect(
            try spans(code, "a.lua") == [
                "comment:#!/usr/bin/env lua", "keyword:local", "keyword:<const>", "number:10", "keyword:return",
                "string:\"r", "keyword:\\n", "string:\"",
            ]
        )
    }

    @Test("Dockerfile: escapes in a string are keywords")
    func dockerfile() throws {
        #expect(
            try spans("LABEL a=\"x\\\"y\"\n", "Dockerfile") == [
                "keyword:LABEL", "keyword:a", "string:\"x", "keyword:\\\"", "string:y\"",
            ]
        )
    }
}
