import Foundation
import SwiftTreeSitter
import Testing

@testable import DrakkarCore

/// Holds Drakkar's colouring against the grammars' own highlight queries.
///
/// The upstream queries colour differently — calls as definitions, every identifier as a variable — so they are
/// not used, but what they colour is what a language has to colour. On each fixture the test runs the upstream
/// query and lists the nodes it paints that Drakkar leaves plain, as `kind @capture`. What Darcula leaves plain
/// on purpose is in ``deliberatelyPlain``; anything else is a gap, like `<?php` without a colour once was.
struct UpstreamCoverageTests {
    @Test("Every language colours what its grammar's own highlight query does, but what Darcula leaves plain")
    func upstreamCoverage() throws {
        var gaps: [String: Set<String>] = [:]
        for (language, text) in UpstreamCoverageFixtures.sources {
            try collectGaps(in: text, language: language, into: &gaps)
        }
        for name in Self.checked {
            guard Self.upstream[name] != nil else {
                Issue.record("\(name): no upstream highlight query to compare with")
                continue
            }
            guard let found = gaps[name] else {
                Issue.record("\(name): no fixture reaches it")
                continue
            }
            let plain = Self.deliberatelyPlain[name] ?? []
            let missed = found.filter { gap in !plain.contains { Self.entry($0, matches: gap) } }
            if !missed.isEmpty {
                Issue.record("\(name) leaves plain what upstream colours:\n\(missed.sorted().joined(separator: "\n"))")
            }
            let stale = plain.filter { entry in !found.contains { Self.entry(entry, matches: $0) } }
            if !stale.isEmpty {
                Issue.record(
                    "\(name): deliberatelyPlain entries no gap needs:\n\(stale.sorted().joined(separator: "\n"))"
                )
            }
        }
    }

    /// Languages compared: those of files coloured by a grammar, and the injected ones with an upstream query.
    ///
    /// PHPDoc has none upstream, and the doc comments' HTML is HTML's grammar with tags only.
    private static let checked: [String] =
        SyntaxLanguage.all.filter { $0.grammar != nil }.map(\.name) + ["markdown_inline", "jsdoc", "javadoc"]

    /// Upstream highlight queries by language, relative to `ThirdParty/tree-sitter`, in the order the grammars
    /// inherit them: an earlier file's pattern wins a node, as in tree-sitter's highlighter.
    /// `highlights-params.scm` names JavaScript's parameter nodes, which TypeScript does not have.
    private static let upstream: [String: [String]] = [
        "python": ["tree-sitter-python/queries/highlights.scm"],
        "swift": ["tree-sitter-swift/queries/highlights.scm"],
        "javascript": [
            "tree-sitter-javascript/queries/highlights.scm",
            "tree-sitter-javascript/queries/highlights-jsx.scm",
            "tree-sitter-javascript/queries/highlights-params.scm",
        ],
        "typescript": [
            "tree-sitter-javascript/queries/highlights.scm",
            "tree-sitter-typescript/queries/highlights.scm",
        ],
        "tsx": [
            "tree-sitter-javascript/queries/highlights.scm",
            "tree-sitter-javascript/queries/highlights-jsx.scm",
            "tree-sitter-typescript/queries/highlights.scm",
        ],
        "go": ["tree-sitter-go/queries/highlights.scm"],
        "rust": ["tree-sitter-rust/queries/highlights.scm"],
        "php": ["tree-sitter-php/queries/highlights.scm"],
        "ruby": ["tree-sitter-ruby/queries/highlights.scm"],
        "java": ["tree-sitter-java/queries/highlights.scm"],
        "kotlin": ["tree-sitter-kotlin/queries/highlights.scm"],
        "c": ["tree-sitter-c/queries/highlights.scm"],
        "cpp": ["tree-sitter-c/queries/highlights.scm", "tree-sitter-cpp/queries/highlights.scm"],
        "csharp": ["tree-sitter-c-sharp/queries/highlights.scm"],
        "shell": ["tree-sitter-bash/queries/highlights.scm"],
        "dockerfile": ["tree-sitter-dockerfile/queries/highlights.scm"],
        "make": ["tree-sitter-make/queries/highlights.scm"],
        "lua": ["tree-sitter-lua/queries/highlights.scm"],
        "sql": ["tree-sitter-sql/queries/highlights.scm"],
        "json": ["tree-sitter-json/queries/highlights.scm"],
        "yaml": ["tree-sitter-yaml/queries/highlights.scm"],
        "toml": ["tree-sitter-toml/queries/highlights.scm"],
        "html": ["tree-sitter-html/queries/highlights.scm"],
        "css": ["tree-sitter-css/queries/highlights.scm"],
        "markdown": ["tree-sitter-markdown/tree-sitter-markdown/queries/highlights.scm"],
        "markdown_inline": ["tree-sitter-markdown/tree-sitter-markdown-inline/queries/highlights.scm"],
        "jsdoc": ["tree-sitter-jsdoc/queries/highlights.scm"],
        "javadoc": ["tree-sitter-javadoc/queries/highlights.scm"],
    ]

    /// What Darcula leaves plain where the upstream query colours it, by language.
    ///
    /// An entry is `kind @capture`, an anonymous kind in quotes, `*` for any kind. Each entry says why; a gap that is not here fails the test, and so does
    /// an entry no gap needs any more.
    static let deliberatelyPlain: [String: [String]] = [
        "python": operators + [
            // f-string braces go with the plain code in them.
            #""{" @punctuation.special"#, #""}" @punctuation.special"#,
            "interpolation @embedded",  // the code of an f-string is plain code
            "identifier @variable",  // variables and calls are plain outside PHP and JavaScript
        ],
        "swift": operators + brackets + delimiters + [
            #""?" @keyword.conditional.ternary"#,  // an operator
            // No node holds `#selector` or `#warning` alone: painting the node would colour its argument too.
            "diagnostic @function.macro", "key_path_string_expression @function.macro",
            "selector_expression @function.macro",
            "raw_str_interpolation_start @punctuation.special",  // `\#(` goes with the plain code it opens
            "simple_identifier @variable",  // variables and calls are plain outside PHP and JavaScript
            "statement_label @label",  // a label is plain, but in Rust
            "type_identifier @type",  // a type's name is plain in Darcula
            "wildcard_pattern @character.special",  // `_` is plain
        ],
        "javascript": operators + brackets + javascript + [
            // A destructured parameter is a local variable.
            "shorthand_property_identifier_pattern @variable.parameter"
        ],
        "typescript": operators + brackets + javascript + [
            // A type's name is plain; a type parameter's use, `name: T`, is not told from a type's
            // without scopes: `#eq?` between two captures always holds in SwiftTreeSitter.
            "type_identifier @type"
        ],
        "tsx": operators + brackets + javascript + ["type_identifier @type"],  // as in TypeScript
        "go": operators + [
            // A method call is plain; a call of a package's function, `fmt.Printf`, reads as one without the imports.
            "field_identifier @function.method",
            // Variables are plain; a constant's use and the package of `fmt.Printf` are not told without scopes.
            "identifier @variable",
            "type_identifier @type",  // a type's own name where it is declared; its references are coloured
        ],
        "rust": operators + brackets + [
            // Only `;` and `,` are coloured.
            #""." @punctuation.delimiter"#, #"":" @punctuation.delimiter"#, #""::" @punctuation.delimiter"#,
            #""!" @function.macro"#, "identifier @function.macro",  // a macro call is plain, `println!` too
            "field_identifier @property",  // method calls are plain
            "identifier @function",  // calls are plain
            "identifier @constructor",  // enum variants and types are plain
            "identifier @variable.parameter",  // parameters are plain outside PHP
            "type_identifier @type",  // a type's name is plain in Darcula
        ],
        "php": [
            "name @constructor", "name @type", "named_type @type",  // a class's name is plain
            "name @module",  // a namespace is plain
            // A backtick command is painted green on grey, a background no role has.
            "string_content @string",
        ],
        "ruby": operators + brackets + delimiters + [
            ##""#{" @punctuation.special"##, #""}" @punctuation.special"#,  // go with the plain code they hold
            "interpolation @embedded",  // the code of a string is plain code
            "constant @constructor",  // a class's name is plain; a constant in capitals is italic
            "identifier @variable",  // variables and calls are plain
            // Symbols stay plain, as the Ruby highlighter test holds.
            "simple_symbol @string.special.symbol", "hash_key_symbol @string.special.symbol",
            "delimited_symbol @string.special.symbol",
        ],
        "java": [
            "identifier @variable",  // variables and calls are plain, a class's name too
            "type_identifier @type",  // a type's name is plain in Darcula
        ],
        "kotlin": operators + brackets + delimiters + [
            "label @label",  // a label is plain, but in Rust
            "simple_identifier @variable",  // variables and calls are plain
            "type_identifier @type",  // a type's name is plain in Darcula
        ],
        "c": operators + [
            "* @delimiter",  // `;` is a keyword only in PHP, JavaScript, Go, Rust, Java, JSON and CSS
            "field_identifier @property",  // a call through a field is a call, plain
            "identifier @variable",  // variables and calls are plain
            "statement_identifier @label",  // a label is plain, but in Rust
            "type_identifier @type",  // a type's name is plain in Darcula
        ],
        "cpp": operators + [
            "* @delimiter",  // `;` is a keyword only in PHP, JavaScript, Go, Rust, Java, JSON and CSS
            "field_identifier @property",  // method calls are plain
            "identifier @variable",  // variables and calls are plain
            "namespace_identifier @type", "type_identifier @type",  // a type's or namespace's name is plain
            "statement_identifier @label",  // a label is plain, but in Rust
        ],
        "csharp": operators + brackets + delimiters + [
            "identifier @variable"  // variables, calls and type names are plain
        ],
        "shell": operators + [
            "expansion @embedded", "variable_name @property",  // a variable is plain, `${HOME}` too
            "word @constant",  // a command's arguments are plain
            "file_descriptor @number",  // the `2` of `2>` goes with the plain redirection
        ],
        "dockerfile": operators,
        "make": operators + brackets + delimiters + [
            // Make keeps its colours from before Darcula: recipes, prerequisites and `$` are plain.
            #""$" @punctuation.special"#, "raw_text @string", "text @string", "word @clean",
        ],
        "lua": operators + brackets + delimiters + [
            "identifier @variable",  // variables and calls are plain
            "label_statement @label",  // a label is plain, but in Rust
            "vararg_expression @constant",  // `...` reads as punctuation
        ],
        "sql": operators + brackets + delimiters + [
            // SQL keeps its colours from before Darcula: names of tables, columns and functions are plain, `$1` too.
            "identifier @field", "identifier @type", "identifier @variable", "parameter @parameter",
        ],
        "yaml": brackets + delimiters + [
            #""---" @punctuation.special"#, #""..." @punctuation.special"#,  // document markers are plain
            "string_scalar @string",  // an unquoted value is plain in YAML, a quoted one a string
            "tag @type", "tag_directive @attribute", "yaml_directive @attribute",  // the draft gives tags no colour
        ],
        "toml": operators + brackets + delimiters + [
            "bare_key @type", "quoted_key @string",  // TOML is not in the Darcula draft: keys stay plain as before
        ],
        "css": operators + brackets + [
            #"":" @punctuation.delimiter"#,  // the colon after a property is plain; `;` and `,` are keywords
            "namespace_name @property",  // `@namespace svg` names a prefix, plain
        ],
        "markdown": [
            "link_label @text.reference"  // a reference's label is plain: the draft colours a link's text and address
        ],
        "markdown_inline": delimiters + [
            "backslash_escape @string.escape", "hard_line_break @string.escape",  // plain text
            "image_description @text.reference",  // an image's description is plain text
            "link_label @text.reference",  // a reference's label is plain: the draft colours a link's text and address
            // `[faq]` is a link only with its definition elsewhere, which the inline grammar does not see.
            "link_text @text.reference",
        ],
        "javadoc": operators + brackets + delimiters + [
            // Only a parameter's name is the tag's value in the draft; references and literals stay in the comment.
            "identifier @variable", "code @markup.raw", "string_literal @string", "indexword @string",
            "integral_type @type.builtin", "system_property @property",
        ],
    ]

    /// Operators keep the text's colour in Darcula.
    private static let operators = ["* @operator"]
    /// Brackets keep the text's colour in Darcula.
    private static let brackets = ["* @punctuation.bracket"]
    /// `;` and `,` are keywords only in PHP, JavaScript, Go, Rust, Java, JSON and CSS, and `,` in Python.
    private static let delimiters = ["* @punctuation.delimiter"]
    /// What JavaScript, TypeScript and TSX leave plain alike.
    private static let javascript = [
        #""${" @punctuation.special"#, "template_substitution @embedded",  // the code of a template is plain code
        #""." @punctuation.delimiter"#, "optional_chain @punctuation.delimiter",  // only `;` and `,` are keywords
        #""target" @keyword"#,  // the `target` of `new.target` reads as a property
        // A local variable is plain; a global one is bold italic, which needs the language server's scopes.
        "identifier @variable",
        "shorthand_property_identifier @constant",  // `{ DEBUG }` is the variable it names
    ]

    /// Captures of the Neovim style that mark spelling or concealment, not a colour.
    private static let notPaints: Set<String> = ["spell", "nospell", "conceal"]

    /// Whether a `deliberatelyPlain` entry covers a gap: the same pair, or the same capture of any kind.
    private static func entry(_ entry: String, matches gap: String) -> Bool {
        guard entry.hasPrefix("* @") else { return entry == gap }
        return gap.hasSuffix(" " + entry.dropFirst(2))
    }

    /// The folder of the vendored grammars, found from this file.
    private static let grammars = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appending(path: "ThirdParty/tree-sitter")

    /// Adds the gaps of `text` in `language` to `gaps`, and those of the injected-only languages inside it.
    private func collectGaps(in text: String, language: SyntaxLanguage, into gaps: inout [String: Set<String>])
        throws
    {
        let grammar = try #require(language.grammar, "\(language.name)")
        let source = SourceText(text as NSString)
        let parser = Parser()
        let tree = try #require(SyntaxLayer.parse(source, language: language, ranges: nil, parser: parser))
        var painted = [Bool](repeating: false, count: source.length)
        for token in SyntaxHighlighter.tokens(in: text, language: language) {
            for index in token.range { painted[index] = true }
        }
        let painting = Painting(source: source, painted: painted)
        try collectGaps(tree, language: language, grammar: grammar, painting: painting, into: &gaps)
    }

    /// A fixture's text and which of its characters our highlighter colours.
    private struct Painting {
        let source: SourceText
        let painted: [Bool]
    }

    /// The node an upstream pattern paints, by the earliest pattern that captures it.
    private struct Winner {
        let pattern: Int
        let node: Node
        let capture: String
    }

    private func collectGaps(
        _ tree: MutableTree,
        language: SyntaxLanguage,
        grammar: Grammar,
        painting: Painting,
        into gaps: inout [String: Set<String>]
    ) throws {
        let source = painting.source
        let root = try #require(tree.rootNode)
        #expect(!root.hasError, "\(language.name): the fixture does not parse whole")
        gaps[language.name, default: []].formUnion(
            try upstreamGaps(root: root, tree: tree, language: language, grammar: grammar, painting: painting)
        )
        guard let queries = grammar.queries else { return }
        let window = 0..<source.length
        for injection in SyntaxLayer.injections(queries, root: root, tree: tree, source: source, window: window)
        where SyntaxLanguage.injectedOnly.contains(injection.language) && Self.upstream[injection.language.name] != nil
        {
            let parser = Parser()
            guard let inner = injection.language.grammar,
                let child = SyntaxLayer.parse(
                    source,
                    language: injection.language,
                    ranges: injection.ranges,
                    parser: parser
                )
            else { continue }
            try collectGaps(child, language: injection.language, grammar: inner, painting: painting, into: &gaps)
        }
    }

    /// Finds the nodes the upstream query paints and `painting` leaves wholly plain, as `kind @capture`.
    ///
    /// Of the captures of one node the earliest pattern's counts, the one tree-sitter's highlighter would paint.
    private func upstreamGaps(
        root: Node,
        tree: MutableTree,
        language: SyntaxLanguage,
        grammar: Grammar,
        painting: Painting
    ) throws -> Set<String> {
        let source = painting.source
        guard let files = Self.upstream[language.name] else { return [] }
        var text = ""
        for file in files {
            let url = Self.grammars.appending(path: file)
            guard let contents = try? String(contentsOf: url, encoding: .utf8) else {
                Issue.record("\(language.name): no upstream query at \(url.path(percentEncoded: false))")
                return []
            }
            text += contents + "\n"
        }
        let query = try Query(language: grammar.language, data: Data(text.utf8))
        let context = Predicate.Context(textProvider: { range, _ in source.text(in: range) })
        var winners: [UInt: Winner] = [:]
        let cursor = query.execute(node: root, in: tree)
        while let match = cursor.next() {
            guard match.predicates.isEmpty || match.allowed(in: context) else { continue }
            for capture in match.captures {
                guard let name = capture.name, !name.hasPrefix("_"), !Self.notPaints.contains(name) else { continue }
                if let winner = winners[capture.node.id], winner.pattern <= match.patternIndex { continue }
                winners[capture.node.id] = Winner(pattern: match.patternIndex, node: capture.node, capture: name)
            }
        }
        var gaps: Set<String> = []
        for winner in winners.values {
            let range = winner.node.range
            guard winner.capture != "none", range.length > 0,
                !painting.painted[range.location..<NSMaxRange(range)].contains(true)
            else { continue }
            let type = winner.node.nodeType ?? "?"
            let kind = winner.node.isNamed ? type : "\"\(type)\""
            gaps.insert("\(kind) @\(winner.capture)")
        }
        return gaps
    }
}
