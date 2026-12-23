import Foundation
import SwiftTreeSitter
import Synchronization
import TreeSitterBash
import TreeSitterC
import TreeSitterCPP
import TreeSitterCSS
import TreeSitterCSharp
import TreeSitterDockerfile
import TreeSitterGo
import TreeSitterHTML
import TreeSitterJSDoc
import TreeSitterJSON
import TreeSitterJava
import TreeSitterJavaScript
import TreeSitterJavadoc
import TreeSitterKotlin
import TreeSitterLua
import TreeSitterMake
import TreeSitterMarkdown
import TreeSitterMarkdownInline
import TreeSitterPHP
import TreeSitterPHPDoc
import TreeSitterPython
import TreeSitterRuby
import TreeSitterRust
import TreeSitterSql
import TreeSitterSwift
import TreeSitterTOML
import TreeSitterTSX
import TreeSitterTypeScript
import TreeSitterYAML

/// A language Drakkar colours: its tree-sitter grammar and the queries that map its syntax onto
/// ``SyntaxRole``s, or a painter of its lines.
package struct SyntaxLanguage: Sendable, Hashable {
    package let name: String
    /// File name suffixes, lower-case, `.blade.php` style compounds allowed.
    package let extensions: [String]
    /// Starts of file names that mean this language whatever follows, lower-case: `.env.` for `.env.local`.
    let namePrefixes: [String]
    /// Info strings of fenced code blocks that mean this language besides its name: `py`, `sh`.
    let fenceAliases: [String]
    let colouring: Colouring

    /// The grammar of a language coloured by a parse; `nil` for one coloured line by line.
    var grammar: Grammar? {
        if case .grammar(let grammar) = colouring { grammar } else { nil }
    }

    package static func == (lhs: SyntaxLanguage, rhs: SyntaxLanguage) -> Bool {
        lhs.name == rhs.name
    }

    package func hash(into hasher: inout Hasher) {
        hasher.combine(name)
    }

    /// Finds the language of a file by its name; `nil` when it is not one Drakkar colours.
    package static func forPath(_ path: String) -> SyntaxLanguage? {
        let name = (path as NSString).lastPathComponent.lowercased()
        var best: (length: Int, language: SyntaxLanguage)?
        for language in all {
            for suffix in language.extensions where name.hasSuffix(suffix) && suffix.count > best?.length ?? 0 {
                best = (suffix.count, language)
            }
        }
        return best?.language ?? all.first { $0.namePrefixes.contains(where: name.hasPrefix) }
    }

    /// Finds the language of a fenced Markdown code block by its info string: `python`, `ts`, `sh`.
    package static func forFenceTag(_ tag: String) -> SyntaxLanguage? {
        let key = tag.lowercased()
        return all.first { $0.name == key || $0.fenceAliases.contains(key) }
    }

    /// Every language a file or a fenced code block can be coloured as.
    package static let all: [SyntaxLanguage] = [
        python, swift, javascript, typescript, tsx, go, rust, php, ruby, java, kotlin, c, cpp, csharp, shell, dotenv,
        dockerfile, make, lua, sql, json, yaml, toml, html, css, markdown,
    ]
}

/// How a language is coloured.
enum Colouring: Sendable {
    /// By a tree-sitter parse and the queries over it.
    case grammar(Grammar)
    /// Each line on its own, without a parse: for a format whose lines a grammar would split wrongly,
    /// as bash splits a `.env` value at `|`.
    case lines(LinePainter)
}

/// Paints one line, given as its units without the line break and indexed as in the whole text.
typealias LinePainter = @Sendable (_ line: ArraySlice<UInt16>, _ canvas: inout RoleCanvas) -> Void

/// A tree-sitter grammar with the queries that colour it, compiled on first use.
final class Grammar: Sendable {
    let language: Language
    private let highlightSource: String
    private let injectionSource: String?
    private let combinedSource: String?
    private let compiled = LazyQueries()

    init(
        _ language: OpaquePointer,
        highlights: String,
        injections: String? = nil,
        combinedInjections: String? = nil
    ) {
        self.language = Language(language)
        highlightSource = highlights
        injectionSource = injections
        combinedSource = combinedInjections
    }

    /// The compiled queries; `nil` when a query does not fit the grammar, which the tests rule out.
    var queries: GrammarQueries? {
        compiled.value {
            try? GrammarQueries(
                highlights: Query(language: language, data: Data(highlightSource.utf8)),
                injections: injectionSource.map { try Query(language: language, data: Data($0.utf8)) },
                combinedInjections: combinedSource.map { try Query(language: language, data: Data($0.utf8)) }
            )
        }
    }

    /// Compiles the queries and throws the first error, for tests.
    func compile() throws {
        for source in [highlightSource, injectionSource, combinedSource].compactMap(\.self) {
            _ = try Query(language: language, data: Data(source.utf8))
        }
    }
}

/// The compiled queries of a grammar, with each highlight capture resolved to what it paints.
struct GrammarQueries: Sendable {
    let highlights: Query
    /// Code of other languages, each match parsed on its own: only the matches near an edit are read.
    let injections: Query?
    /// Code of other languages, all the matches of a pattern parsed as one document: the HTML around PHP.
    ///
    /// Read over the whole tree, and a match makes an edit anywhere recolour the whole text.
    let combinedInjections: Query?
    /// By capture index: what a capture paints, `nil` for a helper capture that only predicates read.
    let paints: [CapturePaint?]
    /// Some capture is `@plain`: it takes code back to plain, the host's colour too.
    let paintsPlain: Bool

    init(highlights: Query, injections: Query?, combinedInjections: Query?) {
        self.highlights = highlights
        self.injections = injections
        self.combinedInjections = combinedInjections
        paints = (0..<highlights.captureCount).map { index in
            highlights.captureName(for: index).flatMap(Self.paint(forCapture:))
        }
        paintsPlain = paints.contains { $0 != nil && $0?.role == nil }
    }

    /// What a capture named `role[.style…]` paints — `@variable.italic` — or `@plain`; `nil` for any other name.
    static func paint(forCapture name: String) -> CapturePaint? {
        let parts = name.split(separator: ".").map(String.init)
        guard let first = parts.first else { return nil }
        if first == "plain" { return parts.count == 1 ? CapturePaint(role: nil, style: []) : nil }
        guard let role = SyntaxRole.allCases.first(where: { $0.name == first }) else { return nil }
        var style = role.style
        for part in parts.dropFirst() {
            guard let added = SyntaxStyle(name: part) else { return nil }
            style.insert(added)
        }
        return CapturePaint(role: role, style: style)
    }
}

/// What a highlight capture paints: a role in a style, or plain with no role.
struct CapturePaint: Sendable, Hashable {
    let role: SyntaxRole?
    let style: SyntaxStyle
}

/// Queries compiled once, on whichever thread asks first.
private final class LazyQueries: Sendable {
    private let state = Mutex<(done: Bool, queries: GrammarQueries?)>((false, nil))

    func value(_ make: () -> GrammarQueries?) -> GrammarQueries? {
        state.withLock { state in
            if !state.done { state = (true, make()) }
            return state.queries
        }
    }
}

// MARK: - Languages

extension SyntaxLanguage {
    init(
        _ name: String,
        _ extensions: [String],
        aliases: [String] = [],
        prefixes: [String] = [],
        grammar: OpaquePointer,
        highlights: String,
        injections: String? = nil,
        combinedInjections: String? = nil
    ) {
        self.name = name
        self.extensions = extensions
        fenceAliases = aliases
        namePrefixes = prefixes
        colouring = .grammar(
            Grammar(grammar, highlights: highlights, injections: injections, combinedInjections: combinedInjections)
        )
    }

    private init(_ name: String, _ extensions: [String], prefixes: [String] = [], lines: @escaping LinePainter) {
        self.name = name
        self.extensions = extensions
        fenceAliases = []
        namePrefixes = prefixes
        colouring = .lines(lines)
    }

    static let python = SyntaxLanguage(
        "python",
        [".py", ".pyi", ".pyw"],
        aliases: ["py"],
        grammar: tree_sitter_python(),
        highlights: SyntaxQueries.python
    )
    static let swift = SyntaxLanguage(
        "swift",
        [".swift"],
        grammar: tree_sitter_swift(),
        highlights: SyntaxQueries.swift
    )
    static let javascript = SyntaxLanguage(
        "javascript",
        [".js", ".jsx", ".mjs", ".cjs"],
        aliases: ["js", "jsx", "mjs", "cjs", "node"],
        grammar: tree_sitter_javascript(),
        highlights: SyntaxQueries.javascript,
        injections: SyntaxQueries.javascriptInjections
    )
    static let typescript = SyntaxLanguage(
        "typescript",
        [".ts", ".mts", ".cts"],
        aliases: ["ts", "mts", "cts"],
        grammar: tree_sitter_typescript(),
        highlights: SyntaxQueries.typescript,
        injections: SyntaxQueries.javascriptInjections
    )
    static let tsx = SyntaxLanguage(
        "tsx",
        [".tsx"],
        grammar: tree_sitter_tsx(),
        highlights: SyntaxQueries.tsx,
        injections: SyntaxQueries.javascriptInjections
    )
    static let go = SyntaxLanguage(
        "go",
        [".go"],
        aliases: ["golang"],
        grammar: tree_sitter_go(),
        highlights: SyntaxQueries.go
    )
    static let rust = SyntaxLanguage(
        "rust",
        [".rs"],
        aliases: ["rs"],
        grammar: tree_sitter_rust(),
        highlights: SyntaxQueries.rust
    )
    static let php = SyntaxLanguage(
        "php",
        [".php", ".phtml", ".blade.php"],
        grammar: tree_sitter_php(),
        highlights: SyntaxQueries.php,
        injections: SyntaxQueries.phpInjections,
        combinedInjections: SyntaxQueries.phpHTML
    )
    static let ruby = SyntaxLanguage(
        "ruby",
        [".rb", ".rake", ".gemspec"],
        aliases: ["rb"],
        grammar: tree_sitter_ruby(),
        highlights: SyntaxQueries.ruby
    )
    static let java = SyntaxLanguage(
        "java",
        [".java"],
        grammar: tree_sitter_java(),
        highlights: SyntaxQueries.java,
        injections: SyntaxQueries.javaInjections
    )
    static let kotlin = SyntaxLanguage(
        "kotlin",
        [".kt", ".kts"],
        aliases: ["kt", "kts"],
        grammar: tree_sitter_kotlin(),
        highlights: SyntaxQueries.kotlin
    )
    static let c = SyntaxLanguage(
        "c",
        [".c", ".h", ".m"],
        aliases: ["h", "objc"],
        grammar: tree_sitter_c(),
        highlights: SyntaxQueries.c
    )
    static let cpp = SyntaxLanguage(
        "cpp",
        [".cc", ".cpp", ".cxx", ".c++", ".hpp", ".hh", ".hxx", ".h++", ".ipp", ".mm"],
        aliases: ["c++", "cc", "cxx", "hpp", "objc++", "objective-c++"],
        grammar: tree_sitter_cpp(),
        highlights: SyntaxQueries.cpp
    )
    static let csharp = SyntaxLanguage(
        "csharp",
        [".cs"],
        aliases: ["cs", "c#"],
        grammar: tree_sitter_c_sharp(),
        highlights: SyntaxQueries.csharp
    )
    static let shell = SyntaxLanguage(
        "shell",
        [".sh", ".bash", ".zsh"],
        aliases: ["sh", "bash", "zsh", "shellscript"],
        grammar: tree_sitter_bash(),
        highlights: SyntaxQueries.shell
    )
    static let dotenv = SyntaxLanguage("dotenv", [".env"], prefixes: [".env."], lines: DotenvLine.paint)
    // A whole file name is a suffix too: `dockerfile` takes `Dockerfile` and `app.dockerfile`.
    static let dockerfile = SyntaxLanguage(
        "dockerfile",
        ["dockerfile", "containerfile"],
        aliases: ["docker"],
        prefixes: ["dockerfile."],
        grammar: tree_sitter_dockerfile(),
        highlights: SyntaxQueries.dockerfile,
        injections: SyntaxQueries.dockerfileInjections
    )
    static let make = SyntaxLanguage(
        "make",
        ["makefile", ".mk", ".make"],
        aliases: ["makefile", "mk"],
        grammar: tree_sitter_make(),
        highlights: SyntaxQueries.make,
        injections: SyntaxQueries.makeInjections
    )
    static let lua = SyntaxLanguage(
        "lua",
        [".lua"],
        grammar: tree_sitter_lua(),
        highlights: SyntaxQueries.lua
    )
    static let sql = SyntaxLanguage(
        "sql",
        [".sql"],
        aliases: ["mysql", "postgresql", "psql", "sqlite"],
        grammar: tree_sitter_sql(),
        highlights: SyntaxQueries.sql
    )
    static let json = SyntaxLanguage(
        "json",
        [".json", ".jsonc", ".json5"],
        aliases: ["jsonc", "json5"],
        grammar: tree_sitter_json(),
        highlights: SyntaxQueries.json
    )
    static let yaml = SyntaxLanguage(
        "yaml",
        [".yaml", ".yml"],
        aliases: ["yml"],
        grammar: tree_sitter_yaml(),
        highlights: SyntaxQueries.yaml
    )
    static let toml = SyntaxLanguage(
        "toml",
        [".toml"],
        grammar: tree_sitter_toml(),
        highlights: SyntaxQueries.toml
    )
    static let html = SyntaxLanguage(
        "html",
        [".html", ".htm", ".xhtml"],
        aliases: ["htm", "xhtml"],
        grammar: tree_sitter_html(),
        highlights: SyntaxQueries.html,
        injections: SyntaxQueries.htmlInjections
    )
    static let css = SyntaxLanguage(
        "css",
        [".css"],
        grammar: tree_sitter_css(),
        highlights: SyntaxQueries.css
    )
    static let markdown = SyntaxLanguage(
        "markdown",
        [".md", ".markdown"],
        aliases: ["md"],
        grammar: tree_sitter_markdown(),
        highlights: SyntaxQueries.markdown,
        injections: SyntaxQueries.markdownInjections
    )
    /// Paragraph text of Markdown: emphasis, code spans, links.
    ///
    /// Only Markdown injects it; no file or fence tag names it.
    static let markdownInline = SyntaxLanguage(
        "markdown_inline",
        [],
        grammar: tree_sitter_markdown_inline(),
        highlights: SyntaxQueries.markdownInline
    )

    /// PHPDoc in a `/** */` comment of PHP.
    static let phpdoc = SyntaxLanguage(
        "phpdoc",
        [],
        grammar: tree_sitter_phpdoc(),
        highlights: SyntaxQueries.phpdoc
    )
    /// JSDoc in a `/** */` comment of JavaScript and TypeScript.
    static let jsdoc = SyntaxLanguage(
        "jsdoc",
        [],
        grammar: tree_sitter_jsdoc(),
        highlights: SyntaxQueries.jsdoc
    )
    /// Javadoc in a `/** */` comment of Java.
    static let javadoc = SyntaxLanguage(
        "javadoc",
        [],
        grammar: tree_sitter_javadoc(),
        highlights: SyntaxQueries.javadoc,
        injections: SyntaxQueries.javadocInjections
    )
    /// HTML in a doc comment: its tags only, in the doc markup colour.
    static let docHTML = SyntaxLanguage(
        "doc_html",
        [],
        grammar: tree_sitter_html(),
        highlights: SyntaxQueries.docHTML
    )

    /// The languages only injections use, by the name they give.
    static let injectedOnly: [SyntaxLanguage] = [markdownInline, phpdoc, jsdoc, javadoc, docHTML]

    /// The language an injection names: a fence tag, or a language only injections use.
    static func forInjection(_ name: String) -> SyntaxLanguage? {
        injectedOnly.first { $0.name == name } ?? forFenceTag(name)
    }
}

extension SyntaxLanguage {
    /// The language as people write it, for the status bar and notices: `Python`, `TypeScript`.
    package var displayName: String {
        let names = [
            "javascript": "JavaScript", "typescript": "TypeScript", "tsx": "TSX", "php": "PHP", "csharp": "C#",
            "sql": "SQL", "json": "JSON", "yaml": "YAML", "toml": "TOML", "c": "C", "cpp": "C++", "html": "HTML",
            "css": "CSS", "dotenv": ".env",
        ]
        return names[name] ?? name.prefix(1).uppercased() + name.dropFirst()
    }
}
