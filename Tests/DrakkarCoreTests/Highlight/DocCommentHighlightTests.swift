import Foundation
import Testing

@testable import DrakkarCore

/// Doc comments parsed by their own grammars — PHPDoc, JSDoc, Javadoc — and TODO in every comment.
@Suite struct DocCommentHighlightTests {
    /// Token texts with their roles, and after a dot the styles beyond the role's own: what the query
    /// added and what the doc comment around passes on.
    private func spans(_ text: String, _ path: String) throws -> [String] {
        let language = try #require(SyntaxLanguage.forPath(path))
        let source = text as NSString
        return SyntaxHighlighter.tokens(in: text, language: language).map { token in
            let added = token.style.subtracting(token.role.style)
            let styles = [(SyntaxStyle.italic, ".italic"), (.bold, ".bold"), (.underline, ".underline")]
                .filter { added.contains($0.0) }.map(\.1).joined()
            let range = NSRange(location: token.range.lowerBound, length: token.range.count)
            return "\(token.role)\(styles):\(source.substring(with: range))"
        }
    }

    @Test("The languages only injections use compile, and no file or fence names them")
    func injectedLanguages() throws {
        for language in SyntaxLanguage.injectedOnly {
            let grammar = try #require(language.grammar)
            try grammar.compile()
            #expect(grammar.queries != nil, "\(language.name)")
            #expect(SyntaxLanguage.forFenceTag(language.name) == nil, "\(language.name)")
            #expect(SyntaxLanguage.forInjection(language.name) == language)
        }
        #expect(SyntaxLanguage.forInjection("html") == .html)
    }

    @Test("PHPDoc: tags, types in the text's colour, $names and templates, all in the comment's italic")
    func phpdoc() throws {
        let code = """
            <?php
            /**
             * Resolves the service class.
             * @param Shop|string $shopOrType The shop or its type
             * @template T
             * @return class-string<T>
             * @method static Job make(int $id)
             */
            """
        #expect(
            try spans(code, "JobUtils.php") == [
                "keyword:<?php", "docComment:/**\n * Resolves the service class.\n * ",
                "docTag:@param", "docComment: ", "text.italic:Shop|string", "docComment: ",
                "variable.italic:$shopOrType", "docComment: The shop or its type\n * ",
                "docTag:@template", "docComment: ", "docTemplate.italic:T", "docComment:\n * ",
                "docTag:@return", "docComment: ", "text.italic:class-string<", "docTemplate.italic:T", "text.italic:>",
                "docComment:\n * ",
                "docTag:@method", "docComment: ", "text.italic:static", "docComment: ", "text.italic:Job",
                "docComment: ", "function.italic:make", "docComment:(", "text.italic:int", "docComment: ",
                "variable.italic:$id", "docComment:)\n */",
            ]
        )
    }

    @Test("PHP: a plain block comment and a one-line /**/ are no doc comments")
    func phpPlainComments() throws {
        let code = "<?php\n/* @param int $x */\n/**/\n"
        #expect(try spans(code, "a.php") == ["keyword:<?php", "comment:/* @param int $x */", "comment:/**/"])
    }

    @Test("JSDoc in JavaScript, TypeScript and TSX: tags and the {type} after one")
    func jsdoc() throws {
        let code = """
            /**
             * @param {string} name The user name
             * @returns {User}
             */
            function load(name) {}
            """
        for path in ["a.js", "a.ts", "a.tsx"] {
            #expect(
                try spans(code, path) == [
                    "docComment:/**\n * ", "docTag:@param", "docComment: ", "docTagValue.italic:{string}",
                    "docComment: name The user name\n * ", "docTag:@returns", "docComment: ",
                    "docTagValue.italic:{User}", "docComment:\n */", "keyword:function", "function:load",
                ],
                "\(path)"
            )
        }
    }

    /// On its own, without a doc comment around it to pass on its italic.
    @Test("Javadoc: tags, inline ones too, a parameter's name as the tag's value, the HTML of its text")
    func javadoc() {
        let code = "/**\n * Loads a <b>user</b>, see {@link Repo}.\n * @param id the user id\n */" as NSString
        let spans = SyntaxHighlighter.tokens(in: code as String, language: .javadoc).map { token in
            let range = NSRange(location: token.range.lowerBound, length: token.range.count)
            return "\(token.role):\(code.substring(with: range))"
        }
        #expect(spans == ["docMarkup:<b>", "docMarkup:</b>", "docTag:@link", "docTag:@param", "docTagValue:id"])
    }

    @Test("Java: Javadoc in a /** */ comment, in the comment's italic")
    func javaJavadoc() throws {
        let code = "/**\n * @param id the user id\n */\nclass A {}\n"
        let spans = try spans(code, "A.java")
        #expect(
            spans == [
                "docComment:/**\n * ", "docTag:@param", "docComment: ", "docTagValue.italic:id",
                "docComment: the user id\n */", "keyword:class",
            ]
        )
    }

    @Test("TODO and FIXME in any comment, from the word to the end of the line or the comment")
    func todo() throws {
        #expect(
            try spans("x = 1  # TODO: retry on failure\ny = \"TODO\"  # todos, mastodon\n", "a.py") == [
                "number:1", "comment:# ", "todo:TODO: retry on failure", "string:\"TODO\"", "comment:# todos, mastodon",
            ]
        )
        #expect(
            try spans("/* fixme later */ run(); // Fixme(bob): x\n", "a.js") == [
                "comment:/* ", "todo:fixme later */", "function:run", "keyword:;", "comment:// ", "todo:Fixme(bob): x",
            ]
        )
        #expect(
            try spans("<?php\n/**\n * TODO: cache it\n * @param int $x\n */\n", "a.php") == [
                "keyword:<?php", "docComment:/**\n * ", "todo:TODO: cache it", "docComment:\n * ", "docTag:@param",
                "docComment: ", "text.italic:int", "docComment: ", "variable.italic:$x", "docComment:\n */",
            ]
        )
        #expect(
            try spans("<!-- TODO: drop -->\n<p>TODO</p>\n", "a.html") == [
                "comment:<!-- ", "todo:TODO: drop -->", "markupTag:<p>", "markupTag:</p>",
            ]
        )
    }
}
