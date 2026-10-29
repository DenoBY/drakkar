import Foundation

/// What a piece of code is, as far as colouring goes; plain text has no role.
///
/// The roles are the `syntax-*` tokens of the design system, each with the style it is drawn in,
/// and ``text``: code in the text's own colour that only takes a style.
package enum SyntaxRole: Sendable, Hashable, CaseIterable {
    /// Keywords, built-in types and constants (`def`, `None`), and the punctuation coloured as they are.
    case keyword
    /// A function name where it is defined; a call too in the languages that colour calls.
    case function
    case string
    case number
    /// `self`, `this`, `$this`.
    case selfReference
    /// A named argument in a Python call: `version=`.
    case parameter
    /// Dunder names such as `__init__`, PHP magic methods.
    case magic
    case comment
    /// Attributes, annotations and decorators: `#[Route]`, `@Override`.
    case metadata
    /// A variable in PHP, a field or a property elsewhere.
    case variable
    /// A doc comment or a docstring.
    case docComment
    /// A tag in a doc comment: `@param`.
    case docTag
    /// The value of a doc tag: a JSDoc `{type}`, a Javadoc parameter name.
    case docTagValue
    /// HTML inside a doc comment.
    case docMarkup
    /// A template name in a doc comment: the `T` of `@template T`.
    case docTemplate
    /// `TODO` and `FIXME` in a comment.
    case todo
    /// A named argument in a PHP call: `type:`.
    case namedArgument
    /// A built-in function or type of Python: `print`, `str`.
    case builtin
    /// A generic type parameter: the `T` of `<T>`.
    case typeParameter
    /// An HTML or JSX tag, a CSS selector or function, a YAML anchor or alias.
    case markupTag
    /// An HTML or JSX attribute, a CSS property.
    case markupAttribute
    /// An HTML attribute value, a CSS value or unit.
    case markupValue
    /// An HTML entity: `&amp;`.
    case entity
    /// The text of a Markdown link.
    case hyperlink
    /// The command name in a shell script.
    case shellCommand
    /// A call of a package function in Go: the `Printf` of `fmt.Printf`.
    case packageCall
    /// A package name in Go: the `fmt` of `fmt.Printf`.
    case packageName
    /// A reference to a type in Go.
    case typeReference
    /// The receiver of a Go method.
    case receiver
    /// A Rust lifetime: `'a`.
    case lifetime
    /// A C or C++ macro name.
    case macro
    /// Code in the text's own colour that a query gives only a style: a static call in Java, bold text in Markdown.
    case text

    /// The name of the role in highlight queries (`@doc-tag`) and in the `sx-*` classes of HTML.
    package var name: String {
        switch self {
        case .keyword: "keyword"
        case .function: "function"
        case .string: "string"
        case .number: "number"
        case .selfReference: "self"
        case .parameter: "parameter"
        case .magic: "magic"
        case .comment: "comment"
        case .metadata: "metadata"
        case .variable: "variable"
        case .docComment: "doc-comment"
        case .docTag: "doc-tag"
        case .docTagValue: "doc-tag-value"
        case .docMarkup: "doc-markup"
        case .docTemplate: "doc-template"
        case .todo: "todo"
        case .namedArgument: "named-argument"
        case .builtin: "builtin"
        case .typeParameter: "type-parameter"
        case .markupTag: "markup-tag"
        case .markupAttribute: "markup-attr"
        case .markupValue: "markup-value"
        case .entity: "entity"
        case .hyperlink: "hyperlink"
        case .shellCommand: "shell-command"
        case .packageCall: "package-call"
        case .packageName: "package"
        case .typeReference: "type-reference"
        case .receiver: "receiver"
        case .lifetime: "lifetime"
        case .macro: "macro"
        case .text: "text"
        }
    }

    /// The design-system colour of the role; `nil` for ``text``, which keeps the colour of the text around it.
    package var color: RGBA? {
        typealias Color = DesignTokens.Color
        return switch self {
        case .keyword: Color.syntaxKeyword
        case .function: Color.syntaxFunction
        case .string: Color.syntaxString
        case .number: Color.syntaxNumber
        case .selfReference: Color.syntaxSelf
        case .parameter: Color.syntaxParam
        case .magic: Color.syntaxMagic
        case .comment: Color.syntaxComment
        case .metadata: Color.syntaxMetadata
        case .variable: Color.syntaxVariable
        case .docComment: Color.syntaxDocComment
        case .docTag: Color.syntaxDocTag
        case .docTagValue: Color.syntaxDocTagValue
        case .docMarkup: Color.syntaxDocMarkup
        case .docTemplate: Color.syntaxDocTemplate
        case .todo: Color.syntaxTodo
        case .namedArgument: Color.syntaxNamedArgument
        case .builtin: Color.syntaxBuiltin
        case .typeParameter: Color.syntaxTypeParameter
        case .markupTag: Color.syntaxMarkupTag
        case .markupAttribute: Color.syntaxMarkupAttr
        case .markupValue: Color.syntaxMarkupValue
        case .entity: Color.syntaxEntity
        case .hyperlink: Color.syntaxHyperlink
        case .shellCommand: Color.syntaxShellCommand
        case .packageCall: Color.syntaxPackageCall
        case .packageName: Color.syntaxPackage
        case .typeReference: Color.syntaxTypeReference
        case .receiver: Color.syntaxReceiver
        case .lifetime: Color.syntaxLifetime
        case .macro: Color.syntaxMacro
        case .text: nil
        }
    }

    /// The style the role is drawn in unless a query adds to it.
    package var style: SyntaxStyle {
        switch self {
        case .docComment, .todo, .lifetime: .italic
        case .docTag: [.bold, .italic, .underline]
        case .hyperlink: .underline
        default: []
        }
    }

    /// Whether code inside this role keeps its style: a tag in a doc comment stays italic in its own colour.
    var stylesInside: Bool {
        self == .docComment
    }
}

/// How a span of code is drawn besides its colour.
package struct SyntaxStyle: OptionSet, Sendable, Hashable {
    package let rawValue: UInt8

    package init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    package static let italic = SyntaxStyle(rawValue: 1 << 0)
    package static let bold = SyntaxStyle(rawValue: 1 << 1)
    package static let underline = SyntaxStyle(rawValue: 1 << 2)

    /// The style named in a highlight capture after the role: `italic` in `@variable.italic`.
    init?(name: String) {
        switch name {
        case "italic": self = .italic
        case "bold": self = .bold
        case "underline": self = .underline
        default: return nil
        }
    }
}

/// A coloured span of a text.
package struct SyntaxToken: Sendable, Hashable {
    /// UTF-16 range in the whole text, as `NSString` and `NSTextStorage` count.
    package var range: Range<Int>
    package var role: SyntaxRole
    /// The whole style of the span: the role's, what the query added and what an enclosing doc comment passes on.
    package var style: SyntaxStyle

    /// Makes a token in `style`, by default the role's own.
    package init(range: Range<Int>, role: SyntaxRole, style: SyntaxStyle? = nil) {
        self.range = range
        self.role = role
        self.style = style ?? role.style
    }
}
