import Foundation
import Testing

@testable import DrakkarCore

/// Darcula's colours for JavaScript, TypeScript, Go, shell scripts, JSON, YAML and Markdown.
@Suite struct ScriptDataHighlightTests {
    /// Token texts with their roles and the styles they are drawn in: `function.i:load` is an italic function.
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

    @Test("JavaScript: calls, static ones in italic, properties, decorators, regex, escapes, `;` `,`, doc comments")
    func javascript() throws {
        let code = """
            #!/usr/bin/env node
            /** Loads. */
            @Injectable()
            export class Api {
              static limit = 1;
              #seen = 2;
              load(name) {
                return fetch(`/u/${name}`).then(parse);
              }
            }
            const re = /^\\d+$/g;
            Api.load("x\\n", {a: 1, f: () => 1});
            this.#seen; Math.PI; /* c */

            """
        #expect(
            try spans(code, "api.js") == [
                "comment:#!/usr/bin/env node", "docComment.i:/** Loads. */", "metadata:@Injectable",
                "keyword:export", "keyword:class", "keyword:static", "variable.i:limit", "number:1", "keyword:;",
                "variable:#seen", "number:2", "keyword:;", "function:load",
                "keyword:return", "function:fetch", "string:`/u/", "string:`", "function:then", "keyword:;",
                "keyword:const", "number:/^\\d+$/g", "keyword:;",
                "function.i:load", "string:\"x", "keyword:\\n", "string:\"", "keyword:,", "variable:a", "number:1",
                "keyword:,", "function:f", "number:1", "keyword:;",
                "selfReference:this", "variable:#seen", "keyword:;", "variable.i:PI", "keyword:;", "comment:/* c */",
            ]
        )
    }

    @Test("JavaScript: a decorator is metadata whole, a member decorator too; `/**/` is a plain comment")
    func javascriptDecorators() throws {
        #expect(
            try spans("@a.b @c.d() class K {} /**/", "k.js") == [
                "metadata:@a.b", "metadata:@c.d", "keyword:class", "comment:/**/",
            ]
        )
    }

    @Test("TypeScript: type parameters, static and instance fields, interface properties")
    func typescript() throws {
        let code = """
            interface User { name: string }
            class Api {
              static limit = 1;
              load<T>(name: T): T { return name }
            }

            """
        #expect(
            try spans(code, "api.ts") == [
                "keyword:interface", "variable:name", "keyword:string",
                "keyword:class", "keyword:static", "variable.i:limit", "number:1", "keyword:;",
                "function:load", "typeParameter:T", "keyword:return",
            ]
        )
    }

    @Test("JSX and TSX: tags and attributes in markup colours, a member tag whole")
    func jsx() throws {
        let code = #"const el = <Ctx.Provider kind="primary"><Button />Go</Ctx.Provider>;"#
        let expected = [
            "keyword:const", "markupTag:Ctx.Provider", "markupAttribute:kind", "string:\"primary\"",
            "markupTag:Button", "markupTag:Ctx.Provider", "keyword:;",
        ]
        #expect(try spans(code, "App.jsx") == expected)
        #expect(try spans(code, "App.tsx") == expected)
    }

    @Test("Go: receiver, type references, packages, calls of package functions, built-ins, constants, fields")
    func go() throws {
        let code = """
            package main

            import f "fmt"

            const MaxJobs = 8

            type Server struct { jobs int }

            func (s *Server) Start(ctx context.Context) error {
            \tn := len(s.jobs)
            \tf.Printf("%d jobs\\n", n); s.log(n)
            \tstop(Server{jobs: 1})
            \treturn nil
            }

            """
        #expect(
            try spans(code, "server.go") == [
                "keyword:package", "packageName:main", "keyword:import", "packageName:f", "string:\"fmt\"",
                "keyword:const", "variable.i:MaxJobs", "number:8",
                "keyword:type", "keyword:struct", "variable:jobs", "keyword:int",
                "keyword:func", "receiver:s", "typeReference:Server", "function:Start", "packageName:context",
                "typeReference:Context", "keyword:error",
                "keyword:len", "variable:jobs",
                "string:\"%d jobs", "keyword:\\n", "string:\"", "keyword:,", "keyword:;",
                "packageCall:stop", "typeReference:Server", "variable:jobs", "number:1",
                "keyword:return", "keyword:nil",
            ]
        )
    }

    @Test("Shell: command names, a bold shebang and heredoc markers, a later `#!` line is a plain comment")
    func shell() throws {
        let code = """
            #!/usr/bin/env bash
            set -e
            deploy() {
              git push origin "$1"
              cat <<EOF
            done
            EOF
            }
            #!not a shebang

            """
        #expect(
            try spans(code, "deploy.sh") == [
                "comment.b:#!/usr/bin/env bash", "keyword:set", "function:deploy", "shellCommand:git",
                "string:\"", "string:\"", "shellCommand:cat", "keyword.b:<<EOF", "string:done\n", "keyword.b:EOF",
                "comment:#!not a shebang",
            ]
        )
    }

    @Test("JSON: keys are variables, `:` `,` and escapes keywords")
    func json() throws {
        #expect(
            try spans(#"{"name": "a\tb", "tags": [1, null]}"#, "a.json") == [
                "variable:\"name\"", "keyword::", "string:\"a", "keyword:\\t", "string:b\"", "keyword:,",
                "variable:\"tags\"", "keyword::", "number:1", "keyword:,", "keyword:null",
            ]
        )
    }

    @Test("YAML: comments in the doc-comment colour, anchors and aliases as markup tags")
    func yaml() throws {
        let code = """
            # Build settings
            defaults: &base
              timeout: 30
            job:
              <<: *base

            """
        #expect(
            try spans(code, "ci.yml") == [
                "docComment.i:# Build settings", "keyword:defaults", "markupTag:&base", "keyword:timeout",
                "number:30", "keyword:job", "keyword:<<", "markupTag:*base",
            ]
        )
    }

    @Test("Markdown: markers as keywords, bold and italic text, links, the code block's language, quotes")
    func markdown() throws {
        let code = """
            ## Install
            Run **once**, *then* `x` [guide](docs/guide.md "t") <http://a>.
            ```sh
            make install
            ```
            > Note: macOS only.

            [ref]: http://x

            """
        #expect(
            try spans(code, "README.md") == [
                "keyword:## Install\n", "keyword:**", "text.b:once", "keyword:**", "keyword:*", "text.i:then",
                "keyword:*", "keyword:`", "string:x", "keyword:`", "hyperlink.u:guide", "function.i:docs/guide.md",
                "string:\"t\"", "hyperlink.u:<http://a>",
                "keyword:```", "variable.i:sh", "shellCommand:make", "keyword:```",
                "keyword:> ", "string:Note: macOS only.\n", "function.i:http://x",
            ]
        )
    }
}
