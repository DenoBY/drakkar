import Foundation

/// Lexical rules of one language for `SyntaxHighlighter`.
package struct SyntaxLanguage: Sendable, Hashable {
    /// How dunder-like names are coloured.
    package enum MagicNames: Sendable, Hashable {
        case none
        /// `__init__`: double underscores on both sides (Python).
        case dunder
        /// `__construct`, `__DIR__`: a double-underscore prefix (PHP).
        case doubleUnderscorePrefix
    }

    /// A string delimiter pair.
    package struct StringRule: Sendable, Hashable {
        var open: [UInt16]
        var close: [UInt16]
        /// Backslash escapes the next character.
        var escapes: Bool
        var multiline: Bool
        /// Opens code inside the string up to the matching `)`, Swift's `\(`; its quotes do not end the string.
        var interpolation: [UInt16]?

        package init(
            _ open: String,
            _ close: String? = nil,
            escapes: Bool = true,
            multiline: Bool = false,
            interpolation: String? = nil
        ) {
            self.open = Array(open.utf16)
            self.close = Array((close ?? open).utf16)
            self.escapes = escapes
            self.multiline = multiline
            self.interpolation = interpolation.map { Array($0.utf16) }
        }
    }

    package var name: String
    /// File name suffixes, lower-case, `.blade.php` style compounds allowed.
    package var extensions: [String]
    var lineComments: [[UInt16]] = []
    var blockComments: [(open: [UInt16], close: [UInt16])] = []
    var nestedBlockComments = false
    /// Longer delimiters first: `"""` must be tried before `"`.
    var strings: [StringRule] = []
    /// Identifiers right before a quote that belong to the string: Python `f"…"`, Rust `b"…"`.
    var stringPrefixes: Set<String> = []
    var keywords: Set<String> = []
    var caseInsensitiveKeywords = false
    /// Keywords after which the next name is a function being defined.
    var functionKeywords: Set<String> = []
    var selfWords: Set<String> = []
    var magic: MagicNames = .none
    /// Calls take `name=value` arguments (Python, Kotlin).
    var namedArguments = false
    /// Characters that start a word besides letters: `$` for PHP variables, `@` for Swift attributes.
    var identifierPrefixes: Set<UInt16> = []
    /// Word prefixes that make the word a keyword: Swift `@MainActor`, `#if`.
    var attributePrefixes: Set<UInt16> = []
    var hashCommentNeedsSpace = false
    var singleQuoteCharacters = false
    var receiverBeforeFunctionName = false
    /// `#[` opens an attribute, not a `#` comment: PHP 8's `#[Route('/')]`.
    var hashBracketIsAttribute = false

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
        return best?.language
    }

    /// Finds the language of a fenced Markdown code block by its info string: `python`, `ts`, `sh`.
    package static func forFenceTag(_ tag: String) -> SyntaxLanguage? {
        let key = tag.lowercased()
        let aliases = [
            "py": "python", "js": "javascript", "jsx": "javascript", "ts": "typescript", "tsx": "typescript",
            "rs": "rust", "rb": "ruby", "kt": "kotlin", "c++": "c", "cpp": "c", "objc": "c", "sh": "shell",
            "bash": "shell", "zsh": "shell", "yml": "yaml", "golang": "go",
        ]
        let name = aliases[key] ?? key
        return all.first { $0.name == name }
    }

    /// Every language the highlighter knows.
    package static let all: [SyntaxLanguage] = [
        python, swift, javascript, typescript, go, rust, php, ruby, java, kotlin, c, csharp, shell, lua, sql,
        json, yaml, toml,
    ]
}

// MARK: - Languages

extension SyntaxLanguage {
    private static func words(_ list: String) -> Set<String> {
        Set(list.split(whereSeparator: \.isWhitespace).map(String.init))
    }

    private static let cStyleComments = (line: [Array("//".utf16)], block: [(Array("/*".utf16), Array("*/".utf16))])
    private static let hash = [Array("#".utf16)]
    private static let doubleAndSingle = [StringRule("\""), StringRule("'")]

    private static let python = SyntaxLanguage(
        name: "python",
        extensions: [".py", ".pyi", ".pyw"],
        lineComments: hash,
        strings: [
            StringRule("\"\"\"", multiline: true), StringRule("'''", multiline: true), StringRule("\""),
            StringRule("'"),
        ],
        stringPrefixes: words("f r b u rb br fr rf"),
        keywords: words(
            """
            and as assert async await break class continue def del elif else except finally for from global if
            import in is lambda nonlocal not or pass raise return try while with yield match case type
            None True False int float str bool bytes dict list set tuple object complex frozenset
            """
        ),
        functionKeywords: ["def"],
        selfWords: ["self", "cls"],
        magic: .dunder,
        namedArguments: true
    )

    private static let swift = SyntaxLanguage(
        name: "swift",
        extensions: [".swift"],
        lineComments: cStyleComments.line,
        blockComments: cStyleComments.block,
        nestedBlockComments: true,
        strings: [
            StringRule("\"\"\"", multiline: true, interpolation: "\\("), StringRule("\"", interpolation: "\\("),
        ],
        keywords: words(
            """
            associatedtype actor async await break case catch class continue default defer deinit do else enum
            extension fallthrough false fileprivate final for func guard if import in indirect init inout internal
            is let mutating nil nonisolated nonmutating open operator override package private protocol public
            repeat rethrows return some any static struct subscript super switch throw throws true try typealias
            var weak where while unowned lazy convenience required dynamic consuming borrowing sending
            get set willSet didSet
            Int Int8 Int16 Int32 Int64 UInt UInt8 UInt16 UInt32 UInt64 Double Float Bool String Character Void
            Never Any AnyObject
            """
        ),
        functionKeywords: ["func"],
        selfWords: ["self", "Self"],
        identifierPrefixes: [UInt16(ascii: "@"), UInt16(ascii: "#")],
        attributePrefixes: [UInt16(ascii: "@"), UInt16(ascii: "#")]
    )

    private static let javascriptKeywords = words(
        """
        async await break case catch class const continue debugger default delete do else export extends
        finally for from function if import in instanceof let new of return static super switch throw try
        typeof var void while with yield get set true false null undefined NaN Infinity
        """
    )

    private static let javascript = SyntaxLanguage(
        name: "javascript",
        extensions: [".js", ".jsx", ".mjs", ".cjs"],
        lineComments: cStyleComments.line,
        blockComments: cStyleComments.block,
        strings: [StringRule("`", multiline: true), StringRule("\""), StringRule("'")],
        keywords: javascriptKeywords,
        functionKeywords: ["function"],
        selfWords: ["this"],
        identifierPrefixes: [UInt16(ascii: "$")]
    )

    private static let typescript = SyntaxLanguage(
        name: "typescript",
        extensions: [".ts", ".tsx", ".mts", ".cts"],
        lineComments: cStyleComments.line,
        blockComments: cStyleComments.block,
        strings: [StringRule("`", multiline: true), StringRule("\""), StringRule("'")],
        keywords: javascriptKeywords.union(
            words(
                """
                abstract any as asserts boolean declare enum implements infer interface is keyof module namespace
                never number object private protected public readonly satisfies string symbol type unique unknown
                override
                """
            )
        ),
        functionKeywords: ["function"],
        selfWords: ["this"],
        identifierPrefixes: [UInt16(ascii: "$")]
    )

    private static let go = SyntaxLanguage(
        name: "go",
        extensions: [".go"],
        lineComments: cStyleComments.line,
        blockComments: cStyleComments.block,
        strings: [StringRule("`", escapes: false, multiline: true), StringRule("\""), StringRule("'")],
        keywords: words(
            """
            break case chan const continue default defer else fallthrough for func go goto if import interface
            map package range return select struct switch type var true false nil iota
            bool byte complex64 complex128 error float32 float64 int int8 int16 int32 int64 rune string uint
            uint8 uint16 uint32 uint64 uintptr any
            """
        ),
        functionKeywords: ["func"],
        receiverBeforeFunctionName: true
    )

    private static let rust = SyntaxLanguage(
        name: "rust",
        extensions: [".rs"],
        lineComments: cStyleComments.line,
        blockComments: cStyleComments.block,
        nestedBlockComments: true,
        strings: [StringRule("\"", multiline: true)],
        stringPrefixes: words("b r br"),
        keywords: words(
            """
            as async await break const continue crate dyn else enum extern false fn for if impl in let loop match
            mod move mut pub ref return static struct super trait true type unsafe use where while
            bool char f32 f64 i8 i16 i32 i64 i128 isize str u8 u16 u32 u64 u128 usize String Option Result
            Some None Ok Err Vec Box
            """
        ),
        functionKeywords: ["fn"],
        selfWords: ["self", "Self"],
        singleQuoteCharacters: true
    )

    private static let php = SyntaxLanguage(
        name: "php",
        extensions: [".php", ".phtml", ".blade.php"],
        lineComments: cStyleComments.line + hash,
        blockComments: cStyleComments.block,
        strings: doubleAndSingle,
        keywords: words(
            """
            abstract and array as break callable case catch class clone const continue declare default do echo
            else elseif empty enddeclare endfor endforeach endif endswitch endwhile enum extends final finally fn
            for foreach function global goto if implements include include_once instanceof insteadof interface
            isset list match namespace new or print private protected public readonly require require_once
            return static switch throw trait try unset use var while xor yield true false null
            int float string bool void mixed never object iterable self parent
            TRUE FALSE NULL
            """
        ),
        functionKeywords: ["function"],
        selfWords: ["$this"],
        magic: .doubleUnderscorePrefix,
        identifierPrefixes: [UInt16(ascii: "$")],
        hashBracketIsAttribute: true
    )

    private static let ruby = SyntaxLanguage(
        name: "ruby",
        extensions: [".rb", ".rake", ".gemspec"],
        lineComments: hash,
        strings: doubleAndSingle,
        keywords: words(
            """
            alias and begin break case class def defined? do else elsif end ensure false for if in module next nil
            not or redo rescue retry return super then true undef unless until when while yield
            attr_reader attr_writer attr_accessor require require_relative private protected public
            """
        ),
        functionKeywords: ["def"],
        selfWords: ["self"]
    )

    private static let java = SyntaxLanguage(
        name: "java",
        extensions: [".java"],
        lineComments: cStyleComments.line,
        blockComments: cStyleComments.block,
        strings: [StringRule("\"\"\"", multiline: true), StringRule("\""), StringRule("'")],
        keywords: words(
            """
            abstract assert boolean break byte case catch char class const continue default do double else enum
            extends final finally float for goto if implements import instanceof int interface long native new
            package private protected public return short static strictfp super switch synchronized throw
            throws transient try void volatile while var record sealed permits yield true false null
            """
        ),
        selfWords: ["this"]
    )

    // Soft keywords that are common identifiers (`value`, `data`, `field`, `get`) are left out:
    // telling them apart needs a parser.
    private static let kotlin = SyntaxLanguage(
        name: "kotlin",
        extensions: [".kt", ".kts"],
        lineComments: cStyleComments.line,
        blockComments: cStyleComments.block,
        nestedBlockComments: true,
        strings: [StringRule("\"\"\"", escapes: false, multiline: true), StringRule("\""), StringRule("'")],
        keywords: words(
            """
            as break class continue do else false for fun if in interface is null object package return super
            throw true try typealias typeof val var when while catch constructor finally import init where
            abstract annotation companion const crossinline enum expect external final infix inline inner
            internal lateinit noinline open operator out override private protected public reified sealed
            suspend tailrec vararg
            Int Long Short Byte Double Float Boolean Char String Unit Any Nothing
            """
        ),
        functionKeywords: ["fun"],
        selfWords: ["this"],
        namedArguments: true
    )

    private static let c = SyntaxLanguage(
        name: "c",
        extensions: [".c", ".h", ".cc", ".cpp", ".hpp", ".cxx", ".hh", ".m", ".mm"],
        lineComments: cStyleComments.line,
        blockComments: cStyleComments.block,
        strings: [StringRule("\""), StringRule("'")],
        keywords: words(
            """
            auto break case char const continue default do double else enum extern float for goto if inline int
            long register restrict return short signed sizeof static struct switch typedef union unsigned void
            volatile while bool true false NULL nullptr class namespace template typename public private protected
            virtual override final new delete using operator friend explicit constexpr noexcept static_cast
            dynamic_cast reinterpret_cast const_cast try catch throw decltype mutable this
            @interface @implementation @end @property @class @protocol self nil YES NO
            """
        ),
        selfWords: ["this", "self"],
        identifierPrefixes: [UInt16(ascii: "#"), UInt16(ascii: "@")],
        attributePrefixes: [UInt16(ascii: "#"), UInt16(ascii: "@")]
    )

    private static let csharp = SyntaxLanguage(
        name: "csharp",
        extensions: [".cs"],
        lineComments: cStyleComments.line,
        blockComments: cStyleComments.block,
        strings: [StringRule("\""), StringRule("'")],
        keywords: words(
            """
            abstract as base bool break byte case catch char checked class const continue decimal default delegate
            do double else enum event explicit extern false finally fixed float for foreach goto if implicit in int
            interface internal is lock long namespace new null object operator out override params private
            protected public readonly ref return sbyte sealed short sizeof stackalloc static string struct switch
            throw true try typeof uint ulong unchecked unsafe ushort using virtual void volatile while var async
            await record get set init
            """
        ),
        selfWords: ["this"]
    )

    private static let shell = SyntaxLanguage(
        name: "shell",
        extensions: [".sh", ".bash", ".zsh"],
        lineComments: hash,
        strings: [StringRule("\""), StringRule("'", escapes: false, multiline: true)],
        keywords: words(
            """
            if then else elif fi for while until do done case esac in function select time return break continue
            local export readonly declare set unset shift exit source alias true false
            """
        ),
        functionKeywords: ["function"],
        identifierPrefixes: [UInt16(ascii: "$")],
        hashCommentNeedsSpace: true
    )

    private static let lua = SyntaxLanguage(
        name: "lua",
        extensions: [".lua"],
        lineComments: [Array("--".utf16)],
        blockComments: [(Array("--[[".utf16), Array("]]".utf16))],
        strings: [StringRule("[[", "]]", escapes: false, multiline: true), StringRule("\""), StringRule("'")],
        keywords: words(
            """
            and break do else elseif end false for function goto if in local nil not or repeat return then true
            until while
            """
        ),
        functionKeywords: ["function"],
        selfWords: ["self"]
    )

    private static let sql = SyntaxLanguage(
        name: "sql",
        extensions: [".sql"],
        lineComments: [Array("--".utf16)],
        blockComments: cStyleComments.block,
        strings: [StringRule("'", escapes: false), StringRule("\"", escapes: false)],
        keywords: words(
            """
            select from where and or not insert into values update set delete create table alter drop index view
            join left right inner outer full cross on as group by order having limit offset union all distinct
            case when then else end null is in like between exists primary key foreign references default
            constraint unique check begin commit rollback transaction returning with recursive asc desc true false
            int integer bigint smallint text varchar char boolean date timestamp numeric decimal real serial
            """
        ),
        caseInsensitiveKeywords: true
    )

    private static let json = SyntaxLanguage(
        name: "json",
        extensions: [".json", ".jsonc", ".json5"],
        lineComments: cStyleComments.line,
        blockComments: cStyleComments.block,
        strings: [StringRule("\"")],
        keywords: ["true", "false", "null"]
    )

    private static let yaml = SyntaxLanguage(
        name: "yaml",
        extensions: [".yaml", ".yml"],
        lineComments: hash,
        strings: [StringRule("\""), StringRule("'", escapes: false)],
        keywords: words("true false null yes no on off True False Null"),
        hashCommentNeedsSpace: true
    )

    private static let toml = SyntaxLanguage(
        name: "toml",
        extensions: [".toml"],
        lineComments: hash,
        strings: [
            StringRule("\"\"\"", multiline: true), StringRule("'''", escapes: false, multiline: true),
            StringRule("\""), StringRule("'", escapes: false),
        ],
        keywords: ["true", "false"]
    )
}
